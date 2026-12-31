#Requires -Version 7.0
<#
.SYNOPSIS
  Validate a simplified RQ2 recommendation-review CSV and optionally append
  its reviews to the existing WF-08 PostgreSQL review function.
.DESCRIPTION
  Default Action=Check is strictly read-only against PostgreSQL. Action=Import
  repeats all checks and, after interactive confirmation, commits the reviewed
  entries atomically. No Azure/n8n writes and no WAF policy changes.
  The script refuses any recommendation outside the exact completed WF-09 final
  batch, failed review mapping, or an already-reviewed recommendation for the
  same reviewer key. It DOES NOT establish independent human ground truth.
.EXAMPLE
  .\Import-RQ2ExpertReviews-Fixed.ps1 -CsvPath 'C:\Users\...\Downloads\RQ2_Recommendation_1-20_20_reviews.csv' -ExpectedSha256 'CEE06...' -Action Check
.EXAMPLE
  .\Import-RQ2ExpertReviews-Fixed.ps1 -CsvPath 'C:\Users\...\Downloads\RQ2_Recommendation_1-20_20_reviews.csv' -ExpectedSha256 'CEE06...' -Action Import
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param(
  [Parameter(Mandatory)]
  [ValidateNotNullOrEmpty()]
  [string]$CsvPath,
  [Parameter(Mandatory)]
  [ValidatePattern('^[0-9a-fA-F]{64}$')]
  [string]$ExpectedSha256,
  [ValidateSet('Check','Import')]
  [string]$Action = 'Check',
  [ValidateRange(1,486)]
  [int]$ExpectedCount = 20,
  [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9_.-]{0,199}$')]
  [string]$BatchName = 'RQ2-FINAL-JULY-AUGUST-2026',
  [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9.-]+$')]
  [string]$ServerFqdn = 'db.example.invalid',
  [ValidatePattern('^[A-Za-z0-9_]+$')]
  [string]$DatabaseName = 'waf_triage',
  [ValidatePattern('^[A-Za-z0-9_]+$')]
  [string]$DatabaseUser = 'waf_triage_agent',
  [ValidateRange(1,65535)]
  [int]$Port = 5432,
  [string]$PsqlPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

$source = (Resolve-Path -LiteralPath $CsvPath -ErrorAction Stop).Path
$actualSha = (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash.ToUpperInvariant()
if ($actualSha -cne $ExpectedSha256.ToUpperInvariant()) {
  throw "CSV hash mismatch. Actual SHA256: $actualSha. Refusing to process."
}
$rows = @(Import-Csv -LiteralPath $source -Encoding utf8)
if ($rows.Count -ne $ExpectedCount) {
  throw "ExpectedCount=$ExpectedCount but CSV has $($rows.Count) records."
}

$ratings = @('technical_correctness','resolves_false_positive','narrowness','security_preserving','evidence_support')
$required = @('exclusion_recommendation_id','reviewer_key','quick_decision','rejection_reason') +
  $ratings + @('overall_disposition','minor_modification_explanation','comment','reviewed_at_utc')
$headers = @($rows[0].PSObject.Properties.Name)
$missing = @($required | Where-Object { $_ -cnotin $headers })
if ($missing.Count -gt 0) {
  throw "CSV missing fields: $($missing -join ', '). This importer requires the Simplified RQ2 viewer export."
}

$failMap = @{
  TECHNICAL      = @{ field = 'technical_correctness';   disposition = 'REJECT_TECHNICAL' }
  NO_RESOLUTION  = @{ field = 'resolves_false_positive'; disposition = 'REJECT_TECHNICAL' }
  OVERBROAD      = @{ field = 'narrowness';             disposition = 'REJECT_OVERBROAD' }
  SECURITY       = @{ field = 'security_preserving';   disposition = 'REJECT_UNSUPPORTED' }
  UNSUPPORTED    = @{ field = 'evidence_support';       disposition = 'REJECT_UNSUPPORTED' }
}
$ids = [System.Collections.Generic.HashSet[long]]::new()
$importRecords = [System.Collections.Generic.List[object]]::new()
$reviewerKeys = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)

foreach ($r in $rows) {
  [long]$id = 0
  if (-not [long]::TryParse([string]$r.exclusion_recommendation_id,[ref]$id) -or $id -le 0) {
    throw 'CSV contains a missing or invalid exclusion_recommendation_id.'
  }
  if (-not $ids.Add($id)) { throw "Duplicate recommendation ID $id in the CSV." }
  $key = ([string]$r.reviewer_key).Trim()
  if ($key -cnotmatch '^[A-Za-z0-9][A-Za-z0-9_.-]{0,127}$') {
    throw "Recommendation $id has an invalid reviewer_key."
  }
  $null = $reviewerKeys.Add($key)
  [datetimeoffset]$timestamp = [datetimeoffset]::MinValue
  if (-not [datetimeoffset]::TryParse([string]$r.reviewed_at_utc,[ref]$timestamp)) {
    throw "Recommendation $id has an invalid reviewed_at_utc timestamp."
  }
  $decision = [string]$r.quick_decision
  $overall = [string]$r.overall_disposition
  $reason = [string]$r.rejection_reason
  $minor = [string]$r.minor_modification_explanation
  $expectedValues = @{}
  foreach ($f in $ratings) { $expectedValues[$f] = 'NOT_ASSESSABLE' }

  switch -CaseSensitive ($decision) {
    'CORRECT' {
      $expectedDisposition='ACCEPT_UNCHANGED'
      foreach ($f in $ratings) { $expectedValues[$f]='PASS' }
      if ($reason -or $minor) { throw "Recommendation $id has unexpected rejection/minor details for CORRECT." }
    }
    'MINOR_CHANGE' {
      $expectedDisposition='ACCEPT_MINOR_MODIFICATION'
      foreach ($f in $ratings) { $expectedValues[$f]='PASS' }
      if ($reason -or [string]::IsNullOrWhiteSpace($minor)) {
        throw "Recommendation $id needs a genuine editorial-only explanation and no rejection reason."
      }
    }
    'INCORRECT' {
      if (-not $failMap.ContainsKey($reason)) {
        throw "Recommendation $id has no valid rejection_reason."
      }
      $expectedValues[$failMap[$reason].field]='FAIL'
      $expectedDisposition=$failMap[$reason].disposition
      if ($minor) { throw "Recommendation $id has minor details despite a rejection." }
    }
    'NON_GEN_CORRECT' {
      $expectedDisposition='APPROPRIATE_NON_GENERATION'
      if ($reason -or $minor) { throw "Recommendation $id has unexpected details for NON_GEN_CORRECT." }
    }
    'NON_GEN_WRONG' {
      $expectedDisposition='INAPPROPRIATE_NON_GENERATION'
      if ($reason -or $minor) { throw "Recommendation $id has unexpected details for NON_GEN_WRONG." }
    }
    default { throw "Recommendation $id has an unknown quick_decision '$decision'." }
  }
  if ($overall -cne $expectedDisposition) {
    throw "Recommendation ${id}: disposition '$overall' does not match '$decision' ('$expectedDisposition')."
  }
  foreach ($f in $ratings) {
    if ([string]$r.$f -cne $expectedValues[$f]) {
      throw "Recommendation ${id}: field $f differs from the viewer's derived rating."
    }
  }

  # The DB has no separate minor-change / local-review-timestamp columns.
  # Retain this provenance in the append-only review comment as structured JSON.
  $provenance = [ordered]@{
    source = 'RQ2_ReviewWorkbench_Simplified_CSV'
    csvSha256 = $actualSha
    reviewTimestampUtc = $timestamp.ToUniversalTime().ToString('o')
    quickDecision = $decision
    rejectionReason = if ($reason) { $reason } else { $null }
    minorModificationExplanation = if ($minor) { $minor } else { $null }
    reviewerNote = if ([string]$r.comment) { [string]$r.comment } else { $null }
  }
  $comment = ConvertTo-Json -InputObject $provenance -Depth 4 -Compress
  $importRecords.Add([ordered]@{
    exclusion_recommendation_id = $id
    reviewer_key = $key
    quick_decision = $decision
    technical_correctness = [string]$r.technical_correctness
    resolves_false_positive = [string]$r.resolves_false_positive
    narrowness = [string]$r.narrowness
    security_preserving = [string]$r.security_preserving
    evidence_support = [string]$r.evidence_support
    overall_disposition = $overall
    comment_text = $comment
  })
}

if (-not $PsqlPath) {
  $cmd = Get-Command psql -CommandType Application -ErrorAction SilentlyContinue
  if ($null -eq $cmd) { throw 'psql executable not found. Open the same PowerShell session that ran the RQ2 PostgreSQL audit.' }
  $PsqlPath = $cmd.Source
}

$payloadJson = ConvertTo-Json -InputObject @($importRecords.ToArray()) -Depth 12 -Compress
$payload64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($payloadJson))
$batchSql = $BatchName.Replace("'", "''")
$recordsSql = @"
jsonb_to_recordset(convert_from(decode('$payload64','base64'),'UTF8')::jsonb)
AS x(exclusion_recommendation_id bigint, reviewer_key text,
     quick_decision text, technical_correctness text,
     resolves_false_positive text, narrowness text,
     security_preserving text, evidence_support text,
     overall_disposition text, comment_text text)
"@

function Invoke-SqlText {
  param([Parameter(Mandatory)][string]$Sql)
  $tempPath = Join-Path ([IO.Path]::GetTempPath()) ('rq2-review-import-' + [guid]::NewGuid().ToString('N') + '.sql')
  try {
    [IO.File]::WriteAllText($tempPath,$Sql,[Text.UTF8Encoding]::new($false))
    $args = @('-X','-q','-t','-A','-v','ON_ERROR_STOP=1',
      '--host',$ServerFqdn,'--port',[string]$Port,
      '--username',$DatabaseUser,'--dbname',$DatabaseName,
      '--file',$tempPath)
    $raw = & $PsqlPath @args 2>&1
    if ($LASTEXITCODE -ne 0) {
      $msg = ($raw | Out-String).Trim()
      if ($msg.Length -gt 1600) { $msg = $msg.Substring(0,1600) + '...' }
      throw "PostgreSQL validation/import failed; no partial import should remain (transactional). Details: $msg"
    }
    return @( $raw | ForEach-Object { [string]$_ } )
  }
  finally {
    Remove-Item -LiteralPath $tempPath -Force -ErrorAction SilentlyContinue
  }
}

$checkSql = @"
BEGIN READ ONLY;
WITH supplied AS (SELECT * FROM $recordsSql),
inspected AS (
  SELECT x.exclusion_recommendation_id AS review_id,
         x.quick_decision,
         er.recommendation_status,
         er.technical_validation_status,
         (m.exclusion_recommendation_id IS NOT NULL
           AND m.batch_status = 'COMPLETED'
           AND m.item_status = 'COMPLETED'
           AND er.source_revision = m.source_revision
           AND er.attempt_number = 1) AS member_ok,
         COALESCE((CASE
           WHEN x.quick_decision IN ('CORRECT','MINOR_CHANGE','INCORRECT')
             THEN er.recommendation_status='RECOMMEND_EXCLUSION'
           ELSE er.recommendation_status IN ('NO_EXCLUSION_RECOMMENDED','INSUFFICIENT_EVIDENCE')
         END),false) AS type_ok,
         COALESCE((x.quick_decision NOT IN ('CORRECT','MINOR_CHANGE')
                   OR er.technical_validation_status='PASS'),false) AS accepted_technical_ok,
         (SELECT count(*) FROM public.exclusion_recommendation_review rev
          WHERE rev.exclusion_recommendation_id=x.exclusion_recommendation_id
            AND rev.reviewer_key=x.reviewer_key) AS existing_count
  FROM supplied x
  LEFT JOIN public.exclusion_recommendation er
    ON er.exclusion_recommendation_id=x.exclusion_recommendation_id
  LEFT JOIN LATERAL (
    SELECT bi.exclusion_recommendation_id,bi.status AS item_status,
           b.status AS batch_status,b.source_revision
    FROM public.rq2_exclusion_batch_item bi
    JOIN public.rq2_exclusion_batch b
      ON b.rq2_exclusion_batch_id=bi.rq2_exclusion_batch_id
    WHERE b.batch_name='$batchSql'
      AND bi.exclusion_recommendation_id=x.exclusion_recommendation_id
    LIMIT 1
  ) m ON true
)
SELECT jsonb_build_object(
 'inputCount',count(*),
 'matchedFinalBatch',count(*) FILTER(WHERE member_ok),
 'statusMatches',count(*) FILTER(WHERE type_ok),
 'acceptedTechnicalPass',count(*) FILTER(WHERE accepted_technical_ok),
 'alreadyReviewed',coalesce(sum(existing_count),0),
 'issues',coalesce(jsonb_agg(jsonb_build_object(
     'recommendationId',review_id,
     'memberOk',member_ok,'typeOk',type_ok,
     'acceptedTechnicalOk',accepted_technical_ok,
     'existingReviews',existing_count)
   ORDER BY review_id) FILTER (WHERE NOT member_ok OR NOT type_ok
     OR NOT accepted_technical_ok OR existing_count > 0),'[]'::jsonb)
)::text
FROM inspected;
COMMIT;
"@

$checkRaw = @(Invoke-SqlText -Sql $checkSql)
$jsonLine = @($checkRaw | Where-Object { $_.TrimStart().StartsWith('{') } | Select-Object -Last 1)
if ($jsonLine.Count -ne 1) {
  throw 'Could not parse PostgreSQL audit JSON. Do not import; inspect psql output locally.'
}
$report = $jsonLine[0] | ConvertFrom-Json -Depth 20
$ready = ($report.inputCount -eq $ExpectedCount -and
          $report.matchedFinalBatch -eq $ExpectedCount -and
          $report.statusMatches -eq $ExpectedCount -and
          $report.acceptedTechnicalPass -eq $ExpectedCount -and
          $report.alreadyReviewed -eq 0)

Write-Host ''
Write-Host '=== RQ2 CSV and database preflight ==='
[pscustomobject]@{
  CsvSha256 = $actualSha
  CsvRows = $rows.Count
  UniqueRecommendationIds = $ids.Count
  ReviewerKeys = $reviewerKeys.Count
  FinalBatchMatches = $report.matchedFinalBatch
  StatusMatches = $report.statusMatches
  TechnicalAcceptancesValid = $report.acceptedTechnicalPass
  AlreadyReviewedBySameKey = $report.alreadyReviewed
  ReadyToImport = $ready
} | Format-List
$rows | Group-Object quick_decision | Select-Object Name,Count | Format-Table -AutoSize
if (-not $ready) {
  $report.issues | Format-Table -AutoSize
  throw 'Preflight failed. The database is unchanged; do not import.'
}
if ($Action -eq 'Check') {
  Write-Host 'CHECK PASSED. No reviews were written to PostgreSQL.'
  exit 0
}

# Repeat all guards under a single write transaction and the same advisory locks
# as wf08_persist_review(). A failure rolls back the entire set of 20 reviews.
if (-not $PSCmdlet.ShouldProcess("$DatabaseName/$BatchName", "Append $($rows.Count) verified WF-08 expert reviews")) {
  Write-Host 'Import not confirmed. No changes were made.'
  exit 0
}
$importSql = @"
BEGIN;
DO `$rq2import`$
DECLARE
  v_rows jsonb := convert_from(decode('$payload64','base64'),'UTF8')::jsonb;
  v_item record;
  v_rec record;
  v_saved jsonb;
  v_prior integer;
  v_count integer := 0;
BEGIN
  IF jsonb_typeof(v_rows) IS DISTINCT FROM 'array'
     OR jsonb_array_length(v_rows) <> $ExpectedCount THEN
    RAISE EXCEPTION 'RQ2 import input count mismatch';
  END IF;
  -- First pass: verify and lock every intended review before writing anything.
  FOR v_item IN SELECT * FROM $recordsSql ORDER BY exclusion_recommendation_id LOOP
    PERFORM pg_advisory_xact_lock(hashtextextended(
      'wf08-review:'||v_item.exclusion_recommendation_id||':'||v_item.reviewer_key,0));
    SELECT er.recommendation_status,er.technical_validation_status
      INTO v_rec
    FROM public.rq2_exclusion_batch b
    JOIN public.rq2_exclusion_batch_item bi
      ON bi.rq2_exclusion_batch_id=b.rq2_exclusion_batch_id
    JOIN public.exclusion_recommendation er
      ON er.exclusion_recommendation_id=bi.exclusion_recommendation_id
     AND er.source_triage_result_id=bi.source_triage_result_id
     AND er.source_revision=b.source_revision
     AND er.attempt_number=1
    WHERE b.batch_name='$batchSql' AND b.status='COMPLETED'
      AND bi.status='COMPLETED'
      AND er.exclusion_recommendation_id=v_item.exclusion_recommendation_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'RQ2 recommendation % not in completed final batch',v_item.exclusion_recommendation_id;
    END IF;
    IF (v_item.quick_decision IN ('CORRECT','MINOR_CHANGE','INCORRECT'))
       <> (v_rec.recommendation_status='RECOMMEND_EXCLUSION') THEN
      RAISE EXCEPTION 'RQ2 recommendation % has status/decision mismatch',v_item.exclusion_recommendation_id;
    END IF;
    IF v_item.quick_decision IN ('CORRECT','MINOR_CHANGE')
       AND v_rec.technical_validation_status IS DISTINCT FROM 'PASS' THEN
      RAISE EXCEPTION 'RQ2 accepted recommendation % not technical PASS',v_item.exclusion_recommendation_id;
    END IF;
    SELECT count(*) INTO v_prior
      FROM public.exclusion_recommendation_review rev
     WHERE rev.exclusion_recommendation_id=v_item.exclusion_recommendation_id
       AND rev.reviewer_key=v_item.reviewer_key;
    IF v_prior > 0 THEN
      RAISE EXCEPTION 'RQ2 recommendation % has existing review for this reviewer; refusing append duplicate',v_item.exclusion_recommendation_id;
    END IF;
    v_count := v_count + 1;
  END LOOP;
  IF v_count <> $ExpectedCount THEN RAISE EXCEPTION 'RQ2 import expected % but read %', $ExpectedCount, v_count; END IF;
  -- Second pass: use the existing audited append-only review procedure.
  FOR v_item IN SELECT * FROM $recordsSql ORDER BY exclusion_recommendation_id LOOP
    SELECT public.wf08_persist_review(
      v_item.exclusion_recommendation_id,v_item.reviewer_key,
      v_item.technical_correctness,v_item.resolves_false_positive,
      v_item.narrowness,v_item.security_preserving,
      v_item.evidence_support,v_item.overall_disposition,v_item.comment_text
    ) INTO v_saved;
    IF v_saved IS NULL THEN RAISE EXCEPTION 'WF-08 did not return persisted review'; END IF;
  END LOOP;
  RAISE NOTICE 'RQ2 imported % new review records',v_count;
END
`$rq2import`$;
COMMIT;
"@
# PowerShell interpolates `$`; the escape above retains PostgreSQL's DO dollar quoting.
$importRaw = @(Invoke-SqlText -Sql $importSql)
$importRaw | ForEach-Object { if ($_ -and $_.Trim()) { Write-Host $_ } }
$verifySql = @"
BEGIN READ ONLY;
WITH supplied AS (SELECT * FROM $recordsSql)
SELECT jsonb_build_object(
 'persistedCount',count(*),
 'withCsvHash',count(*) FILTER(WHERE position('$actualSha' IN rev.comment)>0),
 'versionOne',count(*) FILTER(WHERE rev.review_version=1)
)::text
FROM supplied x
JOIN public.exclusion_recommendation_review rev
  ON rev.exclusion_recommendation_id=x.exclusion_recommendation_id
 AND rev.reviewer_key=x.reviewer_key;
COMMIT;
"@
$verificationRaw = @(Invoke-SqlText -Sql $verifySql)
$verifyLine = @($verificationRaw | Where-Object { $_.TrimStart().StartsWith('{') } | Select-Object -Last 1)
if ($verifyLine.Count -ne 1) {
  throw 'Import submitted but the read-only verification output was unavailable. Check DB review counts before retrying; DO NOT rerun import blindly.'
}
$verified = $verifyLine[0] | ConvertFrom-Json -Depth 10
if ($verified.persistedCount -ne $ExpectedCount -or $verified.withCsvHash -ne $ExpectedCount -or $verified.versionOne -ne $ExpectedCount) {
  throw 'Import submitted but verification counts differ; inspect the database before any retry.'
}
Write-Host "IMPORT VERIFIED: $($rows.Count) append-only WF-08 review records with CSV hash provenance."
Write-Host "Provenance CSV SHA-256: $actualSha"
Write-Host 'Keep the original CSV and JSON backup. Do not repeat this import with the same reviewer and recommendation IDs.'
