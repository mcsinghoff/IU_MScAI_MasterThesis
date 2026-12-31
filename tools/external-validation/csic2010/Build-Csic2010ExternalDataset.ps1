#Requires -Version 7.0
[CmdletBinding()]
param(
    [ValidateSet('Verify','Smoke','Full')]
    [string]$Mode = 'Smoke',

    [string]$SourceDirectory = (Join-Path $HOME 'ResearchData\HTTP-CSIC-2010'),

    [string]$OutputDirectory,

    [int]$Port = 18080,

    [ValidateRange(1,64)]
    [int]$Workers = 8,

    [ValidateRange(1,1000)]
    [int]$SmokeRequestsPerClass = 25
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$CrsCommit = '83677561ea7c999c93591bd8839fc67e5bb23187'
$ModSecurityBaseTag = 'owasp/modsecurity:2.9.6-202210230310'
$ReplayClientImage = 'python@sha256:e31e5f8101202ad5f862e07eeb3d79e3c1f611b45291573e9b0a5bda65857e7e'
$ReplayImageTag = 'iu-csic2010-replay:modsec2.9.6-crs3.2.3'
$NetworkName = 'iu-csic2010-replay-internal'
$ContainerName = 'iu-csic2010-replay'
$WafPort = 8080

function Assert-LastExitCode {
    param([string]$What)
    if ($LASTEXITCODE -ne 0) {
        throw "$What failed with exit code $LASTEXITCODE."
    }
}

function Wait-DockerEngineReady {
    param(
        [ValidateRange(1,60)]
        [int]$Attempts = 10,

        [ValidateRange(1,30)]
        [int]$DelaySeconds = 3
    )

    for ($attempt = 1; $attempt -le $Attempts; $attempt++) {
        $dockerOutput = @(& docker info --format '{{.ServerVersion}}' 2>&1)
        $exitCode = $LASTEXITCODE

        if ($exitCode -eq 0) {
            $serverVersion = ([string]($dockerOutput -join "`n")).Trim()
            if (-not [string]::IsNullOrWhiteSpace($serverVersion)) {
                Write-Host "Docker Linux engine ready: server=$serverVersion"
                return
            }
        }

        if ($attempt -lt $Attempts) {
            Write-Warning "Docker Linux engine is not ready (attempt $attempt/$Attempts). Retrying in $DelaySeconds seconds..."
            Start-Sleep -Seconds $DelaySeconds
        }
    }

    throw (
        "Docker Desktop Linux engine did not become ready after $Attempts attempts. " +
        "Restart Docker Desktop (Troubleshoot > Restart Docker Desktop) and retry. " +
        "If this recurs after idle periods, consider disabling Docker Desktop Resource Saver for the experiment run."
    )
}

function Get-NativeText {
    param(
        [Parameter(Mandatory)]
        [scriptblock]$Command
    )

    $output = @(& $Command 2>&1)
    return (($output | ForEach-Object { [string]$_ }) -join "`n").Trim()
}

function Get-PythonCommand {
    $python = Get-Command python -ErrorAction SilentlyContinue
    if ($python) {
        return [pscustomobject]@{
            Executable      = [string]$python.Source
            PrefixArguments = [string[]]@()
        }
    }

    $py = Get-Command py -ErrorAction SilentlyContinue
    if ($py) {
        return [pscustomobject]@{
            Executable      = [string]$py.Source
            PrefixArguments = [string[]]@('-3')
        }
    }

    throw 'Python 3 was not found in PATH. Install Python 3.11+ and reopen PowerShell.'
}

function Invoke-Python {
    param([string[]]$Arguments)
    $pythonCommand = Get-PythonCommand
    $exe = [string]$pythonCommand.Executable
    $prefix = [string[]]@($pythonCommand.PrefixArguments)
    & $exe @prefix @Arguments
    Assert-LastExitCode 'Python pipeline'
}

# Native commands can legally emit no stdout. Capture them as arrays and join
# their output before trimming so StrictMode never invokes methods on $null.

function Remove-ReplayContainer {
    $existingOutput = @(& docker ps -a --filter "name=^/$ContainerName$" --format '{{.Names}}' 2>&1)
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0) {
        throw "List replay containers failed with exit code $exitCode. Output: $($existingOutput -join ' | ')"
    }

    $existing = (($existingOutput | ForEach-Object { [string]$_ }) -join "`n").Trim()
    if ($existing -eq $ContainerName) {
        Write-Host "Removing stale container: $ContainerName"
        $removeOutput = @(& docker rm -f $ContainerName 2>&1)
        $removeExitCode = $LASTEXITCODE
        if ($removeExitCode -ne 0) {
            throw "Remove stale replay container failed with exit code $removeExitCode. Output: $($removeOutput -join ' | ')"
        }
    }
}

$startedAtUtc = [DateTimeOffset]::UtcNow.ToString('o')
$repoRoot = ((@(& git -C $PSScriptRoot rev-parse --show-toplevel) | ForEach-Object { [string]$_ }) -join "`n").Trim()
Assert-LastExitCode 'Resolve repository root'

$pipelinePath = Join-Path $PSScriptRoot 'csic2010_pipeline.py'
$promptPath = Join-Path $repoRoot 'prompts\external-validation\csic2010-generate-external-validation-dataset-v1.md'
$testsPath = Join-Path $PSScriptRoot 'tests'

if (-not (Test-Path -LiteralPath $pipelinePath)) {
    throw "Pipeline script missing: $pipelinePath"
}
if (-not (Test-Path -LiteralPath $promptPath)) {
    throw "Reproducibility prompt missing: $promptPath"
}
if (-not (Test-Path -LiteralPath $SourceDirectory)) {
    throw "Source directory missing: $SourceDirectory"
}

if ([string]::IsNullOrWhiteSpace($OutputDirectory)) {
    $suffix = if ($Mode -eq 'Smoke') { 'csic2010-v1-smoke' } else { 'csic2010-v1' }
    $OutputDirectory = Join-Path $repoRoot "results\external-validation\$suffix"
}
$OutputDirectory = [System.IO.Path]::GetFullPath($OutputDirectory)

Write-Host "`n===== SOURCE + PARSER VERIFICATION =====" -ForegroundColor Cyan
Invoke-Python @(
    $pipelinePath,
    'verify',
    '--source-dir', $SourceDirectory
)

if ($Mode -eq 'Verify') {
    Write-Host "`nVERIFY SUCCESS" -ForegroundColor Green
    return
}

Write-Host "`n===== PYTHON UNIT TESTS =====" -ForegroundColor Cyan
$pythonCommand = Get-PythonCommand
$exe = [string]$pythonCommand.Executable
$prefix = [string[]]@($pythonCommand.PrefixArguments)
& $exe @prefix -m unittest discover -s $testsPath -v
Assert-LastExitCode 'CSIC pipeline unit tests'

Write-Host "`n===== DOCKER PREFLIGHT =====" -ForegroundColor Cyan
Wait-DockerEngineReady
& docker version --format 'Client={{.Client.Version}} Server={{.Server.Version}}'
Assert-LastExitCode 'docker version'

& docker pull $ModSecurityBaseTag
Assert-LastExitCode "Pull $ModSecurityBaseTag"

& docker pull $ReplayClientImage
Assert-LastExitCode "Pull pinned replay client image"

$imageInspect = @((& docker image inspect $ModSecurityBaseTag) | ConvertFrom-Json)
if ($imageInspect.Count -lt 1) {
    throw "Could not inspect $ModSecurityBaseTag."
}
$baseDigest = @($imageInspect[0].RepoDigests | Where-Object { $_ -like 'owasp/modsecurity@sha256:*' }) | Select-Object -First 1
if (-not $baseDigest) {
    throw "No immutable RepoDigest found for $ModSecurityBaseTag."
}
Write-Host "Pinned base image: $baseDigest"

$cacheRoot = Join-Path $PSScriptRoot '.cache'
$crsRepo = Join-Path $cacheRoot 'coreruleset'
$workRoot = Join-Path $PSScriptRoot '.work'
$buildContext = Join-Path $workRoot 'build-context'
$crsExport = Join-Path $buildContext 'crs'

New-Item -ItemType Directory -Path $cacheRoot -Force | Out-Null
if (-not (Test-Path -LiteralPath (Join-Path $crsRepo '.git'))) {
    & git clone --filter=blob:none --no-checkout https://github.com/coreruleset/coreruleset.git $crsRepo
    Assert-LastExitCode 'Clone OWASP CRS'
}

& git -C $crsRepo fetch --depth 1 origin $CrsCommit
Assert-LastExitCode 'Fetch frozen OWASP CRS commit'
& git -C $crsRepo checkout --detach $CrsCommit
Assert-LastExitCode 'Checkout frozen OWASP CRS commit'
$actualCrsCommit = ((@(& git -C $crsRepo rev-parse HEAD) | ForEach-Object { [string]$_ }) -join "`n").Trim()
Assert-LastExitCode 'Read OWASP CRS commit'
if ($actualCrsCommit -ne $CrsCommit) {
    throw "CRS commit mismatch. Expected $CrsCommit, got $actualCrsCommit."
}

Remove-Item -LiteralPath $buildContext -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Path $crsExport -Force | Out-Null
$archivePath = Join-Path $workRoot 'crs.tar'
New-Item -ItemType Directory -Path $workRoot -Force | Out-Null
& git -C $crsRepo archive --format=tar --output=$archivePath $CrsCommit
Assert-LastExitCode 'Export OWASP CRS commit'
& tar -xf $archivePath -C $crsExport
Assert-LastExitCode 'Extract OWASP CRS build context'
Remove-Item -LiteralPath $archivePath -Force

foreach ($name in @('Dockerfile','setup.conf','httpd-vhosts.conf','healthz','index.html')) {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot "replay\$name") -Destination (Join-Path $buildContext $name) -Force
}

Write-Host "`n===== BUILD FROZEN REPLAY IMAGE =====" -ForegroundColor Cyan
& docker build `
    --pull=false `
    --provenance=false `
    --build-arg "BASE_IMAGE=$baseDigest" `
    --tag $ReplayImageTag `
    $buildContext
Assert-LastExitCode 'Build replay image'

$replayImageInspect = @((& docker image inspect $ReplayImageTag) | ConvertFrom-Json)
$replayImageId = [string]$replayImageInspect[0].Id
Write-Host "Replay image ID: $replayImageId"

Write-Host "`n===== PREPARE ISOLATED REPLAY RUNTIME =====" -ForegroundColor Cyan

$networkOutput = @(& docker network ls --filter "name=^$NetworkName$" --format '{{.Name}}' 2>&1)
$networkExitCode = $LASTEXITCODE
if ($networkExitCode -ne 0) {
    throw "List Docker networks failed with exit code $networkExitCode. Output: $($networkOutput -join ' | ')"
}
$network = (($networkOutput | ForEach-Object { [string]$_ }) -join "`n").Trim()

if ($network -ne $NetworkName) {
    Write-Host "Creating internal Docker network: $NetworkName"
    $createNetworkOutput = @(& docker network create --internal $NetworkName 2>&1)
    $createNetworkExitCode = $LASTEXITCODE
    if ($createNetworkExitCode -ne 0) {
        throw "Create isolated replay network failed with exit code $createNetworkExitCode. Output: $($createNetworkOutput -join ' | ')"
    }
}
else {
    Write-Host "Using existing internal Docker network: $NetworkName"
}

Write-Host "Removing stale replay container if present: $ContainerName"
Remove-ReplayContainer

Write-Host "Preparing runtime output directory: $OutputDirectory"
Remove-Item -LiteralPath $OutputDirectory -Recurse -Force -ErrorAction SilentlyContinue
$runtimeDirectory = Join-Path $OutputDirectory 'runtime'
New-Item -ItemType Directory -Path $runtimeDirectory -Force | Out-Null

try {
    Write-Host "`n===== START ISOLATED REPLAY WAF =====" -ForegroundColor Cyan
    $containerIdOutput = @(& docker run -d `
        --name $ContainerName `
        --network $NetworkName `
        --volume "${runtimeDirectory}:/replay-logs" `
        --env 'ERRORLOG=/replay-logs/error.log' `
        --env 'ACCESSLOG=/replay-logs/access.log' `
        --env 'APACHE_ALWAYS_TLS_REDIRECT=off' `
        --env 'SSL_ENGINE=off' `
        --env 'LOGLEVEL=warn' `
        --env "PORT=$WafPort" `
        --env 'SERVER_NAME=localhost' `
        $ReplayImageTag 2>&1)
    $containerStartExitCode = $LASTEXITCODE
    if ($containerStartExitCode -ne 0) {
        throw "Start replay container failed with exit code $containerStartExitCode. Output: $($containerIdOutput -join ' | ')"
    }
    $containerId = (($containerIdOutput | ForEach-Object { [string]$_ }) -join "`n").Trim()
    if ([string]::IsNullOrWhiteSpace($containerId)) {
        throw 'Start replay container returned no container ID.'
    }
    Write-Host "Container: $containerId"

    $ready = $false
    for ($i = 0; $i -lt 45; $i++) {
        $stateOutput = @(& docker inspect --format '{{.State.Status}}|{{if .State.Health}}{{.State.Health.Status}}{{else}}no-healthcheck{{end}}' $ContainerName 2>&1)
        $stateExitCode = $LASTEXITCODE
        if ($stateExitCode -ne 0) {
            $state = ''
        }
        else {
            $state = (($stateOutput | ForEach-Object { [string]$_ }) -join "`n").Trim()
        }
        if ($state -match '^running\|(healthy|no-healthcheck)$') {
            $ready = $true
            break
        }
        if ($state -match '^exited\|') {
            break
        }
        Start-Sleep -Seconds 2
    }

    if (-not $ready) {
        Write-Host "`n===== CONTAINER LOGS =====" -ForegroundColor Yellow
        & docker logs --tail 200 $ContainerName
        throw 'Replay WAF did not become ready.'
    }

    Write-Host "`n===== IN-NETWORK REPLAY WAF PROBE =====" -ForegroundColor Cyan
    $probeOutput = @(& docker run --rm `
        --network $NetworkName `
        --entrypoint curl `
        $ReplayImageTag `
        --silent `
        --show-error `
        --max-time 5 `
        --dump-header - `
        --output /dev/null `
        "http://$($ContainerName):$WafPort/healthz" 2>&1)
    $probeExitCode = $LASTEXITCODE
    $probeText = (($probeOutput | ForEach-Object { [string]$_ }) -join "`n").Trim()
    if ($probeExitCode -ne 0) { throw "In-network probe failed with exit code $probeExitCode. Output: $probeText" }
    if ($probeText -notmatch '(?im)^X-CSIC-Transaction-ID:\s*\S+') { throw 'Replay WAF is reachable, but correlation header is missing.' }
    Write-Host "In-network probe succeeded and correlation header is present."
    $errorLog = Join-Path $runtimeDirectory 'error.log'
    $repositoryCommit = ((@(& git -C $repoRoot rev-parse HEAD) | ForEach-Object { [string]$_ }) -join "`n").Trim()
    Assert-LastExitCode 'Read repository commit'
    $promptSha256 = (Get-FileHash -LiteralPath $promptPath -Algorithm SHA256).Hash.ToLowerInvariant()
    $dockerVersion = ((@(& docker version --format '{{.Server.Version}}') | ForEach-Object { [string]$_ }) -join "`n").Trim()

    $pipelineArgs = @(
        '/tool/csic2010_pipeline.py',
        'replay',
        '--source-dir', '/source',
        '--output-dir', '/output',
        '--error-log', '/output/runtime/error.log',
        '--host', $ContainerName,
        '--port', [string]$WafPort,
        '--workers', [string]$Workers,
        '--base-image', $baseDigest,
        '--replay-image-id', $replayImageId,
        '--replay-client-image', $ReplayClientImage,
        '--docker-version', $dockerVersion,
        '--prompt-sha256', $promptSha256,
        '--repository-commit', $repositoryCommit,
        '--started-at-utc', $startedAtUtc
    )
    if ($Mode -eq 'Smoke') { $pipelineArgs += @('--limit-per-class', [string]$SmokeRequestsPerClass) }
    Write-Host "`n===== $($Mode.ToUpperInvariant()) REPLAY =====" -ForegroundColor Cyan
    $clientOutput = @(& docker run --rm `
        --network $NetworkName `
        --env PYTHONDONTWRITEBYTECODE=1 `
        --volume "${SourceDirectory}:/source:ro" `
        --volume "${OutputDirectory}:/output" `
        --volume "${PSScriptRoot}:/tool:ro" `
        $ReplayClientImage `
        python @pipelineArgs 2>&1)
    $clientExitCode = $LASTEXITCODE
    $clientOutput | ForEach-Object { Write-Host $_ }
    if ($clientExitCode -ne 0) { throw "Replay client failed with exit code $clientExitCode." }
}
finally {
    Remove-ReplayContainer
}

if ($Mode -eq 'Smoke') {
    Write-Host "`nSMOKE TEST SUCCESS" -ForegroundColor Green
    Write-Host "Summary: $(Join-Path $OutputDirectory 'smoke-summary.json')"
    return
}

Write-Host "`n===== FINAL OUTPUT CHECKSUM VERIFICATION =====" -ForegroundColor Cyan
$checksumFile = Join-Path $OutputDirectory 'CHECKSUMS.sha256'
if (-not (Test-Path -LiteralPath $checksumFile)) {
    throw "Missing checksum file: $checksumFile"
}
Push-Location $OutputDirectory
try {
    Get-Content -LiteralPath $checksumFile | ForEach-Object {
        if ($_ -notmatch '^([0-9a-f]{64})  (.+)$') {
            throw "Invalid checksum line: $_"
        }
        $expectedHash = $Matches[1]
        $fileName = $Matches[2]
        $actualHash = (Get-FileHash -LiteralPath $fileName -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($actualHash -ne $expectedHash) {
            throw "Checksum mismatch for $fileName"
        }
    }
}
finally {
    Pop-Location
}

Write-Host "`nFULL BUILD SUCCESS" -ForegroundColor Green
Write-Host "Canonical dataset: $(Join-Path $OutputDirectory 'csic2010-waf-events-canonical-1000-v1.csv')"
Write-Host "Ground truth:      $(Join-Path $OutputDirectory 'csic2010-external-validation-ground-truth-v1.csv')"
Write-Host "Manifest:          $(Join-Path $OutputDirectory 'MANIFEST.md')"