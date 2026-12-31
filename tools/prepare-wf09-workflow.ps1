#Requires -Version 7.0
[CmdletBinding()]
param(
    [string]$OutputPath = (Join-Path $PSScriptRoot '../n8n/workflows/09-rq2-exclusion-evaluation-batch.runtime.json'),
    [switch]$ValidateOnly
)

$ErrorActionPreference = 'Stop'
$sourcePath = Join-Path $PSScriptRoot '../n8n/workflows/09-rq2-exclusion-evaluation-batch.json.gz.b64'
if (-not (Test-Path -LiteralPath $sourcePath -PathType Leaf)) { throw "WF-09 source not found: $sourcePath" }
$encoded = (Get-Content -LiteralPath $sourcePath -Raw) -replace '\s', ''
$compressed = [Convert]::FromBase64String($encoded)
$inputStream = [IO.MemoryStream]::new($compressed, $false)
try {
    $gzip = [IO.Compression.GzipStream]::new($inputStream, [IO.Compression.CompressionMode]::Decompress)
    try {
        $reader = [IO.StreamReader]::new($gzip, [Text.UTF8Encoding]::new($false))
        try { $json = $reader.ReadToEnd() } finally { $reader.Dispose() }
    } finally { $gzip.Dispose() }
} finally { $inputStream.Dispose() }
$workflow = $json | ConvertFrom-Json -Depth 100
if ($workflow.name -ne '09 - WAF Triage - RQ2 Exclusion Evaluation Batch') { throw 'Unexpected WF-09 name.' }
if (@($workflow.nodes).Count -ne 17) { throw "Unexpected WF-09 node count: $(@($workflow.nodes).Count)." }
if ($workflow.PSObject.Properties.Name -contains 'active') { throw 'WF-09 repository source must not contain active.' }
if ($ValidateOnly) { Write-Host 'WF-09 workflow source decoded and validated successfully.' -ForegroundColor Green; return }
[IO.Directory]::CreateDirectory((Split-Path -Parent $OutputPath)) | Out-Null
[IO.File]::WriteAllText($OutputPath, $json, [Text.UTF8Encoding]::new($false))
Write-Host "WF-09 runtime workflow written to: $OutputPath" -ForegroundColor Green
