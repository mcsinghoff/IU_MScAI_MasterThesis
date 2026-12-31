#Requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter()]
    [string]$SourcePath = $(Join-Path $PSScriptRoot '../n8n/workflows/05-ingest-static-context.json'),

    [Parameter()]
    [string]$OutputPath = $(Join-Path $PSScriptRoot '../n8n/workflows/05-ingest-static-context.runtime.json'),

    [Parameter()]
    [string]$KnowledgeRoot = $(Join-Path $PSScriptRoot '../knowledge'),

    [Parameter()]
    [string]$SourceCommit,

    [Parameter()]
    [switch]$AllowEmpty
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function ConvertTo-Lf {
    param([AllowNull()][string]$Text)
    if ($null -eq $Text) { return '' }
    return $Text.Replace("`r`n", "`n").Replace("`r", "`n")
}

function Normalize-ContextPath {
    param([Parameter(Mandatory)][string]$Path)
    return $Path.Replace('\', '/')
}

function Get-MarkdownField {
    param(
        [Parameter(Mandatory)][string]$Content,
        [Parameter(Mandatory)][string]$Heading
    )

    $lines = (ConvertTo-Lf $Content).Split("`n")
    $headingLine = "## $Heading"
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i].Trim() -ne $headingLine) { continue }
        for ($j = $i + 1; $j -lt $lines.Count; $j++) {
            $candidate = $lines[$j].Trim()
            if ($candidate.StartsWith('#')) { break }
            if ([string]::IsNullOrWhiteSpace($candidate)) { continue }
            return $candidate.Trim('`').Trim()
        }
        break
    }
    return $null
}

function Get-Sha256Hex {
    param([Parameter(Mandatory)][string]$Text)

    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
        $hash = $sha.ComputeHash($bytes)
        return (($hash | ForEach-Object { $_.ToString('x2') }) -join '')
    }
    finally {
        $sha.Dispose()
    }
}

function Test-SafeText {
    param(
        [AllowNull()][string]$Value,
        [Parameter(Mandatory)][int]$MaxLength,
        [Parameter(Mandatory)][string]$Label,
        [switch]$AllowEmpty
    )

    $text = if ($null -eq $Value) { '' } else { $Value.Trim() }
    if ((-not $AllowEmpty -and [string]::IsNullOrWhiteSpace($text)) -or
        $text.Length -gt $MaxLength -or
        $text -match '[\x00-\x1F\x7F]') {
        throw "WF-05 invalid $Label."
    }
    return $text
}

function Get-MapValue {
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Entry,
        [Parameter(Mandatory)][string]$Name
    )

    if (-not $Entry.Contains($Name)) { return $null }
    return ,$Entry[$Name]
}

function Resolve-MapContextFile {
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Entry,
        [Parameter(Mandatory)][string]$KnowledgeRootPath,
        [Parameter(Mandatory)][string]$Label
    )

    $contextFile = Test-SafeText -Value ([string](Get-MapValue -Entry $Entry -Name 'contextFile')) -MaxLength 512 -Label "$Label contextFile"
    $contextFile = Normalize-ContextPath $contextFile
    if (-not $contextFile.StartsWith('knowledge/', [System.StringComparison]::Ordinal)) {
        throw "WF-05 $Label contextFile must remain under knowledge/."
    }

    $segments = $contextFile.Split('/')
    if ($segments -contains '..' -or $segments -contains '.') {
        throw "WF-05 $Label contextFile contains an unsafe path segment."
    }

    $relative = $contextFile.Substring('knowledge/'.Length).Replace('/', [System.IO.Path]::DirectorySeparatorChar)
    $rootFullPath = [System.IO.Path]::GetFullPath($KnowledgeRootPath).TrimEnd(
        [System.IO.Path]::DirectorySeparatorChar,
        [System.IO.Path]::AltDirectorySeparatorChar
    ) + [System.IO.Path]::DirectorySeparatorChar
    $physicalPath = [System.IO.Path]::GetFullPath((Join-Path $KnowledgeRootPath $relative))

    if (-not $physicalPath.StartsWith($rootFullPath, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "WF-05 $Label contextFile escapes knowledge/."
    }
    if (-not (Test-Path -LiteralPath $physicalPath -PathType Leaf)) {
        throw "WF-05 $Label contextFile '$contextFile' does not exist."
    }

    return [pscustomobject]@{
        LogicalPath = $contextFile
        PhysicalPath = $physicalPath
    }
}

function Get-ContextMap {
    param([Parameter(Mandatory)][string]$Root)

    $mapPath = Join-Path $Root 'context-map.json'
    if (-not (Test-Path -LiteralPath $mapPath -PathType Leaf)) {
        return [ordered]@{ applications = @(); listeners = @() }
    }

    try {
        $map = Get-Content -LiteralPath $mapPath -Raw | ConvertFrom-Json -AsHashtable -Depth 50
    }
    catch {
        throw "WF-05 context-map.json is invalid JSON: $($_.Exception.Message)"
    }

    if ($null -eq $map -or $map -isnot [System.Collections.IDictionary]) {
        throw 'WF-05 context-map.json must contain one JSON object.'
    }

    foreach ($name in @('applications', 'listeners')) {
        if (-not $map.Contains($name) -or $null -eq $map[$name]) {
            $map[$name] = @()
            continue
        }
        if ($map[$name] -isnot [System.Array]) {
            throw "WF-05 context-map.json $name must be an array."
        }
    }

    return $map
}

function Assert-ContextMap {
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Map,
        [Parameter(Mandatory)][string]$KnowledgeRootPath
    )

    $seenApplications = @{}
    foreach ($entry in $Map['applications']) {
        if ($entry -isnot [System.Collections.IDictionary]) {
            throw 'WF-05 each applications entry in context-map.json must be an object.'
        }

        $applicationKey = Test-SafeText -Value ([string](Get-MapValue -Entry $entry -Name 'applicationKey')) -MaxLength 256 -Label 'context-map applicationKey'
        if ($applicationKey -match '^REPLACE_WITH_') {
            throw "WF-05 unresolved applicationKey '$applicationKey' in context-map.json."
        }
        if ($seenApplications.ContainsKey($applicationKey)) {
            throw "WF-05 context-map.json contains duplicate applicationKey '$applicationKey'."
        }
        $seenApplications[$applicationKey] = $true

        $source = Resolve-MapContextFile -Entry $entry -KnowledgeRootPath $KnowledgeRootPath -Label "application '$applicationKey'"
        $declaredKey = Get-MarkdownField -Content (Get-Content -LiteralPath $source.PhysicalPath -Raw) -Heading 'Application key'
        if ([string]::IsNullOrWhiteSpace($declaredKey) -or $declaredKey -ne $applicationKey) {
            throw "WF-05 application map key '$applicationKey' does not match the Application key declared in '$($source.LogicalPath)'."
        }

        $hostnames = Get-MapValue -Entry $entry -Name 'hostnames'
        if ($null -ne $hostnames) {
            if ($hostnames -isnot [System.Array]) { throw "WF-05 hostnames for application '$applicationKey' must be an array." }
            foreach ($hostname in $hostnames) {
                $null = Test-SafeText -Value ([string]$hostname) -MaxLength 253 -Label "hostname for application '$applicationKey'"
            }
        }
    }

    $seenListeners = @{}
    foreach ($entry in $Map['listeners']) {
        if ($entry -isnot [System.Collections.IDictionary]) {
            throw 'WF-05 each listeners entry in context-map.json must be an object.'
        }

        $listenerKey = Test-SafeText -Value ([string](Get-MapValue -Entry $entry -Name 'listenerKey')) -MaxLength 256 -Label 'context-map listenerKey'
        $applicationKey = Test-SafeText -Value ([string](Get-MapValue -Entry $entry -Name 'applicationKey')) -MaxLength 256 -Label "applicationKey for listener '$listenerKey'"
        if ($listenerKey -match '^REPLACE_WITH_' -or $applicationKey -match '^REPLACE_WITH_') {
            throw "WF-05 unresolved listener mapping in context-map.json for '$listenerKey'."
        }
        if ($seenListeners.ContainsKey($listenerKey)) {
            throw "WF-05 context-map.json contains duplicate listenerKey '$listenerKey'."
        }
        $seenListeners[$listenerKey] = $true

        $source = Resolve-MapContextFile -Entry $entry -KnowledgeRootPath $KnowledgeRootPath -Label "listener '$listenerKey'"
        $sourceContent = Get-Content -LiteralPath $source.PhysicalPath -Raw
        $declaredListener = Get-MarkdownField -Content $sourceContent -Heading 'Listener key'
        $declaredApplication = Get-MarkdownField -Content $sourceContent -Heading 'Application key'
        if ([string]::IsNullOrWhiteSpace($declaredListener) -or $declaredListener -ne $listenerKey) {
            throw "WF-05 listener map key '$listenerKey' does not match the Listener key declared in '$($source.LogicalPath)'."
        }
        if ([string]::IsNullOrWhiteSpace($declaredApplication) -or $declaredApplication -ne $applicationKey) {
            throw "WF-05 listener '$listenerKey' maps to application '$applicationKey' but '$($source.LogicalPath)' declares '$declaredApplication'."
        }

        $hostnames = Get-MapValue -Entry $entry -Name 'hostnames'
        if ($null -ne $hostnames) {
            if ($hostnames -isnot [System.Array]) { throw "WF-05 hostnames for listener '$listenerKey' must be an array." }
            foreach ($hostname in $hostnames) {
                $null = Test-SafeText -Value ([string]$hostname) -MaxLength 253 -Label "hostname for listener '$listenerKey'"
            }
        }

        $environment = Get-MapValue -Entry $entry -Name 'environment'
        if ($null -ne $environment) {
            $null = Test-SafeText -Value ([string]$environment) -MaxLength 64 -Label "environment for listener '$listenerKey'" -AllowEmpty
        }

        $wafMode = Get-MapValue -Entry $entry -Name 'wafMode'
        if ($null -ne $wafMode -and -not [string]::IsNullOrWhiteSpace([string]$wafMode)) {
            $mode = ([string]$wafMode).Trim().ToUpperInvariant()
            if ($mode -notin @('DETECTION', 'PREVENTION')) {
                throw "WF-05 listener '$listenerKey' has unsupported wafMode '$wafMode'."
            }
        }
    }
}

function Get-OneMapEntry {
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Entries,
        [Parameter(Mandatory)][string]$KeyProperty,
        [Parameter(Mandatory)][string]$KeyValue
    )

    $matches = @(
        $Entries | Where-Object {
            $_ -is [System.Collections.IDictionary] -and
            [string](Get-MapValue -Entry $_ -Name $KeyProperty) -eq $KeyValue
        }
    )
    if ($matches.Count -eq 1) { return $matches[0] }
    return $null
}

function New-ContextDocument {
    param(
        [Parameter(Mandatory)][ValidateSet('ORGANIZATION','APPLICATION','LISTENER')][string]$ScopeType,
        [Parameter(Mandatory)][string]$ScopeKey,
        [Parameter(Mandatory)][string]$SourcePath,
        [Parameter(Mandatory)][string]$ContentMarkdown,
        [Parameter(Mandatory)][System.Collections.IDictionary]$RuntimeContext
    )

    $null = Test-SafeText -Value $ScopeKey -MaxLength 256 -Label "scope key for '$SourcePath'"
    if ($ScopeKey -match '^REPLACE_WITH_') {
        throw "WF-05 unresolved template scope key in '$SourcePath'."
    }

    $normalizedContent = ConvertTo-Lf $ContentMarkdown
    if ([string]::IsNullOrWhiteSpace($normalizedContent)) {
        throw "WF-05 context document '$SourcePath' is empty."
    }
    if ($normalizedContent.Length -gt 250000 -or $normalizedContent -match '\x00') {
        throw "WF-05 context document '$SourcePath' is too large or contains a NUL byte."
    }
    if ($normalizedContent -match 'REPLACE_WITH_[A-Z0-9_]+') {
        throw "WF-05 context document '$SourcePath' still contains template placeholders."
    }

    $normalizedPath = Normalize-ContextPath $SourcePath
    $hashPayload = [ordered]@{
        scopeType = $ScopeType
        scopeKey = $ScopeKey
        sourcePath = $normalizedPath
        contentMarkdown = $normalizedContent
        runtimeContext = $RuntimeContext
    }
    $hashMaterial = $hashPayload | ConvertTo-Json -Depth 30 -Compress
    $contentHash = 'sha256:' + (Get-Sha256Hex $hashMaterial)

    return [pscustomobject][ordered]@{
        scopeType = $ScopeType
        scopeKey = $ScopeKey
        sourcePath = $normalizedPath
        contentHash = $contentHash
        contentMarkdown = $normalizedContent
        runtimeContext = $RuntimeContext
    }
}

foreach ($requiredPath in @($SourcePath, $KnowledgeRoot)) {
    if (-not (Test-Path -LiteralPath $requiredPath)) {
        throw "WF-05 required path not found: '$requiredPath'."
    }
}

$repoRoot = Resolve-Path (Join-Path $PSScriptRoot '..')
$resolvedKnowledgeRoot = Resolve-Path $KnowledgeRoot
$defaultKnowledgeRoot = Resolve-Path (Join-Path $repoRoot 'knowledge')

if ([string]::IsNullOrWhiteSpace($SourceCommit)) {
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        throw 'WF-05 requires git to resolve source provenance. Pass -SourceCommit only for controlled tests.'
    }

    if ($resolvedKnowledgeRoot.Path -eq $defaultKnowledgeRoot.Path) {
        $dirty = & git -C $repoRoot.Path status --porcelain -- knowledge 2>&1
        if ($LASTEXITCODE -ne 0) {
            throw "WF-05 could not inspect Git status: $(($dirty | Out-String).Trim())"
        }
        if (-not [string]::IsNullOrWhiteSpace(($dirty | Out-String))) {
            throw 'WF-05 knowledge/ contains uncommitted changes. Commit reviewed static context before SyncStaticContext.'
        }
    }

    $resolvedCommit = (& git -C $repoRoot.Path rev-parse HEAD 2>&1 | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or $resolvedCommit -notmatch '^[0-9a-fA-F]{40}$') {
        throw 'WF-05 could not resolve a full Git commit SHA.'
    }
    $SourceCommit = $resolvedCommit.ToLowerInvariant()
}
elseif ($SourceCommit -notmatch '^[0-9a-fA-F]{40}$') {
    throw '-SourceCommit must be a full 40-character Git commit SHA.'
}
else {
    $SourceCommit = $SourceCommit.ToLowerInvariant()
}

$contextMap = Get-ContextMap -Root $resolvedKnowledgeRoot.Path
Assert-ContextMap -Map $contextMap -KnowledgeRootPath $resolvedKnowledgeRoot.Path

# Native PowerShell arrays avoid generic-list binder/array-subexpression issues on pwsh 7.
$documents = @()
$skippedTemplates = @()

$orgPath = Join-Path $resolvedKnowledgeRoot.Path 'organization/organization-context.md'
if (Test-Path -LiteralPath $orgPath -PathType Leaf) {
    $orgContent = Get-Content -LiteralPath $orgPath -Raw
    $orgKey = Get-MarkdownField -Content $orgContent -Heading 'Organization identifier'
    if ([string]::IsNullOrWhiteSpace($orgKey) -or $orgKey -match '^REPLACE_WITH_') {
        $skippedTemplates += 'knowledge/organization/organization-context.md'
    }
    else {
        $runtime = [ordered]@{ organizationKey = $orgKey }
        $documents += New-ContextDocument -ScopeType ORGANIZATION -ScopeKey $orgKey -SourcePath 'knowledge/organization/organization-context.md' -ContentMarkdown $orgContent -RuntimeContext $runtime
    }
}

$appDir = Join-Path $resolvedKnowledgeRoot.Path 'applications'
if (Test-Path -LiteralPath $appDir -PathType Container) {
    foreach ($file in @(Get-ChildItem -LiteralPath $appDir -Filter '*.md' -File | Sort-Object Name)) {
        if ($file.Name -eq '_template.md') {
            $skippedTemplates += "knowledge/applications/$($file.Name)"
            continue
        }

        $content = Get-Content -LiteralPath $file.FullName -Raw
        $appKey = Get-MarkdownField -Content $content -Heading 'Application key'
        if ([string]::IsNullOrWhiteSpace($appKey)) {
            throw "WF-05 application context '$($file.Name)' has no Application key."
        }

        $logicalPath = "knowledge/applications/$($file.Name)"
        $mapEntry = Get-OneMapEntry -Entries @($contextMap['applications']) -KeyProperty 'applicationKey' -KeyValue $appKey
        if ($null -ne $mapEntry) {
            $mappedPath = Normalize-ContextPath ([string](Get-MapValue -Entry $mapEntry -Name 'contextFile'))
            if ($mappedPath -ne $logicalPath) {
                throw "WF-05 application '$appKey' maps to '$mappedPath' but its source document is '$logicalPath'."
            }
        }

        $runtime = [ordered]@{ applicationKey = $appKey }
        if ($null -ne $mapEntry) {
            $hostnames = Get-MapValue -Entry $mapEntry -Name 'hostnames'
            if ($null -ne $hostnames) { $runtime['hostnames'] = @($hostnames) }
        }

        $documents += New-ContextDocument -ScopeType APPLICATION -ScopeKey $appKey -SourcePath $logicalPath -ContentMarkdown $content -RuntimeContext $runtime
    }
}

$listenerDir = Join-Path $resolvedKnowledgeRoot.Path 'listeners'
if (Test-Path -LiteralPath $listenerDir -PathType Container) {
    foreach ($file in @(Get-ChildItem -LiteralPath $listenerDir -Filter '*.md' -File | Sort-Object Name)) {
        if ($file.Name -eq '_template.md') {
            $skippedTemplates += "knowledge/listeners/$($file.Name)"
            continue
        }

        $content = Get-Content -LiteralPath $file.FullName -Raw
        $listenerKey = Get-MarkdownField -Content $content -Heading 'Listener key'
        $applicationKey = Get-MarkdownField -Content $content -Heading 'Application key'
        if ([string]::IsNullOrWhiteSpace($listenerKey)) {
            throw "WF-05 listener context '$($file.Name)' has no Listener key."
        }
        if ([string]::IsNullOrWhiteSpace($applicationKey)) {
            throw "WF-05 listener context '$($file.Name)' has no Application key."
        }

        $logicalPath = "knowledge/listeners/$($file.Name)"
        $mapEntry = Get-OneMapEntry -Entries @($contextMap['listeners']) -KeyProperty 'listenerKey' -KeyValue $listenerKey
        if ($null -ne $mapEntry) {
            $mappedPath = Normalize-ContextPath ([string](Get-MapValue -Entry $mapEntry -Name 'contextFile'))
            if ($mappedPath -ne $logicalPath) {
                throw "WF-05 listener '$listenerKey' maps to '$mappedPath' but its source document is '$logicalPath'."
            }
            if ([string](Get-MapValue -Entry $mapEntry -Name 'applicationKey') -ne $applicationKey) {
                throw "WF-05 listener '$listenerKey' maps to another application than its Markdown declares."
            }
        }

        $runtime = [ordered]@{ listenerKey = $listenerKey; applicationKey = $applicationKey }
        if ($null -ne $mapEntry) {
            $hostnames = Get-MapValue -Entry $mapEntry -Name 'hostnames'
            if ($null -ne $hostnames) { $runtime['hostnames'] = @($hostnames) }

            $environment = Get-MapValue -Entry $mapEntry -Name 'environment'
            if (-not [string]::IsNullOrWhiteSpace([string]$environment)) {
                $runtime['environment'] = ([string]$environment).Trim()
            }

            $wafMode = Get-MapValue -Entry $mapEntry -Name 'wafMode'
            if (-not [string]::IsNullOrWhiteSpace([string]$wafMode)) {
                $runtime['wafMode'] = ([string]$wafMode).Trim().ToUpperInvariant()
            }
        }

        $documents += New-ContextDocument -ScopeType LISTENER -ScopeKey $listenerKey -SourcePath $logicalPath -ContentMarkdown $content -RuntimeContext $runtime
    }
}

$seenScopes = @{}
foreach ($document in $documents) {
    $scopeIdentity = "$($document.scopeType):$($document.scopeKey)"
    if ($seenScopes.ContainsKey($scopeIdentity)) {
        throw "WF-05 compiled duplicate scope '$scopeIdentity'."
    }
    $seenScopes[$scopeIdentity] = $true
}

if ($documents.Count -eq 0 -and -not $AllowEmpty) {
    throw 'WF-05 found no eligible reviewed static context documents. Fill knowledge/ templates, commit them, and retry.'
}

$manifest = [ordered]@{
    schemaVersion = 1
    sourceCommit = $SourceCommit
    documents = $documents
}
$manifestJson = $manifest | ConvertTo-Json -Depth 50 -Compress

$workflow = Get-Content -LiteralPath $SourcePath -Raw | ConvertFrom-Json -Depth 100
if ($workflow.name -ne '05 - WAF Triage - Ingest Static Context') {
    throw "Unexpected WF-05 workflow name '$($workflow.name)'."
}

$loadNodes = @($workflow.nodes | Where-Object { $_.name -eq 'Load Compiled Static Context' })
if ($loadNodes.Count -ne 1) {
    throw "WF-05 expected exactly one 'Load Compiled Static Context' node."
}

$loader = $loadNodes[0]
$oldLine = "const manifest = JSON.parse('__WF05_CONTEXT_MANIFEST_JSON__');"
$sourceCode = [string]$loader.parameters.jsCode
if (([regex]::Matches($sourceCode, [regex]::Escape($oldLine))).Count -ne 1) {
    throw 'WF-05 source loader does not contain exactly one manifest placeholder.'
}
$loader.parameters.jsCode = $sourceCode.Replace($oldLine, "const manifest = $manifestJson;")

$outputDirectory = Split-Path -Parent $OutputPath
if (-not [string]::IsNullOrWhiteSpace($outputDirectory)) {
    New-Item -ItemType Directory -Path $outputDirectory -Force | Out-Null
}
$workflow | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $OutputPath -Encoding utf8NoBOM

[pscustomobject]@{
    OutputPath = $OutputPath
    SourceCommit = $SourceCommit
    EligibleDocuments = $documents.Count
    SkippedTemplates = $skippedTemplates.Count
    Scopes = (($documents | ForEach-Object { "$($_.scopeType):$($_.scopeKey)" }) -join ', ')
}
