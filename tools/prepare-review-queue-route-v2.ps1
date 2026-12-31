#Requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter()]
    [string]$SourcePath = $(Join-Path $PSScriptRoot '../n8n/workflows/03-review-queue.json'),

    [Parameter()]
    [string]$OutputPath = $(Join-Path $PSScriptRoot '../n8n/workflows/03-review-queue-v2.runtime.json')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$loadQueueSqlPath = Join-Path $PSScriptRoot '../infra/database/queries/wf03/load-review-queue-v2.sql'
$insertReviewSqlPath = Join-Path $PSScriptRoot '../infra/database/queries/wf03/insert-queue-review-v2.sql'
$migrationPath = Join-Path $PSScriptRoot '../infra/database/migrations/003_review_queue_session.sql'

foreach ($requiredPath in @($SourcePath, $loadQueueSqlPath, $insertReviewSqlPath, $migrationPath)) {
    if (-not (Test-Path -LiteralPath $requiredPath -PathType Leaf)) {
        throw "Required WF-03 file was not found at '$requiredPath'."
    }
}

function ConvertTo-Lf {
    param([Parameter(Mandatory)][string]$Text)
    return $Text.Replace("`r`n", "`n").Replace("`r", "`n")
}

function Get-ExactlyOneNode {
    param([Parameter(Mandatory)][string]$Name)
    $matches = @($workflow.nodes | Where-Object { $_.name -eq $Name })
    if ($matches.Count -ne 1) {
        throw "Expected exactly one node named '$Name', found $($matches.Count)."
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

function Remove-ObjectPropertyIfPresent {
    param(
        [Parameter(Mandatory)][object]$Object,
        [Parameter(Mandatory)][string]$PropertyName
    )
    if ($null -ne $Object.PSObject.Properties[$PropertyName]) {
        $Object.PSObject.Properties.Remove($PropertyName)
    }
}

function Assert-JavaScriptSyntax {
    param(
        [Parameter(Mandatory)][string]$Label,
        [Parameter(Mandatory)][string]$Code
    )

    $node = Get-Command node -ErrorAction SilentlyContinue
    if ($null -eq $node) {
        Write-Warning "Node.js is unavailable; skipped generated JavaScript syntax check for '$Label'."
        return
    }

    $tempPath = Join-Path ([System.IO.Path]::GetTempPath()) ("wf03-{0}.js" -f ([guid]::NewGuid().ToString('N')))
    try {
        Set-Content -LiteralPath $tempPath -Value $Code -Encoding utf8NoBOM
        $syntaxOutput = & $node.Source --check $tempPath 2>&1
        if ($LASTEXITCODE -ne 0) {
            $detail = (($syntaxOutput | Out-String).Trim())
            throw "Generated JavaScript syntax is invalid for '$Label'. $detail"
        }
    }
    finally {
        Remove-Item -LiteralPath $tempPath -Force -ErrorAction SilentlyContinue
    }
}

$workflow = Get-Content -LiteralPath $SourcePath -Raw | ConvertFrom-Json -Depth 100
if ($workflow.name -ne '03Q - WAF Triage - Review Queue') {
    throw "Unexpected workflow name '$($workflow.name)'."
}

$getWebhook = Get-ExactlyOneNode -Name 'Review Queue GET'
$validateQueue = Get-ExactlyOneNode -Name 'Validate Queue Request'
$loadQueue = Get-ExactlyOneNode -Name 'Load Review Queue'
$buildHtml = Get-ExactlyOneNode -Name 'Build Review Queue HTML'
$postWebhook = Get-ExactlyOneNode -Name 'Review Action POST'
$validateAction = Get-ExactlyOneNode -Name 'Validate Queue Review Action'
$insertReview = Get-ExactlyOneNode -Name 'Insert Queue Analyst Validation'
$buildActionResponse = Get-ExactlyOneNode -Name 'Build Queue Action Response'
$respondAction = Get-ExactlyOneNode -Name 'Respond Queue Action JSON'

$workflow.name = '03Q - WAF Triage - Review Queue Route v2'
$getWebhook.parameters.path = 'waf-triage-review-queue-v2'
$getWebhook.webhookId = '03q00000-0000-4000-8000-000000000201'
$postWebhook.parameters.path = 'waf-triage-review-action-v2'
$postWebhook.webhookId = '03q00000-0000-4000-8000-000000000202'

# GET stays protected by Basic Auth. POST is authenticated by the short-lived DB session.
if ($null -eq $getWebhook.parameters.options) {
    $getWebhook.parameters | Add-Member -NotePropertyName options -NotePropertyValue ([pscustomobject]@{})
}
Remove-ObjectPropertyIfPresent -Object $getWebhook.parameters.options -PropertyName 'ignoreBots'
if ($null -eq $postWebhook.parameters.options) {
    $postWebhook.parameters | Add-Member -NotePropertyName options -NotePropertyValue ([pscustomobject]@{})
}
Remove-ObjectPropertyIfPresent -Object $postWebhook.parameters.options -PropertyName 'ignoreBots'
$postWebhook.parameters.authentication = 'none'
Remove-ObjectPropertyIfPresent -Object $postWebhook -PropertyName 'credentials'

# Use source-controlled Route-v2 SQL. The write query is an UPSERT so the analyst can
# correct a previous decision instead of being locked by the unique validation key.
$loadQueue.parameters.query = (ConvertTo-Lf -Text (Get-Content -LiteralPath $loadQueueSqlPath -Raw)).TrimEnd("`n")
$insertReview.parameters.query = (ConvertTo-Lf -Text (Get-Content -LiteralPath $insertReviewSqlPath -Raw)).TrimEnd("`n")
$insertReview.parameters.options.queryReplacement = '={{ [ $json.triageResultId, $json.analystKey, $json.validationPurpose, $json.classification, $json.comment, $json.reusableKnowledge, $json.reviewSessionToken ] }}'

# Default to ALL so previously reviewed rows remain visible/editable after a reload.
$queueValidationCode = ConvertTo-Lf -Text $validateQueue.parameters.jsCode
$queueValidationCode = Replace-ExactlyOnce -Text $queueValidationCode -Label 'default review filter' `
    -OldValue "const reviewedFilter = cleanString(query.reviewed || 'PENDING', 16, 'reviewed').toUpperCase();" `
    -NewValue "const reviewedFilter = cleanString(query.reviewed || 'ALL', 16, 'reviewed').toUpperCase();"
$validateQueue.parameters.jsCode = $queueValidationCode

# Build the queue page from the canonical source but use sandbox-safe forms. Network
# submission is native HTML; JavaScript is used only for same-document visual feedback.
$code = ConvertTo-Lf -Text $buildHtml.parameters.jsCode
$code = $code.Replace('waf-triage-review-queue', 'waf-triage-review-queue-v2').Replace('waf-triage-review-action', 'waf-triage-review-action-v2')

$code = Replace-ExactlyOnce -Text $code -Label 'toolbar container' -OldValue '<div class="toolbar">' -NewValue '<form class="toolbar" method="get" target="_top">'
$code = Replace-ExactlyOnce -Text $code -Label 'analyst-key form field' -OldValue '<input id="analystKey" maxlength="128"' -NewValue '<input id="analystKey" name="analyst_key" maxlength="128"'
$code = Replace-ExactlyOnce -Text $code -Label 'purpose form field' -OldValue '<select id="purpose">' -NewValue '<select id="purpose" name="validation_purpose">'
$code = Replace-ExactlyOnce -Text $code -Label 'review-status form field' -OldValue '<select id="reviewed">' -NewValue '<select id="reviewed" name="reviewed">'
$code = Replace-ExactlyOnce -Text $code -Label 'rule-id form field' -OldValue '<input id="ruleId" inputmode="numeric"' -NewValue '<input id="ruleId" name="rule_id" inputmode="numeric"'
$code = Replace-ExactlyOnce -Text $code -Label 'application-key form field' -OldValue '<input id="applicationKey"' -NewValue '<input id="applicationKey" name="application_key"'
$code = Replace-ExactlyOnce -Text $code -Label 'AI-classification form field' -OldValue '<select id="aiClassification">' -NewValue '<select id="aiClassification" name="ai_classification">'
$code = Replace-ExactlyOnce -Text $code -Label 'sort form field' -OldValue '<select id="sort">' -NewValue '<select id="sort" name="sort">'
$code = Replace-ExactlyOnce -Text $code -Label 'page-size form field' -OldValue '<select id="pageSize">' -NewValue '<select id="pageSize" name="page_size">'

$oldApplyBlock = '    <button class="apply" onclick="applyFilters()">Apply</button>' + "`n" + '  </div>'
$newApplyBlock = '    <input type="hidden" name="page" value="1">' + "`n" + '    <button class="apply" type="submit">Apply</button>' + "`n" + '  </form>'
$code = Replace-ExactlyOnce -Text $code -Label 'Apply button/form close' -OldValue $oldApplyBlock -NewValue $newApplyBlock

$oldRenderHeader = 'const result = $input.first().json;' + "`n" + 'const state = $(''Validate Queue Request'').first().json;'
$newRenderHeaderRaw = @'
const result = $input.first().json;
const state = $('Validate Queue Request').first().json;
const reviewSessionToken = String(result.review_session_token ?? '').trim();
if (state.ready && !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(reviewSessionToken)) {
  throw new Error('WF-03 queue rendering failed: a valid review session token was not minted. Apply database migration 003 and retry.');
}
const queueWebhookUrl = String($('Review Queue GET').first().json.webhookUrl ?? '').trim();
if (!/^https?:\/\//i.test(queueWebhookUrl)) {
  throw new Error('WF-03 queue rendering failed: absolute webhook URL is unavailable.');
}
const actionWebhookUrl = queueWebhookUrl.replace(/waf-triage-review-queue-v2\/?$/, 'waf-triage-review-action-v2');
if (actionWebhookUrl === queueWebhookUrl) {
  throw new Error('WF-03 queue rendering failed: action webhook URL could not be derived.');
}
'@
$code = Replace-ExactlyOnce -Text $code -Label 'session/action bootstrap' -OldValue $oldRenderHeader -NewValue (ConvertTo-Lf -Text $newRenderHeaderRaw).TrimEnd("`n")

$oldStatusAndActionsRaw = @'
  const statusCell = reviewed
    ? `<span class="status reviewed">${escapeHtml(row.analyst_classification)}</span>${row.analyst_comment ? `<div class="muted comment">${escapeHtml(short(row.analyst_comment, 300))}</div>` : ''}`
    : '<span class="status pending">Pending</span>';

  const actions = reviewed
    ? '<span class="muted">Already reviewed</span>'
    : `<div class="actions">
        <button class="btn tp" onclick="submitQuick(${Number(row.triage_result_id)}, 'TRUE_POSITIVE', this)">TP</button>
        <button class="btn fp" onclick="submitQuick(${Number(row.triage_result_id)}, 'FALSE_POSITIVE', this)">FP</button>
        <button class="btn review" onclick="submitQuick(${Number(row.triage_result_id)}, 'NEEDS_MANUAL_REVIEW', this)">Review</button>
        <button class="btn details" onclick="openDetails(${Number(row.triage_result_id)})">Comment / memory</button>
      </div>`;
'@
$newStatusAndActionsRaw = @'
  const analystClass = String(row.analyst_classification ?? '');
  const analystStatusClass = analystClass === 'TRUE_POSITIVE'
    ? 'tp'
    : analystClass === 'FALSE_POSITIVE'
      ? 'fp'
      : analystClass === 'NEEDS_MANUAL_REVIEW'
        ? 'review'
        : 'pending';
  const statusCell = reviewed
    ? `<span class="status ${analystStatusClass}">${escapeHtml(analystClass)}</span>${row.analyst_comment ? `<div class="muted comment">${escapeHtml(short(row.analyst_comment, 300))}</div>` : ''}`
    : '<span class="status pending">Pending</span>';

  const selectedClass = (classification) => analystClass === classification ? ' selected' : '';
  const reviewHidden = [
    `<input type="hidden" name="triageResultId" value="${Number(row.triage_result_id)}">`,
    `<input type="hidden" name="analystKey" value="${escapeHtml(state.analystKeyInput)}">`,
    `<input type="hidden" name="validationPurpose" value="${escapeHtml(state.validationPurpose)}">`,
    `<input type="hidden" name="reviewSessionToken" value="${escapeHtml(reviewSessionToken)}">`,
    `<input type="hidden" name="returnReviewed" value="${escapeHtml(state.reviewedFilter)}">`,
    `<input type="hidden" name="returnRuleId" value="${escapeHtml(state.rulePrefix)}">`,
    `<input type="hidden" name="returnApplicationKey" value="${escapeHtml(state.applicationKey)}">`,
    `<input type="hidden" name="returnAiClassification" value="${escapeHtml(state.aiClassification)}">`,
    `<input type="hidden" name="returnSort" value="${escapeHtml(state.sortKey)}">`,
    `<input type="hidden" name="returnPageSize" value="${Number(state.pageSize)}">`,
    `<input type="hidden" name="returnPage" value="${Number(state.page)}">`,
  ].join('');

  const reusableControl = state.validationPurpose === 'FEEDBACK'
    ? `<label><input type="checkbox" name="reusableKnowledge" value="true"${row.reusable_knowledge ? ' checked' : ''}> Reusable knowledge</label>`
    : '<input type="hidden" name="reusableKnowledge" value="false"><span class="muted">Reusable memory is disabled for blinded review.</span>';

  const actions = `<div class="actions-wrap">
      <form class="actions" method="post" action="${escapeHtml(actionWebhookUrl)}" target="reviewActionSink">
        ${reviewHidden}
        <input type="hidden" name="comment" value="">
        <input type="hidden" name="reusableKnowledge" value="false">
        <button class="btn tp${selectedClass('TRUE_POSITIVE')}" type="submit" name="classification" value="TRUE_POSITIVE">TP</button>
        <button class="btn fp${selectedClass('FALSE_POSITIVE')}" type="submit" name="classification" value="FALSE_POSITIVE">FP</button>
        <button class="btn review${selectedClass('NEEDS_MANUAL_REVIEW')}" type="submit" name="classification" value="NEEDS_MANUAL_REVIEW">Review</button>
      </form>
      <details class="comment-details">
        <summary class="btn details">Comment / memory</summary>
        <form class="comment-form" method="post" action="${escapeHtml(actionWebhookUrl)}" target="reviewActionSink">
          ${reviewHidden}
          <label>Classification
            <select name="classification">
              <option value="TRUE_POSITIVE"${analystClass === 'TRUE_POSITIVE' ? ' selected' : ''}>True Positive</option>
              <option value="FALSE_POSITIVE"${analystClass === 'FALSE_POSITIVE' ? ' selected' : ''}>False Positive</option>
              <option value="NEEDS_MANUAL_REVIEW"${analystClass === 'NEEDS_MANUAL_REVIEW' ? ' selected' : ''}>Needs Manual Review</option>
            </select>
          </label>
          <label>Comment
            <textarea name="comment" maxlength="4000" required placeholder="Analyst comment">${escapeHtml(row.analyst_comment ?? '')}</textarea>
          </label>
          ${reusableControl}
          <div class="save-row"><button class="apply" type="submit">Save validation</button><span class="save-feedback" role="status" aria-live="polite"></span></div>
        </form>
      </details>
    </div>`;
'@
$code = Replace-ExactlyOnce -Text $code -Label 'editable review controls' `
    -OldValue (ConvertTo-Lf -Text $oldStatusAndActionsRaw).TrimEnd("`n") `
    -NewValue (ConvertTo-Lf -Text $newStatusAndActionsRaw).TrimEnd("`n")

$oldCss = '.btn.tp{border-color:#83d2a0;color:#087a36}.btn.fp{border-color:#efa3a3;color:#b42318}.btn.review{border-color:#f2c66d;color:#8a5a00}.btn.details{grid-column:1/-1;color:#344054}' + "`n" + '.status{display:inline-block;border-radius:999px;padding:4px 8px;font-size:11px;font-weight:800}.status.pending{background:#fff3d6;color:#8a5a00}.status.reviewed{background:#e8f7ee;color:#087a36}'
$newCss = '.btn.tp{border-color:#83d2a0;color:#087a36}.btn.fp{border-color:#efa3a3;color:#b42318}.btn.review{border-color:#f2c66d;color:#8a5a00}.btn.details{grid-column:1/-1;color:#344054}' + "`n" + '.btn.tp.selected{background:#e8f7ee;border-color:#4caf72}.btn.fp.selected{background:#fdecec;border-color:#e56b6b}.btn.review.selected{background:#fff3d6;border-color:#e6b44f}' + "`n" + '.status{display:inline-block;border-radius:999px;padding:4px 8px;font-size:11px;font-weight:800}.status.pending{background:#eef2f6;color:#556070}.status.tp{background:#e8f7ee;color:#087a36}.status.fp{background:#fdecec;color:#b42318}.status.review{background:#fff3d6;color:#8a5a00}' + "`n" + '.save-row{display:flex;align-items:center;gap:10px;flex-wrap:wrap}.save-feedback{color:#087a36;font-size:12px;font-weight:800;opacity:0;transition:opacity .15s ease}.save-feedback.visible{opacity:1}'
$code = Replace-ExactlyOnce -Text $code -Label 'decision/status colours' -OldValue $oldCss -NewValue $newCss

$code = Replace-ExactlyOnce -Text $code -Label 'hidden action response target' `
    -OldValue '<div class="table-wrap"><table>' `
    -NewValue '<iframe name="reviewActionSink" title="Review action response" style="display:none" aria-hidden="true"></iframe><div class="table-wrap"><table>'

# This browser-side interaction code is injected inside the page's outer HTML template
# literal. Do not use JavaScript backtick template literals here; an unescaped backtick
# would terminate the generated outer template and make the n8n Code node invalid.
$localDecisionFunctionRaw = @'
function markDecisionLocal(id, classification) {
  const row = document.getElementById('row-' + id);
  if (!row) return;

  const actionButtons = row.querySelectorAll('.actions .btn.tp, .actions .btn.fp, .actions .btn.review');
  actionButtons.forEach((button) => button.classList.remove('selected'));
  const selector = classification === 'TRUE_POSITIVE'
    ? '.actions .btn.tp'
    : classification === 'FALSE_POSITIVE'
      ? '.actions .btn.fp'
      : '.actions .btn.review';
  const selected = row.querySelector(selector);
  if (selected) selected.classList.add('selected');

  const statusCell = row.children[6];
  if (statusCell) {
    const statusClass = classification === 'TRUE_POSITIVE'
      ? 'tp'
      : classification === 'FALSE_POSITIVE'
        ? 'fp'
        : 'review';
    const existingComment = statusCell.querySelector('.comment');
    const commentHtml = existingComment ? existingComment.outerHTML : '';
    statusCell.innerHTML = '<span class="status ' + statusClass + '">' + escapeHtml(classification) + '</span>' + commentHtml;
  }
}

function showValidationSaved(form) {
  const feedback = form.querySelector('.save-feedback');
  if (!feedback) return;
  feedback.textContent = '✓ Validation saved!';
  feedback.classList.add('visible');
  if (feedback.hideTimer) clearTimeout(feedback.hideTimer);
  feedback.hideTimer = setTimeout(() => {
    feedback.classList.remove('visible');
    feedback.textContent = '';
  }, 2500);
}

document.addEventListener('click', (event) => {
  const button = event.target.closest('form.actions button[name="classification"]');
  if (!button || !button.form) return;
  const idField = button.form.elements.triageResultId;
  if (!idField) return;
  markDecisionLocal(Number(idField.value), String(button.value || ''));
});

document.addEventListener('submit', (event) => {
  const form = event.target;
  if (!form || !form.classList || !form.classList.contains('comment-form')) return;
  const idField = form.elements.triageResultId;
  const classificationField = form.elements.classification;
  if (idField && classificationField) {
    markDecisionLocal(Number(idField.value), String(classificationField.value || ''));
  }
  showValidationSaved(form);
});

'@
$code = Replace-ExactlyOnce -Text $code -Label 'local decision visual handler' `
    -OldValue 'async function submitQuick(id, classification, button) {' `
    -NewValue ((ConvertTo-Lf -Text $localDecisionFunctionRaw) + 'async function submitQuick(id, classification, button) {').TrimEnd("`n")

$buildHtml.parameters.jsCode = $code

# Validate POST data. Session scope/expiry remains authoritative in PostgreSQL.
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
function integerInRange(value, min, max, label) {
  const number = Number(value);
  if (!Number.isInteger(number) || number < min || number > max) {
    throw new Error(`WF-03 queue action validation failed: ${label} must be an integer between ${min} and ${max}.`);
  }
  return number;
}

const triageResultId = integerInRange(body.triageResultId, 1, Number.MAX_SAFE_INTEGER, 'triageResultId');
const analystKey = cleanString(body.analystKey, 128, 'analystKey');
if (!analystKey) throw new Error('WF-03 queue action validation failed: analystKey is required.');
const validationPurpose = cleanString(body.validationPurpose, 32, 'validationPurpose').toUpperCase();
const allowedPurposes = ['FEEDBACK', 'GROUND_TRUTH', 'ADJUDICATION'];
if (!allowedPurposes.includes(validationPurpose)) throw new Error('WF-03 queue action validation failed: validationPurpose is invalid.');
const classification = cleanString(body.classification, 32, 'classification').toUpperCase();
const allowedClassifications = ['TRUE_POSITIVE', 'FALSE_POSITIVE', 'NEEDS_MANUAL_REVIEW'];
if (!allowedClassifications.includes(classification)) throw new Error('WF-03 queue action validation failed: classification is invalid.');
const reviewSessionToken = cleanString(body.reviewSessionToken, 64, 'reviewSessionToken');
if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(reviewSessionToken)) {
  throw new Error('WF-03 queue action validation failed: reviewSessionToken is invalid.');
}
const comment = cleanString(body.comment, 4000, 'comment');
const reusableKnowledge = body.reusableKnowledge === true || String(body.reusableKnowledge ?? '').toLowerCase() === 'true';
if (reusableKnowledge && validationPurpose !== 'FEEDBACK') throw new Error('WF-03 queue action validation failed: reusable knowledge is FEEDBACK-only.');
if (reusableKnowledge && !comment) throw new Error('WF-03 queue action validation failed: reusable knowledge requires a comment.');

return [{ json: {
  triageResultId,
  analystKey,
  validationPurpose,
  classification,
  comment,
  reusableKnowledge,
  reviewSessionToken,
} }];
'@
$validateAction.parameters.jsCode = (ConvertTo-Lf -Text $validateAction.parameters.jsCode).TrimEnd("`n")

# The visible page never navigates on write. This response is delivered into the hidden iframe.
$buildActionResponse.parameters.jsCode = @'
const row = $input.first().json;
const sessionValid = row && (row.session_valid === true || String(row.session_valid ?? '').toLowerCase() === 'true');
if (!sessionValid) {
  throw new Error('WF-03 queue action rejected: the review session is invalid or expired. Reload the review queue and try again.');
}
if (row.analyst_validation_id === undefined || row.analyst_validation_id === null) {
  throw new Error('WF-03 queue action persistence failed: no analyst_validation row was resolved.');
}
return [{ json: {
  ok: true,
  analystValidationId: Number(row.analyst_validation_id),
  triageResultId: Number(row.triage_result_id),
  analystKey: row.analyst_key,
  validationPurpose: row.validation_purpose,
  classification: row.classification,
  reusableKnowledge: Boolean(row.reusable_knowledge),
  memoryCandidateRequested: Boolean(row.reusable_knowledge),
  insertedNow: Boolean(row.inserted_now),
  validatedAt: row.validated_at,
} }];
'@
$buildActionResponse.parameters.jsCode = (ConvertTo-Lf -Text $buildActionResponse.parameters.jsCode).TrimEnd("`n")

# Fail locally before sync if any generated Code-node JavaScript is syntactically invalid.
Assert-JavaScriptSyntax -Label 'Build Review Queue HTML' -Code $buildHtml.parameters.jsCode
Assert-JavaScriptSyntax -Label 'Validate Queue Review Action' -Code $validateAction.parameters.jsCode
Assert-JavaScriptSyntax -Label 'Build Queue Action Response' -Code $buildActionResponse.parameters.jsCode

$respondAction.parameters = [pscustomobject]@{
    respondWith = 'json'
    responseBody = '={{ JSON.stringify($json) }}'
    options = [pscustomobject]@{
        responseHeaders = [pscustomobject]@{
            entries = @(
                [pscustomobject]@{ name = 'Content-Type'; value = 'application/json; charset=utf-8' },
                [pscustomobject]@{ name = 'Cache-Control'; value = 'no-store' },
                [pscustomobject]@{ name = 'X-Content-Type-Options'; value = 'nosniff' }
            )
        }
    }
}

# Fail closed on the intended interactive contract. The canonical source still carries
# unused legacy helper text; validate the active rendered controls rather than matching
# those words globally across dead code.
if ($getWebhook.parameters.authentication -ne 'basicAuth') { throw 'GET review queue must remain protected by Basic Auth.' }
if ($postWebhook.parameters.authentication -ne 'none') { throw 'POST review action must use DB-session authentication.' }
if ($buildHtml.parameters.jsCode -notmatch 'const actions = `<div class="actions-wrap">') { throw 'Decision controls must remain editable after review.' }
if ($buildHtml.parameters.jsCode -notmatch 'target="reviewActionSink"') { throw 'Review writes must target the hidden response iframe.' }
if ($buildHtml.parameters.jsCode -notmatch 'markDecisionLocal') { throw 'Review buttons must update visible selection locally.' }
if ($buildHtml.parameters.jsCode -notmatch 'Validation saved!') { throw 'Save Validation feedback must be present in the review UI.' }
if ($buildHtml.parameters.jsCode -notmatch 'btn\.review\.selected') { throw 'Review selection must have an explicit yellow selected style.' }
if ($buildHtml.parameters.jsCode -notmatch 'status\.review') { throw 'NEEDS_MANUAL_REVIEW analyst status must have a yellow status style.' }
if ($insertReview.parameters.query -notmatch 'DO UPDATE SET') { throw 'Analyst validation SQL must support correcting an existing decision.' }
if ($respondAction.parameters.respondWith -ne 'json') { throw 'Review action response must return JSON to the hidden iframe.' }

$outputDirectory = Split-Path -Parent $OutputPath
if (-not (Test-Path -LiteralPath $outputDirectory -PathType Container)) {
    New-Item -ItemType Directory -Path $outputDirectory -Force | Out-Null
}
$workflow | ConvertTo-Json -Depth 100 -Compress | Set-Content -LiteralPath $OutputPath -Encoding utf8NoBOM

Write-Host 'WF-03 interactive runtime workflow generated:' -ForegroundColor Green
Write-Host "  $OutputPath"
Write-Host ''
Write-Host 'Prerequisite DB migration: infra/database/migrations/003_review_queue_session.sql'
Write-Host 'GET path:                 waf-triage-review-queue-v2 (Basic Auth)'
Write-Host 'POST path:                waf-triage-review-action-v2 (30-minute DB session token)'
Write-Host 'Decision write:           hidden iframe; visible queue stays open'
Write-Host 'TP / FP / Review:         editable; current decision fills immediately on click'
Write-Host 'Save Validation feedback: green check and short confirmation message'
Write-Host 'Needs Manual Review:      yellow analyst-status/decision state'
Write-Host 'Existing validation:      updated in place; comment preserved on quick decision changes'
Write-Host ''
Write-Host 'The generated *.runtime.json file is a local diagnostic artifact; do not commit it.'