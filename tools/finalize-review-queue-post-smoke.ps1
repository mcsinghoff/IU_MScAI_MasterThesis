#Requires -Version 7.0
<#
.SYNOPSIS
Applies the post-smoke-test WF-03 review-queue fixes to the generated Route-v2 runtime workflow.

.DESCRIPTION
This finalizer keeps the existing sandbox-safe Route-v2 implementation and adds the
behaviour validated during the 12-event smoke test:
- canonical user-facing workflow name `03 - WAF Triage - Review Queue`;
- run ID/name visibility and run filtering;
- editable persisted classification/comment/reusable-memory values;
- click-again clearing of an accidental quick decision without deleting history;
- visible Save validation confirmation while the entered values remain editable in-place.
#>
[CmdletBinding()]
param(
    [Parameter()]
    [string]$RuntimePath = $(Join-Path $PSScriptRoot '../n8n/workflows/03-review-queue-v2.runtime.json')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-OneNode {
    param(
        [Parameter(Mandatory)][object]$Workflow,
        [Parameter(Mandatory)][string]$Name
    )
    $matches = @($Workflow.nodes | Where-Object { $_.name -eq $Name })
    if ($matches.Count -ne 1) {
        throw "Expected exactly one WF-03 node '$Name'; found $($matches.Count)."
    }
    return $matches[0]
}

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

if (-not (Test-Path -LiteralPath $RuntimePath -PathType Leaf)) {
    throw "Generated WF-03 runtime workflow was not found at '$RuntimePath'."
}

$loadSqlPath = Join-Path $PSScriptRoot '../infra/database/queries/wf03/load-review-queue-v3.sql'
$writeSqlPath = Join-Path $PSScriptRoot '../infra/database/queries/wf03/insert-queue-review-v3.sql'
foreach ($path in @($loadSqlPath, $writeSqlPath)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "Required WF-03 post-smoke SQL file was not found at '$path'."
    }
}

$workflow = Get-Content -LiteralPath $RuntimePath -Raw | ConvertFrom-Json -Depth 100
$workflow.name = '03 - WAF Triage - Review Queue'

$validateQueue = Get-OneNode -Workflow $workflow -Name 'Validate Queue Request'
$loadQueue = Get-OneNode -Workflow $workflow -Name 'Load Review Queue'
$buildHtml = Get-OneNode -Workflow $workflow -Name 'Build Review Queue HTML'
$validateAction = Get-OneNode -Workflow $workflow -Name 'Validate Queue Review Action'
$insertReview = Get-OneNode -Workflow $workflow -Name 'Insert Queue Analyst Validation'
$buildActionResponse = Get-OneNode -Workflow $workflow -Name 'Build Queue Action Response'
$respondAction = Get-OneNode -Workflow $workflow -Name 'Respond Queue Action JSON'

$validateQueue.parameters.jsCode = @'
const request = $input.first().json;
const query = request.query ?? {};

function cleanString(value, maxLength, label) {
  const text = String(value ?? '').trim();
  if (text.length > maxLength || /[\u0000-\u001F\u007F]/.test(text)) {
    throw new Error(`WF-03 queue validation failed: ${label} is invalid.`);
  }
  return text;
}
function positiveInteger(value, fallback, min, max, label) {
  if (value === undefined || value === null || value === '') return fallback;
  const number = Number(value);
  if (!Number.isInteger(number) || number < min || number > max) {
    throw new Error(`WF-03 queue validation failed: ${label} must be an integer between ${min} and ${max}.`);
  }
  return number;
}

const analystKeyInput = cleanString(query.analyst_key, 128, 'analyst_key');
const ready = analystKeyInput.length > 0;
const analystKey = ready ? analystKeyInput : '__UNSET__';
const validationPurpose = cleanString(query.validation_purpose || 'FEEDBACK', 32, 'validation_purpose');
const allowedPurposes = ['FEEDBACK', 'GROUND_TRUTH', 'ADJUDICATION'];
if (!allowedPurposes.includes(validationPurpose)) {
  throw new Error(`WF-03 queue validation failed: validation_purpose must be one of ${allowedPurposes.join(', ')}.`);
}
const blinded = validationPurpose !== 'FEEDBACK';
const reviewedFilter = cleanString(query.reviewed || 'ALL', 16, 'reviewed').toUpperCase();
if (!['PENDING', 'REVIEWED', 'ALL'].includes(reviewedFilter)) {
  throw new Error('WF-03 queue validation failed: reviewed must be PENDING, REVIEWED, or ALL.');
}
const rulePrefix = cleanString(query.rule_id, 16, 'rule_id');
if (rulePrefix && !/^[0-9]+$/.test(rulePrefix)) {
  throw new Error('WF-03 queue validation failed: rule_id must contain digits only.');
}
const applicationKey = cleanString(query.application_key, 128, 'application_key');
const experimentRunIdText = cleanString(query.experiment_run_id, 32, 'experiment_run_id');
let experimentRunId = null;
if (experimentRunIdText) {
  if (!/^[1-9][0-9]*$/.test(experimentRunIdText)) {
    throw new Error('WF-03 queue validation failed: experiment_run_id must be a positive integer.');
  }
  experimentRunId = Number(experimentRunIdText);
  if (!Number.isSafeInteger(experimentRunId)) {
    throw new Error('WF-03 queue validation failed: experiment_run_id is too large.');
  }
}
let aiClassification = cleanString(query.ai_classification, 32, 'ai_classification');
if (aiClassification && !['TRUE_POSITIVE', 'FALSE_POSITIVE', 'NEEDS_MANUAL_REVIEW'].includes(aiClassification)) {
  throw new Error('WF-03 queue validation failed: ai_classification is invalid.');
}
if (blinded) aiClassification = '';
const feedbackSorts = ['CONFIDENCE_ASC', 'CONFIDENCE_DESC', 'RULE_ID', 'APPLICATION', 'EVENT_TIME_ASC', 'EVENT_TIME_DESC'];
const blindedSorts = ['RULE_ID', 'APPLICATION', 'EVENT_TIME_ASC', 'EVENT_TIME_DESC'];
let sortKey = cleanString(query.sort || (blinded ? 'EVENT_TIME_ASC' : 'CONFIDENCE_ASC'), 32, 'sort').toUpperCase();
const allowedSorts = blinded ? blindedSorts : feedbackSorts;
if (!allowedSorts.includes(sortKey)) sortKey = blinded ? 'EVENT_TIME_ASC' : 'CONFIDENCE_ASC';
const pageSize = positiveInteger(query.page_size, 25, 10, 100, 'page_size');
const page = positiveInteger(query.page, 1, 1, 1000000, 'page');
const pageOffset = (page - 1) * pageSize;

return [{ json: {
  analystKey,
  analystKeyInput,
  validationPurpose,
  blinded,
  reviewedFilter,
  rulePrefix,
  applicationKey,
  experimentRunId,
  aiClassification,
  sortKey,
  pageSize,
  page,
  pageOffset,
  ready,
} }];
'@

$loadQueue.parameters.query = (Get-Content -LiteralPath $loadSqlPath -Raw).Replace("`r`n", "`n").TrimEnd("`n")
$loadQueue.parameters.options.queryReplacement = '={{ [ $json.analystKey, $json.validationPurpose, $json.blinded, $json.reviewedFilter, $json.rulePrefix, $json.applicationKey, $json.aiClassification, $json.sortKey, $json.pageSize, $json.pageOffset, $json.ready, $json.experimentRunId ] }}'
$insertReview.parameters.query = (Get-Content -LiteralPath $writeSqlPath -Raw).Replace("`r`n", "`n").TrimEnd("`n")
$insertReview.parameters.options.queryReplacement = '={{ [ $json.triageResultId, $json.analystKey, $json.validationPurpose, $json.classification, $json.comment, $json.reusableKnowledge, $json.reviewSessionToken, $json.submissionKind ] }}'

$validateAction.parameters.jsCode = @'
const request = $input.first().json;
const body = request.body ?? {};
function cleanString(value, maxLength, label) {
  const text = String(value ?? '').trim();
  if (text.length > maxLength || /[\u0000-\u001F\u007F]/.test(text)) {
    throw new Error(`WF-03 queue action validation failed: ${label} is invalid.`);
  }
  return text;
}
function positiveInteger(value, label) {
  const number = Number(value);
  if (!Number.isSafeInteger(number) || number <= 0) {
    throw new Error(`WF-03 queue action validation failed: ${label} must be a positive integer.`);
  }
  return number;
}
const triageResultId = positiveInteger(body.triageResultId, 'triageResultId');
const analystKey = cleanString(body.analystKey, 128, 'analystKey');
if (!analystKey) throw new Error('WF-03 queue action validation failed: analystKey is required.');
const validationPurpose = cleanString(body.validationPurpose || 'FEEDBACK', 32, 'validationPurpose').toUpperCase();
if (!['FEEDBACK', 'GROUND_TRUTH', 'ADJUDICATION'].includes(validationPurpose)) {
  throw new Error('WF-03 queue action validation failed: validationPurpose is invalid.');
}
const classification = cleanString(body.classification, 32, 'classification').toUpperCase();
if (!['TRUE_POSITIVE', 'FALSE_POSITIVE', 'NEEDS_MANUAL_REVIEW'].includes(classification)) {
  throw new Error('WF-03 queue action validation failed: classification is invalid.');
}
const comment = cleanString(body.comment, 4000, 'comment');
const reusableKnowledge = body.reusableKnowledge === true || String(body.reusableKnowledge ?? '').toLowerCase() === 'true';
const submissionKind = cleanString(body.submissionKind || 'QUICK_DECISION', 32, 'submissionKind').toUpperCase();
if (!['QUICK_DECISION', 'SAVE_VALIDATION', 'CLEAR_VALIDATION'].includes(submissionKind)) {
  throw new Error('WF-03 queue action validation failed: submissionKind is invalid.');
}
if (submissionKind === 'CLEAR_VALIDATION' && reusableKnowledge) {
  throw new Error('WF-03 queue action validation failed: clearing a validation cannot request reusable knowledge.');
}
if (reusableKnowledge && validationPurpose !== 'FEEDBACK') {
  throw new Error('WF-03 queue action validation failed: reusable knowledge can only be requested from FEEDBACK.');
}
if (reusableKnowledge && !comment) {
  throw new Error('WF-03 queue action validation failed: a comment is required for reusable knowledge.');
}
const reviewSessionToken = cleanString(body.reviewSessionToken, 64, 'reviewSessionToken');
if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(reviewSessionToken)) {
  throw new Error('WF-03 queue action validation failed: reviewSessionToken is invalid.');
}
return [{ json: {
  triageResultId,
  analystKey,
  validationPurpose,
  classification,
  comment,
  reusableKnowledge: submissionKind === 'CLEAR_VALIDATION' ? false : reusableKnowledge,
  reviewSessionToken,
  submissionKind,
} }];
'@

$buildActionResponse.parameters.jsCode = @'
const row = $input.first().json;
const request = $('Validate Queue Review Action').first().json;
if (!row.session_valid) {
  throw new Error('WF-03 queue action failed: review session is missing or expired. Reload the queue and retry.');
}
const clearedNow = row.cleared_now === true || String(row.cleared_now ?? '').toLowerCase() === 'true';
if (!clearedNow) {
  const validationId = Number(row.analyst_validation_id);
  if (!Number.isSafeInteger(validationId) || validationId <= 0) {
    throw new Error('WF-03 queue action failed: no analyst validation was persisted.');
  }
}
return [{ json: {
  ok: true,
  analystValidationId: row.analyst_validation_id === null || row.analyst_validation_id === undefined ? null : Number(row.analyst_validation_id),
  triageResultId: Number(request.triageResultId),
  eventId: row.event_id === null || row.event_id === undefined ? null : Number(row.event_id),
  analystKey: request.analystKey,
  validationPurpose: request.validationPurpose,
  classification: request.classification,
  reusableKnowledge: clearedNow ? false : Boolean(row.reusable_knowledge),
  memoryCandidateRequested: clearedNow ? false : Boolean(row.reusable_knowledge),
  insertedNow: Boolean(row.inserted_now),
  clearedNow,
  validatedAt: row.validated_at ?? null,
} }];
'@

$code = [string]$buildHtml.parameters.jsCode
$applicationField = '<div class="field"><label for="applicationKey">Application</label><input id="applicationKey" name="application_key" value="${escapeHtml(state.applicationKey)}" placeholder="APP-002"></div>'
$runField = $applicationField + "`n    " + '<div class="field compact"><label for="experimentRunId">Experiment run ID</label><input id="experimentRunId" name="experiment_run_id" inputmode="numeric" value="${escapeHtml(state.experimentRunId ?? '''')}" placeholder="2"></div>'
$code = Replace-ExactlyOnce -Text $code -OldValue $applicationField -NewValue $runField -Label 'experiment-run filter insertion'

$oldHidden = '`<input type="hidden" name="returnApplicationKey" value="${escapeHtml(state.applicationKey)}">`,'
$newHidden = $oldHidden + "`n    " + '`<input type="hidden" name="returnExperimentRunId" value="${escapeHtml(state.experimentRunId ?? '''')}">`,'
if ($code.Contains($oldHidden)) {
    $code = $code.Replace($oldHidden, $newHidden)
}

# Keep the original eight-column layout so existing row-local status update helpers keep
# their stable cell indices. Run provenance is rendered inside the Triage ID cell.
$oldTriageCell = '<td class="id">${Number(row.triage_result_id)}</td>'
$newTriageCell = '<td class="id"><strong>${Number(row.triage_result_id)}</strong><div class="muted">Run ${Number(row.experiment_run_id)} · ${escapeHtml(row.run_name ?? '''')}</div></td>'
$code = Replace-ExactlyOnce -Text $code -OldValue $oldTriageCell -NewValue $newTriageCell -Label 'run provenance in triage cell'
$code = Replace-ExactlyOnce -Text $code -OldValue '<th>Triage ID</th>' -NewValue '<th>Triage ID / Run</th>' -Label 'run provenance header'

$oldHandler = "this.form.querySelectorAll('.btn.tp,.btn.fp,.btn.review').forEach(function(button){button.classList.remove('selected');});this.classList.add('selected');var wrap=this.closest('.actions-wrap');if(wrap){var select=wrap.querySelector('.comment-form select[name=classification]');if(select){select.value=this.value;}}"
$newHandler = "if(event.type==='click'&&this.dataset.pointerHandled==='1'){delete this.dataset.pointerHandled;}else{var wasSelected=this.classList.contains('selected');this.form.querySelectorAll('.btn.tp,.btn.fp,.btn.review').forEach(function(button){button.classList.remove('selected');});var mode=this.form.querySelector('input[name=submissionKind]');if(wasSelected){if(mode){mode.value='CLEAR_VALIDATION';}}else{this.classList.add('selected');if(mode){mode.value='QUICK_DECISION';}}var wrap=this.closest('.actions-wrap');if(wrap){var select=wrap.querySelector('.comment-form select[name=classification]');if(select){select.value=this.value;}}if(event.type==='pointerdown'){this.dataset.pointerHandled='1';}}"
$handlerCount = ([regex]::Matches($code, [regex]::Escape($oldHandler))).Count
if ($handlerCount -lt 3) {
    throw "Expected the WF-03 direct quick-decision handler at least three times; found $handlerCount."
}
$code = $code.Replace($oldHandler, $newHandler)

$buildHtml.parameters.jsCode = $code

# The visible iframe provides a persistent, server-confirmed save response without
# navigating the review page. Because the form itself remains in the page, the analyst's
# text/checkbox values stay editable immediately; on any later reload they are prefilled
# from analyst_validation by the queue query.
$successHtml = @'
<!doctype html><html lang="en"><head><meta charset="utf-8"><style>
html,body{width:100%;height:100%;margin:0;background:transparent;overflow:hidden}
body{box-sizing:border-box;display:flex;align-items:center;justify-content:center;font:700 13px system-ui,-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;color:#087a36;background:#e8f7ee;border:1px solid #83d2a0;border-radius:8px;opacity:0;animation:wf03Saved 3.5s ease forwards}
@keyframes wf03Saved{0%{opacity:0;transform:translateY(4px)}8%,88%{opacity:1;transform:translateY(0)}100%{opacity:0;transform:translateY(4px)}}
</style></head><body>✓ Validation saved!</body></html>
'@
$respondAction.parameters.responseBody = $successHtml.Trim()

$workflow | ConvertTo-Json -Depth 100 -Compress | Set-Content -LiteralPath $RuntimePath -Encoding utf8NoBOM

Write-Host 'WF-03 post-smoke UX fixes applied:' -ForegroundColor Green
Write-Host "  $RuntimePath"
Write-Host 'Workflow name:         03 - WAF Triage - Review Queue'
Write-Host 'Review editing:        classification/comment/reusable values are updateable'
Write-Host 'Quick click-again:     detaches the active validation and keeps an audit marker'
Write-Host 'Save confirmation:     visible server-confirmed feedback; form values remain editable'
Write-Host 'Run identification:    run ID/name shown per row plus server-side run filter'
