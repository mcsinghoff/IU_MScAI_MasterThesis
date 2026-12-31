#Requires -Version 7.0
<#
.SYNOPSIS
Makes WF-03 quick decisions refresh from authoritative server state.

.DESCRIPTION
Leaves Save validation behavior unchanged, but sends TP/FP/Review through the top
page and returns HTTP 303 to the queue. This avoids relying on sandboxed browser
JavaScript for the visible selected state. The redirect preserves the current queue
filters/page and anchors back to the reviewed row.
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
$validateAction = Get-ExactlyOneNode -Workflow $workflow -Name 'Validate Queue Review Action'
$buildActionResponse = Get-ExactlyOneNode -Workflow $workflow -Name 'Build Queue Action Response'
$respondAction = Get-ExactlyOneNode -Workflow $workflow -Name 'Respond Queue Action JSON'

$htmlCode = [string]$buildHtml.parameters.jsCode
$htmlCode = Replace-ExactlyOnce `
    -Text $htmlCode `
    -Label 'quick decision top-level target' `
    -OldValue '<form class="actions" method="post" action="${escapeHtml(actionWebhookUrl)}" target="quickDecisionSink">' `
    -NewValue '<form class="actions" method="post" action="${escapeHtml(actionWebhookUrl)}" target="_top">'

$htmlCode = Replace-ExactlyOnce `
    -Text $htmlCode `
    -Label 'remove obsolete quick decision iframe' `
    -OldValue '<iframe name="quickDecisionSink" title="Quick decision response" style="display:none" aria-hidden="true"></iframe><iframe name="validationResultSink" class="validation-result" title="Validation save result"></iframe>' `
    -NewValue '<iframe name="validationResultSink" class="validation-result" title="Validation save result"></iframe>'
$buildHtml.parameters.jsCode = $htmlCode

$actionCode = [string]$validateAction.parameters.jsCode
$marker = "if (!['QUICK_DECISION', 'SAVE_VALIDATION'].includes(submissionKind)) throw new Error('WF-03 queue action validation failed: submissionKind is invalid.');"
$addition = @'
if (!['QUICK_DECISION', 'SAVE_VALIDATION'].includes(submissionKind)) throw new Error('WF-03 queue action validation failed: submissionKind is invalid.');
const returnReviewed = cleanString(body.returnReviewed || 'ALL', 16, 'returnReviewed').toUpperCase();
const returnRuleId = cleanString(body.returnRuleId, 16, 'returnRuleId');
const returnApplicationKey = cleanString(body.returnApplicationKey, 128, 'returnApplicationKey');
const returnAiClassification = cleanString(body.returnAiClassification, 32, 'returnAiClassification');
const returnSort = cleanString(body.returnSort, 32, 'returnSort');
const returnPageSize = integerInRange(body.returnPageSize || 25, 10, 100, 'returnPageSize');
const returnPage = integerInRange(body.returnPage || 1, 1, 1000000, 'returnPage');
'@
$actionCode = Replace-ExactlyOnce -Text $actionCode -Label 'queue return-state validation' -OldValue $marker -NewValue $addition.TrimEnd([char[]]"`r`n")

$outputOld = "  submissionKind,`n} }];"
$outputNew = @'
  submissionKind,
  returnReviewed,
  returnRuleId,
  returnApplicationKey,
  returnAiClassification,
  returnSort,
  returnPageSize,
  returnPage,
} }];
'@
$actionCode = Replace-ExactlyOnce -Text $actionCode -Label 'queue return-state output' -OldValue $outputOld -NewValue $outputNew.TrimEnd([char[]]"`r`n")
$validateAction.parameters.jsCode = $actionCode

$responseCode = [string]$buildActionResponse.parameters.jsCode
$responseCode = Replace-ExactlyOnce `
    -Text $responseCode `
    -Label 'validated action reference' `
    -OldValue 'const row = $input.first().json;' `
    -NewValue "const row = `$input.first().json;`nconst action = `$('Validate Queue Review Action').first().json;"

# Insert the redirect construction immediately before the single response return. This is
# deliberately narrower than matching the preceding validation block byte-for-byte.
$redirectConstruction = @'
const actionWebhookUrl = String($('Review Action POST').first().json.webhookUrl ?? '').trim();
if (!/^https?:\/\//i.test(actionWebhookUrl)) {
  throw new Error('WF-03 queue action response failed: action webhook URL is unavailable.');
}
const queueUrl = new URL(actionWebhookUrl.replace(/waf-triage-review-action-v2\/?$/, 'waf-triage-review-queue-v2'));
queueUrl.searchParams.set('analyst_key', action.analystKey);
queueUrl.searchParams.set('validation_purpose', action.validationPurpose);
queueUrl.searchParams.set('reviewed', action.returnReviewed || 'ALL');
if (action.returnRuleId) queueUrl.searchParams.set('rule_id', action.returnRuleId);
if (action.returnApplicationKey) queueUrl.searchParams.set('application_key', action.returnApplicationKey);
if (action.returnAiClassification) queueUrl.searchParams.set('ai_classification', action.returnAiClassification);
if (action.returnSort) queueUrl.searchParams.set('sort', action.returnSort);
queueUrl.searchParams.set('page_size', String(action.returnPageSize || 25));
queueUrl.searchParams.set('page', String(action.returnPage || 1));
queueUrl.hash = `row-${Number(row.triage_result_id)}`;
'@
$redirectConstruction = $redirectConstruction.TrimEnd([char[]]"`r`n")
$responseCode = Replace-ExactlyOnce `
    -Text $responseCode `
    -Label 'quick decision redirect construction' `
    -OldValue 'return [{ json: {' `
    -NewValue ($redirectConstruction + "`n`nreturn [{ json: {")

$returnMarker = "  validatedAt: row.validated_at,`n} }];"
$returnReplacement = @'
  validatedAt: row.validated_at,
  submissionKind: action.submissionKind,
  redirectUrl: queueUrl.toString(),
} }];
'@
$responseCode = Replace-ExactlyOnce -Text $responseCode -Label 'redirect response fields' -OldValue $returnMarker -NewValue $returnReplacement.TrimEnd([char[]]"`r`n")
$buildActionResponse.parameters.jsCode = $responseCode

if ($null -eq $respondAction.parameters.options.PSObject.Properties['responseCode']) {
    $respondAction.parameters.options | Add-Member -NotePropertyName responseCode -NotePropertyValue '={{ $json.submissionKind === "QUICK_DECISION" ? 303 : 200 }}'
}
else {
    $respondAction.parameters.options.responseCode = '={{ $json.submissionKind === "QUICK_DECISION" ? 303 : 200 }}'
}

$headers = @($respondAction.parameters.options.responseHeaders.entries)
if (@($headers | Where-Object { $_.name -ieq 'Location' }).Count -ne 0) {
    throw 'WF-03 quick-refresh finalizer expected no pre-existing Location response header.'
}
$headers += [pscustomobject]@{
    name = 'Location'
    value = '={{ $json.redirectUrl }}'
}
$respondAction.parameters.options.responseHeaders.entries = $headers

foreach ($required in @(
    'target="_top"',
    'target="validationResultSink"',
    'onpointerdown="markDecisionLocal(',
    'onclick="markDecisionLocal('
)) {
    if ([string]$buildHtml.parameters.jsCode -notmatch [regex]::Escape($required)) {
        throw "WF-03 quick-refresh output is missing '$required'."
    }
}
if ([string]$buildHtml.parameters.jsCode -match [regex]::Escape('quickDecisionSink')) {
    throw 'WF-03 quick decisions must no longer depend on a hidden response iframe.'
}
if ([string]$buildActionResponse.parameters.jsCode -notmatch [regex]::Escape('queueUrl.hash =')) {
    throw 'WF-03 quick decisions must redirect back to the same row.'
}
if ([string]$respondAction.parameters.options.responseCode -notmatch '303') {
    throw 'WF-03 quick decisions must use HTTP 303 after persistence.'
}
if (@($respondAction.parameters.options.responseHeaders.entries | Where-Object { $_.name -ieq 'Location' }).Count -ne 1) {
    throw 'WF-03 quick decisions must emit exactly one Location header.'
}

$workflow | ConvertTo-Json -Depth 100 -Compress | Set-Content -LiteralPath $RuntimePath -Encoding utf8NoBOM

Write-Host 'WF-03 quick-decision refresh finalized:' -ForegroundColor Green
Write-Host "  $RuntimePath"
Write-Host 'TP / FP / Review: server save -> HTTP 303 -> same queue row'
Write-Host 'Save validation:   unchanged; visible green confirmation iframe'
