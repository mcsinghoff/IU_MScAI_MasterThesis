[CmdletBinding()]
param(
    [string]$OutputPath = (
        Join-Path $PSScriptRoot '..\n8n\workflows\08-exclusion-recommendation-and-review.runtime.json'
    ),
    [switch]$ValidateOnly
)

$ErrorActionPreference = 'Stop'

$sourcePath = Join-Path $PSScriptRoot '..\n8n\workflows\08-exclusion-recommendation-and-review.json.gz.b64'
$schemaPath = Join-Path $PSScriptRoot '..\n8n\schemas\waf-exclusion-recommendation.schema.json'

if (-not (Test-Path -LiteralPath $sourcePath -PathType Leaf)) {
    throw "WF-08 compressed workflow source was not found: $sourcePath"
}
if (-not (Test-Path -LiteralPath $schemaPath -PathType Leaf)) {
    throw "WF-08 output schema was not found: $schemaPath"
}

$encoded = (Get-Content -Raw -LiteralPath $sourcePath) -replace '\s', ''
try {
    $compressed = [Convert]::FromBase64String($encoded)
}
catch {
    throw "WF-08 workflow source is not valid base64: $($_.Exception.Message)"
}

$inputStream = [IO.MemoryStream]::new($compressed, $false)
try {
    $gzip = [IO.Compression.GzipStream]::new(
        $inputStream,
        [IO.Compression.CompressionMode]::Decompress
    )
    try {
        $reader = [IO.StreamReader]::new(
            $gzip,
            [Text.UTF8Encoding]::new($false)
        )
        try {
            $json = $reader.ReadToEnd()
        }
        finally {
            $reader.Dispose()
        }
    }
    finally {
        $gzip.Dispose()
    }
}
finally {
    $inputStream.Dispose()
}

try {
    $workflow = $json | ConvertFrom-Json
}
catch {
    throw "WF-08 materialized workflow is not valid JSON: $($_.Exception.Message)"
}

$expectedName = '08 - WAF Triage - Exclusion Recommendation and Review'
if ($workflow.name -ne $expectedName) {
    throw "Unexpected WF-08 workflow name: $($workflow.name)"
}
if (@($workflow.nodes).Count -ne 26) {
    throw "Unexpected WF-08 node count: $(@($workflow.nodes).Count)"
}
if ($workflow.PSObject.Properties.Name -contains 'active') {
    throw 'The source-controlled WF-08 workflow must not carry an active state.'
}

$generationIf = @($workflow.nodes | Where-Object { $_.name -eq 'Generation Needed?' })
if ($generationIf.Count -ne 1 -or
    $generationIf[0].parameters.conditions.conditions -isnot [array]) {
    throw 'WF-08 Generation Needed? conditions must be stored as an array.'
}

$nodeNames = @($workflow.nodes | ForEach-Object { [string]$_.name })
foreach ($sourceProperty in $workflow.connections.PSObject.Properties) {
    if ($nodeNames -notcontains $sourceProperty.Name) {
        throw "WF-08 connection source '$($sourceProperty.Name)' does not exist."
    }
    foreach ($outputType in $sourceProperty.Value.PSObject.Properties) {
        if ($outputType.Value -isnot [array]) {
            throw "WF-08 connection '$($sourceProperty.Name).$($outputType.Name)' must be an array."
        }
        foreach ($branch in $outputType.Value) {
            if ($branch -isnot [array]) {
                throw "WF-08 connection '$($sourceProperty.Name).$($outputType.Name)' contains a non-array branch."
            }
        }
    }
}

foreach ($responseNodeName in @('Respond Review Queue', 'Respond Review JSON')) {
    $responseNode = @($workflow.nodes | Where-Object { $_.name -eq $responseNodeName })
    if ($responseNode.Count -ne 1 -or
        $responseNode[0].parameters.options.responseHeaders.entries -isnot [array]) {
        throw "WF-08 node '$responseNodeName' must preserve responseHeaders.entries as an array."
    }
}

$openAiNodes = @(
    $workflow.nodes |
        Where-Object { $_.type -eq '@n8n/n8n-nodes-langchain.openAi' }
)
if ($openAiNodes.Count -ne 1) {
    throw "WF-08 must contain exactly one OpenAI node; found $($openAiNodes.Count)."
}

$deployCapableNodes = @(
    $workflow.nodes |
        Where-Object { [string]$_.type -match '(?i)httpRequest|azure|microsoft' }
)
if ($deployCapableNodes.Count -ne 0) {
    throw 'WF-08 contains an unexpected HTTP/Azure deployment-capable node.'
}

if ($ValidateOnly) {
    Write-Host 'WF-08 workflow source decoded and validated successfully.' -ForegroundColor Green
    return
}

$parent = Split-Path -Parent $OutputPath
if (-not [string]::IsNullOrWhiteSpace($parent)) {
    [IO.Directory]::CreateDirectory($parent) | Out-Null
}
[IO.File]::WriteAllText(
    $OutputPath,
    $json,
    [Text.UTF8Encoding]::new($false)
)

Write-Host "WF-08 runtime workflow written to: $OutputPath" -ForegroundColor Green
