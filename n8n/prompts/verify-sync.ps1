<#
.SYNOPSIS
  Verifies the waf-triage-v1 system prompt embedded in WF-02's "Build Prompt Messages"
  node is byte-identical to the committed n8n/prompts/waf-triage-v1.system.md file.

.DESCRIPTION
  Normalization is limited to line endings and a single trailing newline - no other
  difference is tolerated, so the workflow's runtime behavior can never silently drift
  from the versioned prompt asset it claims to use.
#>

$ErrorActionPreference = 'Stop'

$repoRoot = Resolve-Path (Join-Path $PSScriptRoot '..\..')
$workflowPath = Join-Path $repoRoot 'n8n\workflows\02-triage-one-event.json'
$promptPath = Join-Path $PSScriptRoot 'waf-triage-v1.system.md'
$nodeName = 'Build Prompt Messages'

function Normalize-Text {
  param([string]$Text)
  if ($null -eq $Text) { return '' }
  $normalized = $Text -replace "`r`n", "`n"
  $normalized = $normalized -replace "`r", "`n"
  return $normalized.TrimEnd("`n")
}

if (-not (Test-Path -LiteralPath $workflowPath)) {
  Write-Host "Workflow file not found: $($workflowPath)" -ForegroundColor Red
  exit 1
}
if (-not (Test-Path -LiteralPath $promptPath)) {
  Write-Host "Prompt file not found: $($promptPath)" -ForegroundColor Red
  exit 1
}

$workflow = Get-Content -Raw -LiteralPath $workflowPath | ConvertFrom-Json
$matches = @($workflow.nodes | Where-Object { $_.name -eq $nodeName })

if ($matches.Count -ne 1) {
  Write-Host "Expected exactly one node named '$($nodeName)', found $($matches.Count)." -ForegroundColor Red
  exit 1
}

$jsCode = $matches[0].parameters.jsCode
$pattern = 'const systemMessage = `([\s\S]*?)`;'
$regexMatch = [regex]::Match($jsCode, $pattern)

if (-not $regexMatch.Success) {
  Write-Host "Could not locate a 'const systemMessage = \`...\`;' template literal in node '$($nodeName)'." -ForegroundColor Red
  exit 1
}

$embeddedPrompt = $regexMatch.Groups[1].Value
$filePrompt = Get-Content -Raw -LiteralPath $promptPath

$normalizedEmbedded = Normalize-Text $embeddedPrompt
$normalizedFile = Normalize-Text $filePrompt

if ($normalizedEmbedded -ne $normalizedFile) {
  Write-Host "MISMATCH: embedded systemMessage in '$($nodeName)' differs from $($promptPath)." -ForegroundColor Red
  exit 1
}

Write-Host "Prompt sync check passed. Embedded systemMessage matches waf-triage-v1.system.md." -ForegroundColor Green
exit 0
