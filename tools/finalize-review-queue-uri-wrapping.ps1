#Requires -Version 7.0
<#
.SYNOPSIS
Adds display-only wrapping for long WAF request URIs in the generated WF-03 review queue.

.DESCRIPTION
Prevents long, unbroken request URIs from overflowing into adjacent table columns.
This changes CSS only; persisted values, form behavior, review actions, and workflow
semantics remain unchanged.
#>
[CmdletBinding()]
param(
    [Parameter()]
    [string]$RuntimePath = $(Join-Path $PSScriptRoot '../n8n/workflows/03-review-queue-v2.runtime.json')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath $RuntimePath -PathType Leaf)) {
    throw "Generated WF-03 runtime workflow was not found at '$RuntimePath'."
}

$workflow = Get-Content -LiteralPath $RuntimePath -Raw | ConvertFrom-Json -Depth 100
$htmlNodes = @($workflow.nodes | Where-Object { $_.name -eq 'Build Review Queue HTML' })
if ($htmlNodes.Count -ne 1) {
    throw "Expected exactly one WF-03 node named 'Build Review Queue HTML'; found $($htmlNodes.Count)."
}

$code = [string]$htmlNodes[0].parameters.jsCode
$oldCss = '.waf{max-width:460px}.ai{max-width:350px}'
$newCss = '.waf{max-width:460px;overflow-wrap:anywhere;word-break:break-word;white-space:normal}.ai{max-width:350px}'
$count = ([regex]::Matches($code, [regex]::Escape($oldCss))).Count
if ($count -ne 1) {
    throw "Expected exactly one WF-03 WAF-cell CSS anchor; found $count."
}

$code = $code.Replace($oldCss, $newCss)
$htmlNodes[0].parameters.jsCode = $code

foreach ($required in @(
    '.waf{max-width:460px',
    'overflow-wrap:anywhere',
    'word-break:break-word',
    'white-space:normal'
)) {
    if ($htmlNodes[0].parameters.jsCode -notmatch [regex]::Escape($required)) {
        throw "WF-03 URI wrapping finalizer did not generate '$required'."
    }
}

$workflow | ConvertTo-Json -Depth 100 -Compress | Set-Content -LiteralPath $RuntimePath -Encoding utf8NoBOM

Write-Host 'WF-03 long request-URI wrapping finalized:' -ForegroundColor Green
Write-Host "  $RuntimePath"
Write-Host 'Display only: long WAF-cell text may wrap without changing stored request URIs.'
