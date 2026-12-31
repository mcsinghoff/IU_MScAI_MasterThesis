#Requires -Version 7.0
<#
.SYNOPSIS
Allows normal multi-line analyst comments in the generated WF-03 review queue.

.DESCRIPTION
The generic WF-03 action string validator intentionally rejects ASCII control
characters, but that also rejects CR/LF submitted by the Comment textarea. This
finalizer gives the comment field its own bounded validator: CRLF/CR are normalized
to LF, tabs and LF are allowed, and all other C0/DEL control characters remain
rejected.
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
$matches = @($workflow.nodes | Where-Object { $_.name -eq 'Validate Queue Review Action' })
if ($matches.Count -ne 1) {
    throw "Expected exactly one WF-03 node 'Validate Queue Review Action'; found $($matches.Count)."
}

$node = $matches[0]
$code = [string]$node.parameters.jsCode
$old = "const comment = cleanString(body.comment, 4000, 'comment');"
$new = @'
const comment = String(body.comment ?? '').replace(/\r\n?/g, '\n').trim();
if (comment.length > 4000 || /[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/.test(comment)) {
  throw new Error('WF-03 queue action validation failed: comment is invalid.');
}
'@.TrimEnd("`r", "`n")

$count = ([regex]::Matches($code, [regex]::Escape($old))).Count
if ($count -ne 1) {
    throw "Expected exactly one WF-03 comment validation statement; found $count."
}

$code = $code.Replace($old, $new)
$node.parameters.jsCode = $code

if ($node.parameters.jsCode -notmatch [regex]::Escape("replace(/\r\n?/g, '\n')")) {
    throw 'WF-03 multi-line comment normalization was not generated.'
}
if ($node.parameters.jsCode -match [regex]::Escape("cleanString(body.comment, 4000, 'comment')")) {
    throw 'WF-03 comment still uses the single-line control-character validator.'
}

$workflow | ConvertTo-Json -Depth 100 -Compress | Set-Content -LiteralPath $RuntimePath -Encoding utf8NoBOM

Write-Host 'WF-03 multi-line analyst comment support applied:' -ForegroundColor Green
Write-Host "  $RuntimePath"
Write-Host 'Comment normalization: CRLF/CR -> LF'
Write-Host 'Allowed whitespace:     LF and TAB'
Write-Host 'Rejected controls:      remaining C0 controls and DEL'
