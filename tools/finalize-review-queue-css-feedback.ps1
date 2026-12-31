#Requires -Version 7.0
<#
.SYNOPSIS
Finalizes the generated WF-03 runtime workflow with sandbox-safe analyst feedback.

.DESCRIPTION
Keeps quick classification decisions and detail saves separate:
- TP/FP/Review submit silently and immediately update the selected state in their row.
- Save validation alone uses the visible confirmation iframe.
- Saving comment/memory cannot overwrite an already persisted quick decision.
#>
[CmdletBinding()]
param(
    [Parameter()]
    [string]$RuntimePath = $(Join-Path $PSScriptRoot '../n8n/workflows/03-review-queue-v2.runtime.json')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Replace-ExactlyOnce {
    param(
        [Parameter(Mandatory)][string]$Text,
        [Parameter(Mandatory)][string]$OldValue,
        [Parameter(Mandatory)][string]$NewValue,
        [Parameter(Mandatory)][string]$Label
    )

    $count = ([regex]::Matches($Text, [regex]::Escape($OldValue))).Count
    if ($count -ne 1) {
        throw "Expected exactly one '$Label' occurrence, found $count."
    }
    return $Text.Replace($OldValue, $NewValue)
}

function Get-ExactlyOneNode {
    param(
        [Parameter(Mandatory)][object]$Workflow,
        [Parameter(Mandatory)][string]$Name
    )

    $matches = @($Workflow.nodes | Where-Object { $_.name -eq $Name })
    if ($matches.Count -ne 1) {
        throw "Expected exactly one WF-03 node named '$Name', found $($matches.Count)."
    }
    return $matches[0]
}

if (-not (Test-Path -LiteralPath $RuntimePath -PathType Leaf)) {
    throw "Generated WF-03 runtime workflow was not found at '$RuntimePath'."
}

$workflow = Get-Content -LiteralPath $RuntimePath -Raw | ConvertFrom-Json -Depth 100
$buildHtml = Get-ExactlyOneNode -Workflow $workflow -Name 'Build Review Queue HTML'
$respondHtml = Get-ExactlyOneNode -Workflow $workflow -Name 'Respond Review Queue HTML'
$validateAction = Get-ExactlyOneNode -Workflow $workflow -Name 'Validate Queue Review Action'
$insertReview = Get-ExactlyOneNode -Workflow $workflow -Name 'Insert Queue Analyst Validation'
$respondAction = Get-ExactlyOneNode -Workflow $workflow -Name 'Respond Queue Action JSON'

$code = [string]$buildHtml.parameters.jsCode

$code = Replace-ExactlyOnce `
    -Text $code `
    -Label 'empty save-feedback placeholder' `
    -OldValue '<div class="save-row"><button class="apply" type="submit">Save validation</button><span class="save-feedback" role="status" aria-live="polite"></span></div>' `
    -NewValue '<div class="save-row"><button class="apply" type="submit">Save validation</button></div>'

# Quick decisions stay on the current page by posting to a hidden iframe. Save validation
# keeps its separate visible result iframe.
$code = Replace-ExactlyOnce `
    -Text $code `
    -Label 'quick-decision form target' `
    -OldValue '<form class="actions" method="post" action="${escapeHtml(actionWebhookUrl)}" target="reviewActionSink">' `
    -NewValue '<form class="actions" method="post" action="${escapeHtml(actionWebhookUrl)}" target="quickDecisionSink">'

$code = Replace-ExactlyOnce `
    -Text $code `
    -Label 'Save validation form target' `
    -OldValue '<form class="comment-form" method="post" action="${escapeHtml(actionWebhookUrl)}" target="reviewActionSink">' `
    -NewValue '<form class="comment-form" method="post" action="${escapeHtml(actionWebhookUrl)}" target="validationResultSink">'

# Tell the server whether this is a quick classification or an explicit detail save.
$quickOld = '        ${reviewHidden}' + "`n" + '        <input type="hidden" name="comment" value="">'
$quickNew = '        ${reviewHidden}' + "`n" + '        <input type="hidden" name="submissionKind" value="QUICK_DECISION">' + "`n" + '        <input type="hidden" name="comment" value="">'
$code = Replace-ExactlyOnce -Text $code -Label 'quick submission kind' -OldValue $quickOld -NewValue $quickNew

$saveOld = '          ${reviewHidden}' + "`n" + '          <label>Classification'
$saveNew = '          ${reviewHidden}' + "`n" + '          <input type="hidden" name="submissionKind" value="SAVE_VALIDATION">' + "`n" + '          <label>Classification'
$code = Replace-ExactlyOnce -Text $code -Label 'Save validation submission kind' -OldValue $saveOld -NewValue $saveNew

# Make the visual state self-contained in the clicked button event. This deliberately
# does not call a separately declared page function: the button directly clears the two
# sibling decisions, selects itself, and synchronizes the Comment / memory classification
# before the native form POST continues into the hidden iframe.
$directHandler = "this.form.querySelectorAll('.btn.tp,.btn.fp,.btn.review').forEach(function(button){button.classList.remove('selected');});this.classList.add('selected');var wrap=this.closest('.actions-wrap');if(wrap){var select=wrap.querySelector('.comment-form select[name=classification]');if(select){select.value=this.value;}}"

$tpOld = '<button class="btn tp${selectedClass(''TRUE_POSITIVE'')}" type="submit" name="classification" value="TRUE_POSITIVE">TP</button>'
$tpNew = '<button class="btn tp${selectedClass(''TRUE_POSITIVE'')}" type="submit" name="classification" value="TRUE_POSITIVE" onpointerdown="' + $directHandler + '" onclick="' + $directHandler + '">TP</button>'
$code = Replace-ExactlyOnce -Text $code -Label 'TP direct row-local selection' -OldValue $tpOld -NewValue $tpNew

$fpOld = '<button class="btn fp${selectedClass(''FALSE_POSITIVE'')}" type="submit" name="classification" value="FALSE_POSITIVE">FP</button>'
$fpNew = '<button class="btn fp${selectedClass(''FALSE_POSITIVE'')}" type="submit" name="classification" value="FALSE_POSITIVE" onpointerdown="' + $directHandler + '" onclick="' + $directHandler + '">FP</button>'
$code = Replace-ExactlyOnce -Text $code -Label 'FP direct row-local selection' -OldValue $fpOld -NewValue $fpNew

$reviewOld = '<button class="btn review${selectedClass(''NEEDS_MANUAL_REVIEW'')}" type="submit" name="classification" value="NEEDS_MANUAL_REVIEW">Review</button>'
$reviewNew = '<button class="btn review${selectedClass(''NEEDS_MANUAL_REVIEW'')}" type="submit" name="classification" value="NEEDS_MANUAL_REVIEW" onpointerdown="' + $directHandler + '" onclick="' + $directHandler + '">Review</button>'
$code = Replace-ExactlyOnce -Text $code -Label 'Review direct row-local selection' -OldValue $reviewOld -NewValue $reviewNew

# Keep the existing page helper synchronized as well for the Comment / memory form path.
$syncOld = "  if (selected) selected.classList.add('selected');" + "`n`n" + '  const statusCell = row.children[6];'
$syncNew = "  if (selected) selected.classList.add('selected');" + "`n`n" + "  const commentClassification = row.querySelector('.comment-form select[name=classification]');" + "`n" + '  if (commentClassification) commentClassification.value = classification;' + "`n`n" + '  const statusCell = row.children[6];'
$code = Replace-ExactlyOnce -Text $code -Label 'comment classification synchronization' -OldValue $syncOld -NewValue $syncNew

$oldIframe = '<iframe name="reviewActionSink" title="Review action response" style="display:none" aria-hidden="true"></iframe><div class="table-wrap"><table>'
$newIframe = '<iframe name="quickDecisionSink" title="Quick decision response" style="display:none" aria-hidden="true"></iframe><iframe name="validationResultSink" class="validation-result" title="Validation save result"></iframe><div class="table-wrap"><table>'
$code = Replace-ExactlyOnce -Text $code -Label 'separate review-action response iframes' -OldValue $oldIframe -NewValue $newIframe

$cssMarker = '.save-feedback.visible{opacity:1}'
$cssAddition = '.validation-result{position:fixed;right:20px;bottom:20px;width:230px;height:48px;border:0;background:transparent;z-index:50;pointer-events:none}'
$code = Replace-ExactlyOnce `
    -Text $code `
    -Label 'visible Save validation feedback iframe CSS' `
    -OldValue $cssMarker `
    -NewValue ($cssMarker + "`n" + $cssAddition)

$buildHtml.parameters.jsCode = $code

# Parse the explicit persistence intent server-side.
$actionCode = [string]$validateAction.parameters.jsCode
$actionCode = Replace-ExactlyOnce `
    -Text $actionCode `
    -Label 'submission-kind validation' `
    -OldValue "const reusableKnowledge = body.reusableKnowledge === true || String(body.reusableKnowledge ?? '').toLowerCase() === 'true';" `
    -NewValue "const reusableKnowledge = body.reusableKnowledge === true || String(body.reusableKnowledge ?? '').toLowerCase() === 'true';`nconst submissionKind = cleanString(body.submissionKind || 'QUICK_DECISION', 32, 'submissionKind').toUpperCase();`nif (!['QUICK_DECISION', 'SAVE_VALIDATION'].includes(submissionKind)) throw new Error('WF-03 queue action validation failed: submissionKind is invalid.');"
$actionCode = Replace-ExactlyOnce `
    -Text $actionCode `
    -Label 'submission-kind output' `
    -OldValue "  reviewSessionToken,`n} }];" `
    -NewValue "  reviewSessionToken,`n  submissionKind,`n} }];"
$validateAction.parameters.jsCode = $actionCode

$insertReview.parameters.options.queryReplacement = '={{ [ $json.triageResultId, $json.analystKey, $json.validationPurpose, $json.classification, $json.comment, $json.reusableKnowledge, $json.reviewSessionToken, $json.submissionKind ] }}'

# Permit the result iframe under the page CSP.
$cspHeaders = @(
    $respondHtml.parameters.options.responseHeaders.entries |
        Where-Object { $_.name -eq 'Content-Security-Policy' }
)
if ($cspHeaders.Count -ne 1) {
    throw "Expected exactly one Content-Security-Policy header on the WF-03 HTML response, found $($cspHeaders.Count)."
}
if ([string]$cspHeaders[0].value -notmatch '(?:^|;)\s*frame-src\s') {
    $cspHeaders[0].value = ([string]$cspHeaders[0].value).TrimEnd(';') + "; frame-src 'self'"
}

$successHtml = @'
<!doctype html><html lang="en"><head><meta charset="utf-8"><style>
html,body{width:100%;height:100%;margin:0;background:transparent;overflow:hidden}
body{box-sizing:border-box;display:flex;align-items:center;justify-content:center;font:700 13px system-ui,-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;color:#087a36;background:#e8f7ee;border:1px solid #83d2a0;border-radius:8px;opacity:0;animation:wf03Saved 2.5s ease forwards}
@keyframes wf03Saved{0%{opacity:0;transform:translateY(4px)}8%,80%{opacity:1;transform:translateY(0)}100%{opacity:0;transform:translateY(4px)}}
</style></head><body>✓ Validation saved!</body></html>
'@

# Both POST types receive this response, but only validationResultSink is visible.
$respondAction.parameters = [pscustomobject]@{
    respondWith = 'text'
    responseBody = $successHtml.Trim()
    options = [pscustomobject]@{
        responseHeaders = [pscustomobject]@{
            entries = @(
                [pscustomobject]@{ name = 'Content-Type'; value = 'text/html; charset=utf-8' },
                [pscustomobject]@{ name = 'Cache-Control'; value = 'no-store' },
                [pscustomobject]@{ name = 'X-Content-Type-Options'; value = 'nosniff' }
            )
        }
    }
}

foreach ($requiredPattern in @(
    'target="quickDecisionSink"',
    'target="validationResultSink"',
    'name="submissionKind" value="QUICK_DECISION"',
    'name="submissionKind" value="SAVE_VALIDATION"',
    'onpointerdown="this.form.querySelectorAll(',
    'onclick="this.form.querySelectorAll(',
    'this.classList.add(''selected'')',
    'select.value=this.value',
    'name="quickDecisionSink"',
    'name="validationResultSink"',
    'class="validation-result"'
)) {
    if ($buildHtml.parameters.jsCode -notmatch [regex]::Escape($requiredPattern)) {
        throw "WF-03 interaction finalizer did not generate '$requiredPattern'."
    }
}

# Other page-level forms may legitimately use target="_top". Only the quick-decision
# action form is required to stay in-place, and its exact hidden-iframe target is already
# asserted above.
$quickDecisionTopPattern = '<form class=\"actions\"[^>]*target=\"_top\"'
if ($buildHtml.parameters.jsCode -match $quickDecisionTopPattern) {
    throw 'WF-03 quick-decision action form must stay on the current page.'
}
if ($buildHtml.parameters.jsCode -match [regex]::Escape('.btn.tp:focus')) {
    throw 'WF-03 quick-decision selection must not rely on focus state.'
}
if ($validateAction.parameters.jsCode -notmatch [regex]::Escape('submissionKind')) {
    throw 'WF-03 action validator must carry submissionKind.'
}
if ($insertReview.parameters.options.queryReplacement -notmatch [regex]::Escape('$json.submissionKind')) {
    throw 'WF-03 PostgreSQL replacement list must carry submissionKind.'
}
if ($respondAction.parameters.respondWith -ne 'text' -or
    [string]$respondAction.parameters.responseBody -notmatch [regex]::Escape('Validation saved!')) {
    throw 'WF-03 server-confirmed validation feedback response was not generated.'
}

$workflow | ConvertTo-Json -Depth 100 -Compress | Set-Content -LiteralPath $RuntimePath -Encoding utf8NoBOM

Write-Host 'WF-03 interaction feedback finalized:' -ForegroundColor Green
Write-Host "  $RuntimePath"
Write-Host 'Quick decisions:   direct row-local selection + silent response iframe'
Write-Host 'Detail save:       preserves already persisted quick classification'
Write-Host 'Save validation:   separate visible confirmation iframe only'
