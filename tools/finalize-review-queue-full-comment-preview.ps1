#Requires -Version 7.0
<#
.SYNOPSIS
Adds a compact, expandable full-text analyst-comment preview to WF-03.

.DESCRIPTION
The review queue keeps table rows compact by showing a shortened comment preview,
but lets the analyst expand the exact persisted comment inline with native HTML
<details>/<summary>. No comment data is shortened in storage or form editing.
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
$matches = @($workflow.nodes | Where-Object { $_.name -eq 'Build Review Queue HTML' })
if ($matches.Count -ne 1) {
    throw "Expected exactly one WF-03 node 'Build Review Queue HTML'; found $($matches.Count)."
}

$node = $matches[0]
$code = [string]$node.parameters.jsCode

$anchor = "const rowsHtml = rows.map((row) => {"
$helper = @'
function renderAnalystComment(value) {
  const text = String(value ?? '').trim();
  if (!text) return '';
  const preview = short(text.replace(/\s+/g, ' '), 180);
  return '<details class="analyst-comment"><summary>'
    + escapeHtml(preview)
    + ' <span class="show-full">[Show full]</span></summary><pre>'
    + escapeHtml(text)
    + '</pre></details>';
}

const rowsHtml = rows.map((row) => {
'@

$anchorCount = ([regex]::Matches($code, [regex]::Escape($anchor))).Count
if ($anchorCount -ne 1) {
    throw "Expected exactly one WF-03 rows renderer anchor; found $anchorCount."
}
$code = $code.Replace($anchor, $helper.TrimEnd("`r", "`n"))

$oldComment = '<div class="muted comment">${escapeHtml(short(row.analyst_comment, 300))}</div>'
$newComment = '${renderAnalystComment(row.analyst_comment)}'
$commentCount = ([regex]::Matches($code, [regex]::Escape($oldComment))).Count
if ($commentCount -ne 1) {
    throw "Expected exactly one shortened analyst-comment renderer; found $commentCount."
}
$code = $code.Replace($oldComment, $newComment)

$styleAnchor = '</style>'
$styleAddition = @'
.analyst-comment{margin-top:6px;max-width:680px}
.analyst-comment summary{cursor:pointer;color:#475467;line-height:1.35}
.analyst-comment .show-full{font-weight:700;color:#344054;white-space:nowrap}
.analyst-comment[open] .show-full{display:none}
.analyst-comment pre{margin:6px 0 0;padding:8px;border-radius:6px;background:#f8fafc;white-space:pre-wrap;overflow-wrap:anywhere;font:inherit;color:#344054}
</style>
'@
$styleCount = ([regex]::Matches($code, [regex]::Escape($styleAnchor))).Count
if ($styleCount -ne 1) {
    throw "Expected exactly one WF-03 style closing tag; found $styleCount."
}
$code = $code.Replace($styleAnchor, $styleAddition.TrimEnd("`r", "`n"))

$node.parameters.jsCode = $code

foreach ($required in @('renderAnalystComment', '[Show full]', 'analyst-comment', 'escapeHtml(text)')) {
    if ($node.parameters.jsCode -notmatch [regex]::Escape($required)) {
        throw "WF-03 full-comment preview did not generate '$required'."
    }
}
if ($node.parameters.jsCode -match [regex]::Escape('escapeHtml(short(row.analyst_comment, 300))')) {
    throw 'WF-03 still renders the old fixed-length analyst-comment preview.'
}

$workflow | ConvertTo-Json -Depth 100 -Compress | Set-Content -LiteralPath $RuntimePath -Encoding utf8NoBOM

Write-Host 'WF-03 expandable analyst-comment preview applied:' -ForegroundColor Green
Write-Host "  $RuntimePath"
Write-Host 'Collapsed: compact preview + [Show full]'
Write-Host 'Expanded:  complete persisted analyst comment'
