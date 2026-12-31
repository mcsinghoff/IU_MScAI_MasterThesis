#Requires -Version 7.0
<#
.SYNOPSIS
  Open one local review table for all 486 frozen RQ2 cases.
.DESCRIPTION
  Reads the completed WF-09 batch, its original requests, persisted WF-08
  recommendations, and existing expert reviews in one PostgreSQL read-only
  transaction. Generates a self-contained HTML table and a JSON data snapshot.
  Existing database reviews are included as baselines and remain unchanged.
  The page saves drafts locally and exports new reviews for the existing
  reviewed-data import process. It does not write to PostgreSQL, Azure, or n8n.
.EXAMPLE
  .\Show-RQ2Review-Table.ps1
.EXAMPLE
  .\Show-RQ2Review-Table.ps1 -ReviewerKey 'expert-01'
.EXAMPLE
  .\Show-RQ2Review-Table.ps1 -InputJsonPath '.\RQ2-Review-Table.data.json' -NoOpen
#>
[CmdletBinding()]
param(
    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9_.-]{0,127}$')]
    [string]$ReviewerKey,

    [string]$InputJsonPath,
    [switch]$NoOpen,

    [string]$OutputDirectory = (Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'RQ2-Thesis-Review'),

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

$batchName = 'RQ2-FINAL-JULY-AUGUST-2026'
$expectedCount = 486
$expectedSourceRevision = 'sha256:99774c862dd3ee993a8689964f0068aed509bf1c64f51a6d849f463ea162b43e'
$utf8 = [Text.UTF8Encoding]::new($false, $true)

# This query is reproduced in export-rq2-review-table.sql for independent review.
$sql = @'
-- Standalone source of the read-only query embedded in Show-RQ2Review-Table.ps1.
-- The batch is selected with psql's quoted :batch variable. Never regenerate
-- recommendations, change reviews, or resolve human event labels here.
BEGIN TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY;
SET LOCAL statement_timeout = '90s';

WITH selected_batch AS (
    SELECT b.*
    FROM public.rq2_exclusion_batch b
    WHERE b.batch_name = :'batch'
), joined_cases AS (
    SELECT
        b.rq2_exclusion_batch_id AS batch_id,
        b.source_revision AS batch_source_revision,
        i.sequence_number,
        i.event_id AS item_event_id,
        i.source_triage_result_id AS item_source_result_id,
        i.status AS item_status,
        i.exclusion_recommendation_id AS item_recommendation_id,
        r.exclusion_recommendation_id AS recommendation_id,
        r.event_id AS recommendation_event_id,
        r.source_triage_result_id AS recommendation_source_result_id,
        r.source_revision AS recommendation_source_revision,
        r.attempt_number AS recommendation_attempt,
        e.event_id AS found_event_id,
        tr.triage_result_id AS found_source_result_id,
        tr.event_id AS source_result_event_id,
        tr.attempt_number AS source_result_attempt,
        jsonb_build_object(
            'sequence', i.sequence_number,
            'sourceResultId', i.source_triage_result_id,
            'itemStatus', i.status,
            'eventContentHash', e.content_hash,
            'event', jsonb_build_object(
                'id', e.event_id,
                'time', e.event_time,
                'application', e.application_key,
                'listener', e.listener_key,
                'hostname', e.hostname,
                'environment', e.environment,
                'wafMode', e.waf_mode,
                'loggedAction', e.action,
                'method', e.request_method,
                'uri', e.request_uri,
                'ruleId', e.rule_id,
                'ruleGroup', e.rule_group,
                'message', e.message,
                'matchVariable', e.match_variable,
                'matchValue', e.match_value
            ),
            'contexts', coalesce(contexts.context_rows, '[]'::jsonb),
            'recommendation', jsonb_build_object(
                'id', r.exclusion_recommendation_id,
                'status', r.recommendation_status,
                'technicalStatus', r.technical_validation_status,
                'narrownessRisk', r.narrowness_risk,
                'technicalErrors', r.technical_validation_errors,
                'technicalWarnings', r.technical_validation_warnings,
                'payload', r.recommendation_payload,
                'bicepSnippet', r.bicep_snippet,
                'sourceRevision', r.source_revision,
                'inputFingerprint', r.input_fingerprint
            ),
            'reviews', coalesce(reviews.review_rows, '[]'::jsonb)
        ) AS review_case
    FROM selected_batch b
    JOIN public.rq2_exclusion_batch_item i
      ON i.rq2_exclusion_batch_id = b.rq2_exclusion_batch_id
    LEFT JOIN public.exclusion_recommendation r
      ON r.exclusion_recommendation_id = i.exclusion_recommendation_id
    LEFT JOIN public.waf_event e
      ON e.event_id = i.event_id
    LEFT JOIN public.triage_result tr
      ON tr.triage_result_id = i.source_triage_result_id
    LEFT JOIN LATERAL (
        SELECT jsonb_agg(jsonb_build_object(
            'usageRole', c.usage_role,
            'scopeType', v.scope_type,
            'scopeKey', v.scope_key,
            'content', v.content_markdown
        ) ORDER BY c.usage_role, v.context_version_id) AS context_rows
        FROM public.triage_context_usage c
        JOIN public.context_version v
          ON v.context_version_id = c.context_version_id
        WHERE c.triage_result_id = i.source_triage_result_id
    ) contexts ON true
    LEFT JOIN LATERAL (
        SELECT jsonb_agg(jsonb_build_object(
            'reviewer_key', latest.reviewer_key,
            'review_version', latest.review_version,
            'exclusion_recommendation_review_id', latest.exclusion_recommendation_review_id,
            'overall_disposition', latest.overall_disposition,
            'technical_correctness', latest.technical_correctness,
            'resolves_false_positive', latest.resolves_false_positive,
            'narrowness', latest.narrowness,
            'security_preserving', latest.security_preserving,
            'evidence_support', latest.evidence_support,
            'comment', latest.comment,
            'created_at', latest.reviewed_at
        ) ORDER BY latest.reviewer_key) AS review_rows
        FROM (
            SELECT DISTINCT ON (rv.reviewer_key) rv.*
            FROM public.exclusion_recommendation_review rv
            WHERE rv.exclusion_recommendation_id = r.exclusion_recommendation_id
            ORDER BY rv.reviewer_key, rv.review_version DESC
        ) latest
    ) reviews ON true
), integrity AS (
    SELECT jsonb_build_object(
        'batchCount', (SELECT count(*) FROM selected_batch),
        'batchStatus', (SELECT status FROM selected_batch),
        'itemCount', count(*),
        'distinctSequenceCount', count(DISTINCT sequence_number),
        'distinctEventCount', count(DISTINCT item_event_id),
        'distinctSourceResultCount', count(DISTINCT item_source_result_id),
        'distinctRecommendationCount', count(DISTINCT recommendation_id),
        'firstSequence', min(sequence_number),
        'lastSequence', max(sequence_number),
        'incompleteItemCount', count(*) FILTER (WHERE item_status IS DISTINCT FROM 'COMPLETED'),
        'missingRecommendationCount', count(*) FILTER (WHERE recommendation_id IS NULL),
        'missingEventCount', count(*) FILTER (WHERE found_event_id IS NULL),
        'missingSourceResultCount', count(*) FILTER (WHERE found_source_result_id IS NULL),
        'recommendationSourceMismatchCount', count(*) FILTER (
            WHERE recommendation_source_result_id IS DISTINCT FROM item_source_result_id),
        'recommendationEventMismatchCount', count(*) FILTER (
            WHERE recommendation_event_id IS DISTINCT FROM item_event_id),
        'sourceResultEventMismatchCount', count(*) FILTER (
            WHERE source_result_event_id IS DISTINCT FROM item_event_id),
        'sourceRevisionMismatchCount', count(*) FILTER (
            WHERE recommendation_source_revision IS DISTINCT FROM batch_source_revision),
        'nonAttemptOneRecommendationCount', count(*) FILTER (
            WHERE recommendation_attempt IS DISTINCT FROM 1),
        'nonAttemptOneSourceResultCount', count(*) FILTER (
            WHERE source_result_attempt IS DISTINCT FROM 1)
    ) AS checks
    FROM joined_cases
), reviewer_keys AS (
    SELECT DISTINCT review->>'reviewer_key' AS reviewer_key
    FROM joined_cases j
    CROSS JOIN LATERAL jsonb_array_elements(j.review_case->'reviews') review
)
SELECT jsonb_build_object(
    'settings', jsonb_build_object(
        'batch', (SELECT batch_name FROM selected_batch),
        'batchId', (SELECT rq2_exclusion_batch_id FROM selected_batch),
        'sourceRevision', (SELECT source_revision FROM selected_batch),
        'cohortFingerprint', (SELECT cohort_fingerprint FROM selected_batch),
        'expectedCount', (SELECT expected_item_count FROM selected_batch),
        'generatedUtc', to_char(clock_timestamp() AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
        'reviewerKey', NULL,
        'reviewerKeys', coalesce((SELECT jsonb_agg(reviewer_key ORDER BY reviewer_key) FROM reviewer_keys), '[]'::jsonb)
    ),
    'integrity', (SELECT checks FROM integrity),
    'cases', coalesce((SELECT jsonb_agg(review_case ORDER BY sequence_number) FROM joined_cases), '[]'::jsonb)
)::text;

COMMIT;
'@

function Get-RequiredMember {
    param([AllowNull()][object]$Object, [Parameter(Mandatory)][string]$Name, [string]$Context = 'snapshot')
    if ($Object -isnot [System.Collections.IDictionary] -or -not $Object.Contains($Name)) {
        throw "Invalid RQ2 data: $Context is missing '$Name'."
    }
    # The unary comma keeps empty/singleton arrays intact for the caller.
    return ,$Object[$Name]
}

function Assert-SafePositiveId {
    param([AllowNull()][object]$Value, [Parameter(Mandatory)][string]$Name)
    [long]$parsed = 0
    if (-not [long]::TryParse([string]$Value, [ref]$parsed) -or $parsed -le 0 -or $parsed -gt 9007199254740991L) {
        throw "Invalid RQ2 data: $Name must be a positive, browser-safe integer."
    }
    return $parsed
}

function Assert-TextValue {
    param([AllowNull()][object]$Value, [Parameter(Mandatory)][string]$Name)
    if ($Value -isnot [string] -or [string]::IsNullOrWhiteSpace($Value)) {
        throw "Invalid RQ2 data: $Name must be nonempty text."
    }
}

# PowerShell 7.0-7.4 may parse ISO 8601 JSON values into [datetime] objects.
# Converting such values back to [string] is culture dependent and can fail
# for German-style dd.MM.yyyy dates. Validate native date values directly.
function Test-Rq2Timestamp {
    param([AllowNull()][object]$Value)
    if ($Value -is [datetimeoffset] -or $Value -is [datetime]) { return $true }
    if ($Value -isnot [string] -or [string]::IsNullOrWhiteSpace($Value)) { return $false }
    [datetimeoffset]$parsedTimestamp = [datetimeoffset]::MinValue
    return [datetimeoffset]::TryParse(
        $Value,
        [Globalization.CultureInfo]::InvariantCulture,
        [Globalization.DateTimeStyles]::AllowWhiteSpaces,
        [ref]$parsedTimestamp
    )
}

function Assert-Rq2Snapshot {
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Snapshot)

    $dataSettings = Get-RequiredMember $Snapshot 'settings'
    $dataCases = Get-RequiredMember $Snapshot 'cases'
    $checks = Get-RequiredMember $Snapshot 'integrity'
    if ($dataCases -isnot [System.Array]) { throw 'Invalid RQ2 data: cases must be a JSON array.' }
    if ($dataCases.Count -ne $expectedCount) {
        throw "The frozen cohort requires $expectedCount cases; the snapshot contains $($dataCases.Count). No table was replaced."
    }
    if ((Get-RequiredMember $dataSettings 'batch' 'settings') -cne $batchName) {
        throw 'The snapshot does not belong to the final RQ2 batch.'
    }
    $null = Assert-SafePositiveId (Get-RequiredMember $dataSettings 'batchId' 'settings') 'batchId'
    if ((Get-RequiredMember $dataSettings 'sourceRevision' 'settings') -cne $expectedSourceRevision) {
        throw 'The snapshot does not match the frozen WF-08 source revision. Recommendations were not regenerated.'
    }
    Assert-TextValue (Get-RequiredMember $dataSettings 'cohortFingerprint' 'settings') 'cohortFingerprint'
    if ((Get-RequiredMember $dataSettings 'expectedCount' 'settings') -ne $expectedCount) {
        throw 'The batch definition does not declare the expected 486 frozen cases.'
    }
    if (-not (Test-Rq2Timestamp (Get-RequiredMember $dataSettings 'generatedUtc' 'settings'))) {
        throw 'Invalid RQ2 data: generatedUtc is not a timestamp.'
    }

    $expectedChecks = [ordered]@{
        batchCount = 1
        batchStatus = 'COMPLETED'
        itemCount = $expectedCount
        distinctSequenceCount = $expectedCount
        distinctEventCount = $expectedCount
        distinctSourceResultCount = $expectedCount
        distinctRecommendationCount = $expectedCount
        firstSequence = 1
        lastSequence = $expectedCount
        incompleteItemCount = 0
        missingRecommendationCount = 0
        missingEventCount = 0
        missingSourceResultCount = 0
        recommendationSourceMismatchCount = 0
        recommendationEventMismatchCount = 0
        sourceResultEventMismatchCount = 0
        sourceRevisionMismatchCount = 0
        nonAttemptOneRecommendationCount = 0
        nonAttemptOneSourceResultCount = 0
    }
    foreach ($checkName in $expectedChecks.Keys) {
        $actual = Get-RequiredMember $checks $checkName 'integrity'
        if ($actual -cne $expectedChecks[$checkName]) {
            throw "Frozen-cohort integrity check '$checkName' failed. Expected '$($expectedChecks[$checkName])', received '$actual'. No table was replaced."
        }
    }

    $sequenceIds = [System.Collections.Generic.HashSet[long]]::new()
    $eventIds = [System.Collections.Generic.HashSet[long]]::new()
    $sourceIds = [System.Collections.Generic.HashSet[long]]::new()
    $recommendationIds = [System.Collections.Generic.HashSet[long]]::new()
    $allReviewerKeys = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $ratings = @('PASS','PARTIAL','FAIL','NOT_ASSESSABLE')
    $ratingFields = @('technical_correctness','resolves_false_positive','narrowness','security_preserving','evidence_support')
    $generatedDispositions = @('ACCEPT_UNCHANGED','ACCEPT_MINOR_MODIFICATION','ACCEPT_SUBSTANTIAL_MODIFICATION','REJECT_TECHNICAL','REJECT_OVERBROAD','REJECT_UNSUPPORTED')
    $nonGeneratedDispositions = @('APPROPRIATE_NON_GENERATION','INAPPROPRIATE_NON_GENERATION')

    foreach ($case in $dataCases) {
        $sequence = Assert-SafePositiveId (Get-RequiredMember $case 'sequence' 'case') 'sequence'
        if ($sequence -gt $expectedCount -or -not $sequenceIds.Add($sequence)) {
            throw 'Invalid RQ2 data: duplicate or out-of-range sequence number.'
        }
        $contextName = "case $sequence"
        if ((Get-RequiredMember $case 'itemStatus' $contextName) -cne 'COMPLETED') {
            throw "Invalid RQ2 data: $contextName is not complete."
        }
        $event = Get-RequiredMember $case 'event' $contextName
        foreach ($field in @('time','application','listener','hostname','environment','wafMode','loggedAction','method','uri','ruleId','ruleGroup','message','matchVariable','matchValue')) {
            $null = Get-RequiredMember $event $field "$contextName event"
        }
        $eventId = Assert-SafePositiveId (Get-RequiredMember $event 'id' "$contextName event") 'event ID'
        $sourceId = Assert-SafePositiveId (Get-RequiredMember $case 'sourceResultId' $contextName) 'source result ID'
        if (-not $eventIds.Add($eventId) -or -not $sourceIds.Add($sourceId)) {
            throw 'Invalid RQ2 data: duplicated event or source-result identity.'
        }
        Assert-TextValue (Get-RequiredMember $case 'eventContentHash' $contextName) "$contextName event content hash"
        $contexts = Get-RequiredMember $case 'contexts' $contextName
        if ($contexts -isnot [System.Array]) { throw "Invalid RQ2 data: $contextName contexts must be an array." }

        $recommendation = Get-RequiredMember $case 'recommendation' $contextName
        $recommendationId = Assert-SafePositiveId (Get-RequiredMember $recommendation 'id' "$contextName recommendation") 'recommendation ID'
        if (-not $recommendationIds.Add($recommendationId)) { throw 'Invalid RQ2 data: duplicated recommendation ID.' }
        $status = Get-RequiredMember $recommendation 'status' "$contextName recommendation"
        if ($status -cnotin @('RECOMMEND_EXCLUSION','NO_EXCLUSION_RECOMMENDED','INSUFFICIENT_EVIDENCE')) {
            throw "Invalid RQ2 data: $contextName has an unknown recommendation status."
        }
        if ((Get-RequiredMember $recommendation 'sourceRevision' "$contextName recommendation") -cne $expectedSourceRevision) {
            throw "Invalid RQ2 data: $contextName recommendation revision differs from the frozen cohort."
        }
        Assert-TextValue (Get-RequiredMember $recommendation 'inputFingerprint' "$contextName recommendation") "$contextName recommendation fingerprint"
        if ((Get-RequiredMember $recommendation 'technicalStatus' "$contextName recommendation") -cnotin @('PASS','FAIL','NOT_APPLICABLE')) {
            throw "Invalid RQ2 data: $contextName technical validation status is unknown."
        }
        if ((Get-RequiredMember $recommendation 'narrownessRisk' "$contextName recommendation") -cnotin @('LOW','MEDIUM','HIGH','NOT_APPLICABLE')) {
            throw "Invalid RQ2 data: $contextName narrowness risk is unknown."
        }
        foreach ($field in @('technicalErrors','technicalWarnings')) {
            if ((Get-RequiredMember $recommendation $field "$contextName recommendation") -isnot [System.Array]) {
                throw "Invalid RQ2 data: $contextName $field must be an array."
            }
        }
        if ((Get-RequiredMember $recommendation 'payload' "$contextName recommendation") -isnot [System.Collections.IDictionary]) {
            throw "Invalid RQ2 data: $contextName recommendation payload must be an object."
        }
        $null = Get-RequiredMember $recommendation 'bicepSnippet' "$contextName recommendation"
        $caseReviews = Get-RequiredMember $case 'reviews' $contextName
        if ($caseReviews -isnot [System.Array]) { throw "Invalid RQ2 data: $contextName reviews must be an array." }
        $caseReviewers = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($review in $caseReviews) {
            $reviewer = Get-RequiredMember $review 'reviewer_key' "$contextName review"
            Assert-TextValue $reviewer "$contextName reviewer key"
            if ($reviewer.Length -gt 128 -or $reviewer -match '[\u0000-\u001F\u007F]' -or -not $caseReviewers.Add($reviewer)) {
                throw "Invalid RQ2 data: $contextName contains an invalid or repeated reviewer key."
            }
            $null = $allReviewerKeys.Add($reviewer)
            $null = Assert-SafePositiveId (Get-RequiredMember $review 'review_version' "$contextName review") 'review version'
            $null = Assert-SafePositiveId (Get-RequiredMember $review 'exclusion_recommendation_review_id' "$contextName review") 'review ID'
            foreach ($field in $ratingFields) {
                if ((Get-RequiredMember $review $field "$contextName review") -cnotin $ratings) {
                    throw "Invalid RQ2 data: $contextName review has an unknown $field rating."
                }
            }
            $disposition = Get-RequiredMember $review 'overall_disposition' "$contextName review"
            $allowedDispositions = if ($status -ceq 'RECOMMEND_EXCLUSION') { $generatedDispositions } else { $nonGeneratedDispositions }
            if ($disposition -cnotin $allowedDispositions) {
                throw "Invalid RQ2 data: $contextName review disposition does not fit its generated decision."
            }
            $null = Get-RequiredMember $review 'comment' "$contextName review"
            if (-not (Test-Rq2Timestamp (Get-RequiredMember $review 'created_at' "$contextName review"))) {
                throw "Invalid RQ2 data: $contextName review timestamp is invalid."
            }
        }
    }
    $declaredReviewers = Get-RequiredMember $dataSettings 'reviewerKeys' 'settings'
    if ($declaredReviewers -isnot [System.Array] -or $declaredReviewers.Count -ne $allReviewerKeys.Count) {
        throw 'Invalid RQ2 data: reviewer-key inventory does not match the persisted reviews.'
    }
    $declaredSet = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($key in $declaredReviewers) {
        if (-not $allReviewerKeys.Contains([string]$key) -or -not $declaredSet.Add([string]$key)) {
            throw 'Invalid RQ2 data: reviewer-key inventory has an unexpected or duplicate entry.'
        }
    }
}

function Invoke-ReadOnlySnapshot {
    if (-not $PsqlPath) {
        $psqlCommand = Get-Command psql -CommandType Application -ErrorAction SilentlyContinue
        if ($null -eq $psqlCommand) {
            throw 'psql is not available. Open the same PowerShell 7 session that ran the RQ2 database audit, or use -InputJsonPath with an existing full table data snapshot.'
        }
        $resolvedPsql = $psqlCommand.Source
    } else {
        $resolvedCommand = Get-Command $PsqlPath -CommandType Application -ErrorAction SilentlyContinue
        if ($null -eq $resolvedCommand) { throw 'The supplied PsqlPath does not identify an executable.' }
        $resolvedPsql = $resolvedCommand.Source
    }

    $queryPath = Join-Path ([IO.Path]::GetTempPath()) ('rq2-table-read-' + [guid]::NewGuid().ToString('N') + '.sql')
    $process = $null
    try {
        [IO.File]::WriteAllText($queryPath, $sql, $utf8)
        $startInfo = [Diagnostics.ProcessStartInfo]::new()
        $startInfo.FileName = $resolvedPsql
        $startInfo.UseShellExecute = $false
        $startInfo.CreateNoWindow = $true
        $startInfo.RedirectStandardOutput = $true
        $startInfo.RedirectStandardError = $true
        $startInfo.StandardOutputEncoding = $utf8
        $startInfo.StandardErrorEncoding = $utf8
        foreach ($argument in @('-X','-w','-q','-t','-A','-v','ON_ERROR_STOP=1','-v',"batch=$batchName",'-P','pager=off','--host',$ServerFqdn,'--port',[string]$Port,'--username',$DatabaseUser,'--dbname',$DatabaseName,'--file',$queryPath)) {
            $startInfo.ArgumentList.Add($argument)
        }
        # Only the child process receives these settings. The PowerShell session
        # and its existing password/pgpass configuration are never modified.
        $sslMode = $startInfo.Environment['PGSSLMODE']
        if ($sslMode -cnotin @('verify-ca','verify-full')) { $startInfo.Environment['PGSSLMODE'] = 'require' }
        $startInfo.Environment['PGCLIENTENCODING'] = 'UTF8'
        $startInfo.Environment['PGCONNECT_TIMEOUT'] = '20'
        $process = [Diagnostics.Process]::new()
        $process.StartInfo = $startInfo
        if (-not $process.Start()) { throw 'The PostgreSQL client could not be started.' }
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(120000)) {
            $process.Kill($true)
            $process.WaitForExit()
            throw 'The read-only PostgreSQL export timed out. Check connectivity and try again; no database writes were made.'
        }
        $stdout = $stdoutTask.GetAwaiter().GetResult()
        $stderr = $stderrTask.GetAwaiter().GetResult()
        if ($process.ExitCode -ne 0) {
            $diagnostic = $stderr.Trim()
            if ($diagnostic.Length -gt 1200) { $diagnostic = $diagnostic.Substring(0,1200) + '...' }
            throw "Read-only PostgreSQL export failed. Use the existing authenticated session, password environment, or pgpass configuration. $diagnostic"
        }
        return $stdout.Trim()
    } finally {
        if ($null -ne $process) { $process.Dispose() }
        Remove-Item -LiteralPath $queryPath -Force -ErrorAction SilentlyContinue
    }
}

if ($InputJsonPath) {
    $snapshotPath = (Resolve-Path -LiteralPath $InputJsonPath -ErrorAction Stop).Path
    Write-Host 'Loading the existing full RQ2 table data snapshot...'
    $json = [IO.File]::ReadAllText($snapshotPath, $utf8)
} else {
    Write-Host 'Loading all 486 frozen RQ2 cases and saved reviews (READ ONLY)...'
    $json = Invoke-ReadOnlySnapshot
}
try {
    # PowerShell 7.5+ supports -DateKind String. Keep evidence and ISO timestamps
    # exactly as they occur in the PostgreSQL JSON response when available.
    $jsonParameters = @{ InputObject = $json; AsHashtable = $true; Depth = 100 }
    if ((Get-Command ConvertFrom-Json).Parameters.ContainsKey('DateKind')) {
        $jsonParameters['DateKind'] = 'String'
    }
    $snapshot = ConvertFrom-Json @jsonParameters
} catch {
    throw 'The export is not valid UTF-8 JSON. The table requires a full data snapshot created by this script.'
}
if ($snapshot -isnot [System.Collections.IDictionary]) { throw 'The RQ2 table snapshot must be a JSON object.' }
Assert-Rq2Snapshot -Snapshot $snapshot

$cases = @($snapshot['cases'] | Sort-Object { [long]$_['sequence'] })
$settings = $snapshot['settings']
if ($ReviewerKey) {
    $settings['reviewerKey'] = $ReviewerKey
} elseif ($settings['reviewerKeys'].Count -eq 1) {
    $settings['reviewerKey'] = $settings['reviewerKeys'][0]
} else {
    $settings['reviewerKey'] = $null
}
$settings['count'] = $cases.Count
$snapshot['cases'] = $cases

function Protect-EmbeddedJson {
    param([Parameter(Mandatory)][string]$Value)
    return $Value.Replace('&','\u0026').Replace('<','\u003c').Replace('>','\u003e').Replace([string][char]0x2028,'\u2028').Replace([string][char]0x2029,'\u2029')
}
$caseJson = Protect-EmbeddedJson (ConvertTo-Json -InputObject $cases -Depth 100 -Compress)
$settingsJson = Protect-EmbeddedJson (ConvertTo-Json -InputObject $settings -Depth 30 -Compress)

$htmlTemplate = @'
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="referrer" content="no-referrer">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'none'; img-src data:; object-src 'none'; base-uri 'none'; form-action 'none'">
<title>RQ2 · Exclusion review table</title>
<style>
:root{color-scheme:light;font-family:Segoe UI,system-ui,-apple-system,Arial,sans-serif;color:#183044;background:#f4f7f9;font-size:14px;line-height:1.5;--navy:#102e40;--teal:#087d72;--border:#dce5eb;--muted:#637888}
*{box-sizing:border-box}body{margin:0}button,input,select,textarea{font:inherit}button{cursor:pointer}button:disabled,select:disabled{cursor:default}button:focus-visible,input:focus-visible,select:focus-visible,textarea:focus-visible,summary:focus-visible{outline:3px solid #68bdb4;outline-offset:2px}button:disabled{opacity:.45}input,select,textarea{color:inherit}a{color:var(--teal)}
.masthead{background:var(--navy);color:#fff;padding:15px 28px;display:flex;align-items:center;justify-content:space-between;gap:16px}.brand{display:flex;align-items:center;gap:11px;font-size:12px;letter-spacing:.11em;text-transform:uppercase;font-weight:700}.brand-mark{border:1px solid #698b9c;border-radius:6px;padding:5px 7px;font-size:12px;letter-spacing:0}.mast-note{font-size:12px;color:#c3d4de}.mast-note:before{content:'';width:6px;height:6px;border-radius:50%;display:inline-block;background:#61cfb6;margin-right:8px}
.top{padding:25px 28px 20px;border-bottom:1px solid var(--border);background:#fff}.title-row{display:flex;align-items:flex-start;justify-content:space-between;gap:25px;flex-wrap:wrap}.eyebrow{font-size:11px;font-weight:700;letter-spacing:.13em;text-transform:uppercase;color:var(--teal)}h1{font-size:30px;line-height:1.2;letter-spacing:-.7px;margin:5px 0 9px}h2{font-size:17px;margin:0 0 10px}h3{font-size:12px;margin:14px 0 5px}.subtitle{color:var(--muted);margin:0;font-size:13px;max-width:780px}.actions{display:flex;gap:8px;flex-wrap:wrap;align-items:center;padding-top:5px}.btn{border:1px solid #bdcdd8;background:#fff;border-radius:7px;padding:9px 13px;font-size:12px;font-weight:650;white-space:nowrap}.btn:hover{background:#f0f6f7}.btn.primary{background:var(--teal);color:#fff;border-color:var(--teal)}.btn.primary:hover{background:#06665d}.btn.ghost{border-color:transparent;color:#4d687a;padding-left:6px;padding-right:6px}.stats{display:grid;grid-template-columns:repeat(4,minmax(90px,1fr));gap:20px;margin-top:22px;max-width:720px}.stat{border-left:2px solid #dbe6e9;padding-left:12px}.stat:first-child{border-color:var(--teal)}.stat strong{display:block;font-size:25px;line-height:1.2;font-weight:650;letter-spacing:-.5px}.stat span{display:block;font-size:11px;color:var(--muted);margin-top:3px}.progress-track{height:3px;background:#e9eff2;margin-top:20px;overflow:hidden}.progress-fill{height:100%;background:var(--teal);transition:width .2s}
.workbar{padding:13px 28px;background:#f8fafb;border-bottom:1px solid var(--border);display:flex;align-items:center;gap:13px;justify-content:space-between;flex-wrap:wrap}.reviewer{display:flex;align-items:center;gap:8px;flex-wrap:wrap}.reviewer label{font-size:12px;font-weight:650}.reviewer input{padding:7px 9px;border:1px solid #bfced9;border-radius:6px;width:205px;background:#fff}.reviewer-hint{font-size:11px;color:var(--muted)}.save-state{font-size:11px;color:#426f66}.notice{padding:11px 28px;font-size:12px;background:#fff4dc;color:#73521a;border-bottom:1px solid #ead4a6}.notice.error{background:#fff0ef;color:#992e2e;border-color:#edc5c1}.notice[hidden]{display:none}
.criteria{padding:10px 28px;border-bottom:1px solid var(--border);background:#fff;font-size:12px}.criteria summary{font-weight:600;color:#3d5768;cursor:pointer}.criteria p{margin:8px 0 3px;max-width:1150px;color:#526c7c}.filters{padding:16px 28px 13px;display:flex;gap:10px;align-items:end;flex-wrap:wrap}.filter{display:flex;flex-direction:column;gap:4px}.filter label{font-size:10px;text-transform:uppercase;letter-spacing:.06em;font-weight:700;color:var(--muted)}.filter input,.filter select{height:36px;padding:7px 10px;background:white;border:1px solid #c8d5de;border-radius:6px;font-size:12px}.filter.search{flex:1;min-width:220px}.filter select{min-width:155px}.filter input[type=search]{width:100%}.table-meta{display:flex;justify-content:space-between;gap:10px;padding:0 28px 10px;font-size:11px;color:var(--muted)}.table-meta strong{color:#314b5b}
.table-wrap{margin:0 20px 22px;border:1px solid var(--border);border-radius:9px;background:#fff;overflow:auto;max-height:calc(100vh - 380px);min-height:320px;box-shadow:0 3px 12px rgba(17,47,68,.035)}table{border-collapse:separate;border-spacing:0;table-layout:fixed;width:100%;min-width:1380px}col.case{width:64px}col.request{width:28%}col.match{width:15%}col.proposal{width:25%}col.review{width:278px}thead th{position:sticky;top:0;z-index:4;background:#edf3f6;border-bottom:1px solid #cbd9e2;color:#4b6576;font-size:10px;text-transform:uppercase;letter-spacing:.08em;text-align:left;padding:12px 13px;font-weight:750}thead th:last-child{right:0;z-index:6;border-left:1px solid var(--border)}tbody td{vertical-align:top;padding:16px 13px;border-bottom:1px solid #e4ebf0;font-size:12px;overflow-wrap:anywhere}tbody tr:last-child td{border-bottom:0}tbody tr:hover td{background:#fafcfd}tbody tr.row-selected td{background:#f2faf8}tbody tr.row-stored td{background:#f9fbfc}tbody td.review-cell{position:sticky;right:0;z-index:2;background:#fff;border-left:1px solid #e2e9ee;box-shadow:-5px 0 7px -6px rgba(25,45,60,.2)}tbody tr:hover td.review-cell{background:#fafcfd}tbody tr.row-selected td.review-cell{background:#f2faf8}tbody tr.row-stored td.review-cell{background:#f9fbfc}.case-number{font-size:17px;line-height:1.2;font-weight:700;color:#405e71}.case-sub{font-size:9px;color:#8396a2;margin-top:5px}.request-head{display:flex;gap:7px;align-items:center;flex-wrap:wrap;margin-bottom:9px}.app{font-weight:700;font-size:11px}.pill{display:inline-block;border:1px solid #d0dde5;border-radius:5px;background:#f0f5f7;padding:2px 6px;font-size:9px;letter-spacing:.02em;font-weight:650;color:#516d7e}.pill.teal{background:#e7f6f1;border-color:#b9ded0;color:#166c59}.pill.amber{background:#fff4df;border-color:#ecd4a2;color:#8c651b}.pill.gray{background:#f0f2f5;border-color:#d9e0e5;color:#687a87}.code{font:11.5px/1.6 Consolas,'Cascadia Code',monospace;white-space:pre-wrap;word-break:break-word;margin:0}.uri{color:#204f6b}.match-value{padding:8px 9px;background:#f5f7f9;border:1px solid #e2e8ed;border-radius:5px;color:#405363;max-height:150px;overflow:auto}.label{display:block;font-size:9px;font-weight:700;color:#7b8f9d;letter-spacing:.04em;text-transform:uppercase;margin:12px 0 4px}.rule-id{font-weight:750;font-size:16px;letter-spacing:.02em;color:#2c526b}.rule-message{font-size:11px;color:#607989;margin-top:5px;line-height:1.6}.rule-group{font-size:9px;color:#8495a1;margin-top:7px;overflow-wrap:anywhere}.proposal-title{display:flex;gap:6px;flex-wrap:wrap;align-items:center;margin-bottom:10px}.proposal-title .pill{font-size:10px}.mapping{display:grid;grid-template-columns:71px 1fr;column-gap:7px;row-gap:4px;font-size:11px;margin:0}.mapping dt{color:#6a8190}.mapping dd{margin:0;font-weight:600;overflow-wrap:anywhere}.mapping dd.mono{font-family:Consolas,'Cascadia Code',monospace;font-weight:500}.rationale{color:#526b7b;font-size:11px;line-height:1.65;margin:11px 0 0;display:-webkit-box;-webkit-line-clamp:4;-webkit-box-orient:vertical;overflow:hidden}.scope-alert{font-size:10px;line-height:1.55;color:#94732d;margin:9px 0 0}.row-details{margin-top:10px}.row-details>summary{font-size:11px;color:var(--teal);font-weight:600;cursor:pointer;width:fit-content}.detail-panel{margin-top:10px;border:1px solid #dbe5eb;background:#f8fafb;padding:12px;border-radius:5px;font-size:11px}.detail-panel p{white-space:pre-wrap;margin:0 0 8px}.detail-panel ul{padding-left:17px}.detail-panel pre{margin:0;max-height:360px;overflow:auto;font-size:10px}.detail-panel h3:first-child{margin-top:0}.sub-detail{margin:9px 0}.sub-detail summary{cursor:pointer;color:#4d6f7d;font-weight:600}.sub-detail .code{padding-top:7px}.review-select{width:100%;padding:9px 7px;border:1px solid #b9ccd7;background:#fff;border-radius:6px;font-size:11px;font-weight:650;outline-offset:1px}.review-select.good{border-color:#7ebfab;background:#f0faf6;color:#17654e}.review-select.bad{border-color:#ddaca8;background:#fff5f4;color:#914c47}.review-select.pending{border-color:#decb94;background:#fffaf0;color:#8d6f2c}.review-select:disabled{opacity:1;background:#eef3f5;color:#506b7b;border-color:#d5dfe5}.review-note{width:100%;min-height:58px;resize:vertical;margin-top:8px;padding:7px 8px;border:1px solid #d2dde5;border-radius:6px;background:#fff;font-size:11px;line-height:1.6}.review-note:disabled{background:transparent;color:#647c8a}.review-state{font-size:10px;margin-top:7px;line-height:1.5;color:#758b98}.review-state.incomplete{color:#b2672e}.review-state.saved{color:#397d68}.stored-icon{font-size:10px;color:#758d9c;display:block;margin-bottom:8px}.note-label{display:none}.empty-state{padding:70px 30px;text-align:center;background:#fff;max-width:760px;margin:35px auto;border:1px solid var(--border);border-radius:12px}.empty-state p{color:var(--muted);font-size:13px;margin:8px auto 20px;max-width:520px}.foot{display:flex;gap:15px;justify-content:space-between;padding:0 28px 22px;color:#758996;font-size:11px;flex-wrap:wrap}.foot code{font-size:10px}.toast{position:fixed;bottom:22px;left:50%;transform:translateX(-50%);z-index:20;max-width:min(740px,92vw);background:#17394a;color:white;border-radius:8px;padding:13px 18px;font-size:12px;box-shadow:0 6px 30px #18334733;white-space:pre-wrap}.toast[hidden]{display:none}.no-matches{padding:45px;text-align:center;color:var(--muted)}.flash{animation:flash 1.2s ease}@keyframes flash{0%,40%{background:#cceae3}100%{background:transparent}}
@media(min-height:1000px){.table-wrap{max-height:calc(100vh - 395px)}}@media(max-width:850px){.masthead,.top,.workbar,.criteria,.filters{padding-left:16px;padding-right:16px}.title-row{gap:14px}h1{font-size:26px}.stats{gap:10px}.table-wrap{margin-left:10px;margin-right:10px;max-height:64vh}.table-meta,.foot{padding-left:16px;padding-right:16px}.reviewer-hint{display:none}.mast-note{font-size:10px}.filter.search{flex-basis:100%}}
@media print{.masthead,.actions,.workbar,.criteria,.filters,.table-meta,.foot,.review-note,.toast{display:none}.top{padding:10px}.stats{margin:5px 0}.table-wrap{max-height:none;overflow:visible;border:0;margin:0}table{min-width:0}thead th,tbody td.review-cell{position:static}tbody td{font-size:9px}.code{font-size:8px}tr{break-inside:avoid}.row-details{display:none}}
</style>
</head>
<body>
<header class="masthead"><div class="brand"><span class="brand-mark">RQ2</span> WAF recommendation review</div><div class="mast-note">Local review · original generated results</div></header>
<section class="top">
 <div class="title-row"><div><div class="eyebrow">Expert assessment</div><h1>Exclusion review</h1><p class="subtitle">Read the request and generated recommendation. Choose its quality in the same row.</p></div><div class="actions"><button id="importBackup" class="btn">Restore backup</button><button id="exportJson" class="btn">Save backup</button><button id="exportCsv" class="btn primary">Export new reviews</button></div></div>
 <div class="stats"><div class="stat"><strong id="totalCount">0</strong><span>Cases in this cohort</span></div><div class="stat"><strong id="storedCount">0</strong><span>Already in database</span></div><div class="stat"><strong id="newCount">0</strong><span>New completed reviews</span></div><div class="stat"><strong id="remainingCount">0</strong><span>Still to review</span></div></div>
 <div class="progress-track" role="progressbar" id="reviewProgress" aria-label="Review progress" aria-valuemin="0" aria-valuemax="100" aria-valuenow="0"><div id="progressFill" class="progress-fill" style="width:0"></div></div>
</section>
<div class="workbar"><div class="reviewer"><label for="reviewerKey">Reviewer</label><input id="reviewerKey" maxlength="128" placeholder="Your existing reviewer key" autocomplete="off" spellcheck="false"><button id="setReviewer" class="btn">Use key</button><span class="reviewer-hint">The same pseudonymous key across your reviews.</span></div><button id="recoveryDownload" class="btn" hidden>Save recovered drafts</button><span id="saveState" class="save-state" role="status">Choose a reviewer to begin.</span></div>
<div id="notice" class="notice" hidden role="alert"></div>
<details class="criteria"><summary>What the quality choices mean</summary><p><strong>Correct as proposed</strong> and <strong>Minor wording change</strong> attest that all five criteria pass: technical correctness, resolving the false positive, narrowness, security preservation, and evidence support. Minor means editorial wording only; explain it in the note. For an incorrect proposal, select the main reason in the same dropdown. Other unassessed criteria remain “not assessable”.</p><p>For cases with no proposed exclusion, judge whether withholding it was appropriate. “Needs more review” stays pending. This page records recommendation quality; it does not establish independent event labels. Database reviews are preserved and locked. Export contains only your new completed reviews; exporting does not import them into PostgreSQL or change a WAF policy.</p></details>
<div id="tableControls"><div class="filters"><div class="filter search"><label for="searchInput">Find a case</label><input id="searchInput" type="search" placeholder="Search request, match, selector, rule, application or case #"></div><div class="filter"><label for="statusFilter">Generated outcome</label><select id="statusFilter"><option value="">All outcomes</option><option value="RECOMMEND_EXCLUSION">Exclusion proposed</option><option value="NO_EXCLUSION_RECOMMENDED">No exclusion</option><option value="INSUFFICIENT_EVIDENCE">Insufficient evidence</option></select></div><div class="filter"><label for="reviewFilter">Your review</label><select id="reviewFilter"><option value="">All reviews</option><option value="unreviewed">Still to review</option><option value="new">New completed</option><option value="stored">Already in database</option><option value="correct">Correct</option><option value="incorrect">Incorrect</option><option value="needs">Needs more review</option></select></div><div class="filter"><label for="applicationFilter">Application</label><select id="applicationFilter"><option value="">All applications</option></select></div><button id="nextPending" class="btn">Next unreviewed ↓</button></div><div class="table-meta"><span id="visibleCount">0 cases</span><span id="cohortMeta"></span></div></div>
<main><div id="emptyState" class="empty-state" hidden><div class="eyebrow">Ready for your cohort</div><h2>Open your frozen review data</h2><p>This page contains no sample recommendations. Run the provided PowerShell exporter to populate all 486 cases, or open the full JSON data export it created.</p><button id="loadDataset" class="btn primary">Open cohort JSON</button></div><div id="tableWrap" class="table-wrap"><table aria-label="WAF requests and exclusion recommendations"><colgroup><col class="case"><col class="request"><col class="match"><col class="proposal"><col class="review"></colgroup><thead><tr><th scope="col">Case</th><th scope="col">Original request &amp; matched content</th><th scope="col">WAF detection</th><th scope="col">Generated recommendation</th><th scope="col">Your quality assessment</th></tr></thead><tbody id="caseRows"></tbody></table></div></main>
<footer class="foot"><span id="footerStatus">Your decisions are saved in this browser when storage is available. Save a backup before closing.</span><span id="revisionInfo"></span></footer>
<div id="toast" class="toast" role="status" aria-live="polite" hidden></div><input id="backupFile" type="file" accept=".json,application/json" hidden><input id="datasetFile" type="file" accept=".json,application/json" hidden>
<script type="application/json" id="rq2cases">__RQ2_CASES_JSON__</script>
<script type="application/json" id="rq2settings">__RQ2_SETTINGS_JSON__</script>
<script>
'use strict';
(() => {
 const $=id=>document.getElementById(id);
 const text=v=>v===null||v===undefined?'':typeof v==='string'?v:JSON.stringify(v);
 const el=(tag,cls,value)=>{const n=document.createElement(tag);if(cls)n.className=cls;if(value!==undefined)n.textContent=text(value);return n};
 const add=(p,n)=>{p.append(n);return n};
 const strId=v=>String(v??'');
 const KEY_RE=/^[A-Za-z0-9][A-Za-z0-9_.-]{0,127}$/;
 const RATING_FIELDS=['technical_correctness','resolves_false_positive','narrowness','security_preserving','evidence_support'];
 const STATUSES=['RECOMMEND_EXCLUSION','NO_EXCLUSION_RECOMMENDED','INSUFFICIENT_EVIDENCE'];
 const STATUS_TEXT={RECOMMEND_EXCLUSION:'Exclusion proposed',NO_EXCLUSION_RECOMMENDED:'No exclusion recommended',INSUFFICIENT_EVIDENCE:'Insufficient evidence'};
 const FAIL_MAP={TECHNICAL:['technical_correctness','REJECT_TECHNICAL'],NO_RESOLUTION:['resolves_false_positive','REJECT_TECHNICAL'],OVERBROAD:['narrowness','REJECT_OVERBROAD'],SECURITY:['security_preserving','REJECT_UNSUPPORTED'],UNSUPPORTED:['evidence_support','REJECT_UNSUPPORTED']};
 const GENERATED_OPTIONS=[['CORRECT','Correct as proposed'],['MINOR_CHANGE','Minor wording change'],['INCORRECT:TECHNICAL','Incorrect · technical problem'],['INCORRECT:NO_RESOLUTION','Incorrect · does not resolve match'],['INCORRECT:OVERBROAD','Incorrect · scope too broad'],['INCORRECT:SECURITY','Incorrect · weakens protection'],['INCORRECT:UNSUPPORTED','Incorrect · evidence insufficient']];
 const NON_GEN_OPTIONS=[['NON_GEN_CORRECT','Correct to withhold exclusion'],['NON_GEN_WRONG','Incorrect to withhold exclusion']];
 const CHOICES=new Set(['','NEEDS_REVIEW',...GENERATED_OPTIONS.map(x=>x[0]),...NON_GEN_OPTIONS.map(x=>x[0])]);
 const FINAL_BATCH='RQ2-FINAL-JULY-AUGUST-2026';
 const FINAL_REVISION='sha256:99774c862dd3ee993a8689964f0068aed509bf1c64f51a6d849f463ea162b43e';
 const DISPOSITIONS=new Set(['ACCEPT_UNCHANGED','ACCEPT_MINOR_MODIFICATION','ACCEPT_SUBSTANTIAL_MODIFICATION','REJECT_TECHNICAL','REJECT_OVERBROAD','REJECT_UNSUPPORTED','APPROPRIATE_NON_GENERATION','INAPPROPRIATE_NON_GENERATION']);
 const RATINGS=new Set(['PASS','PARTIAL','FAIL','NOT_ASSESSABLE']);
 const CSV_FIELDS=['exclusion_recommendation_id','reviewer_key','quick_decision','rejection_reason',...RATING_FIELDS,'overall_disposition','minor_modification_explanation','comment','reviewed_at_utc','batch_name','batch_id','cohort_fingerprint','source_revision','sequence','event_id','source_triage_result_id','input_fingerprint'];
 let DATA=[],CFG={},reviewer='',drafts=Object.create(null),caseMap=new Map(),rowMap=new Map(),searchIndex=new Map(),lastJump=0,toastTimer,searchTimer,storageAvailable=true,recoveryBlocked=false,recoveryRaw='';
 let loadedCanonical=false;
 function showNotice(message,error=false){$('notice').textContent=message;$('notice').classList.toggle('error',error);$('notice').hidden=!message;}
 function toast(message){$('toast').textContent=message;$('toast').hidden=false;clearTimeout(toastTimer);toastTimer=setTimeout(()=>{$('toast').hidden=true},6500)}
 function snapshotIdentity(){return {batch:strId(CFG.batch),batchId:strId(CFG.batchId),sourceRevision:strId(CFG.sourceRevision),cohortFingerprint:strId(CFG.cohortFingerprint),expectedCount:Number(CFG.expectedCount)}}
 function sameIdentity(a,b){return ['batch','batchId','sourceRevision','cohortFingerprint','expectedCount'].every(k=>String(a?.[k]??'')===String(b?.[k]??''))}
 function baseKey(){return 'rq2-table-v1:'+JSON.stringify(snapshotIdentity())}
 function storageKey(){return baseKey()+':reviewer:'+reviewer}
 function safeGet(k){try{return localStorage.getItem(k)}catch{storageFailed();return null}}
 function safeSet(k,v){try{localStorage.setItem(k,v);return true}catch{storageFailed();return false}}
 function storageFailed(){storageAvailable=false;showNotice('Browser storage is unavailable. Your current decisions remain on this page only. Save a JSON backup before closing.');$('saveState').textContent='Memory only · save a backup';}
 function caseIdentity(c){return {sequence:Number(c.sequence),event_id:strId(c.event.id),exclusion_recommendation_id:strId(c.recommendation.id),source_triage_result_id:strId(c.sourceResultId),input_fingerprint:strId(c.recommendation.inputFingerprint)}}
 function sameCaseIdentity(a,c){const b=caseIdentity(c);return Object.keys(b).every(k=>String(a?.[k]??'')===String(b[k]))}
 function baseline(c){return (c.reviews||[]).find(r=>r.reviewer_key===reviewer)||null}
 function unpackReview(r){let p={};try{p=typeof r.comment==='string'?JSON.parse(r.comment):r.comment||{}}catch{}if(!p||typeof p!=='object'||Array.isArray(p))p={};const quick=typeof p.quickDecision==='string'?p.quickDecision:typeof r.quick_decision==='string'?r.quick_decision:'';let choice=quick;let reason=typeof p.rejectionReason==='string'?p.rejectionReason:typeof r.rejection_reason==='string'?r.rejection_reason:'';
   if(!reason){if(r.security_preserving==='FAIL')reason='SECURITY';else if(r.narrowness==='FAIL')reason='OVERBROAD';else if(r.resolves_false_positive==='FAIL')reason='NO_RESOLUTION';else if(r.technical_correctness==='FAIL')reason='TECHNICAL';else if(r.evidence_support==='FAIL')reason='UNSUPPORTED'}
   if(!quick){choice=({ACCEPT_UNCHANGED:'CORRECT',ACCEPT_MINOR_MODIFICATION:'MINOR_CHANGE',APPROPRIATE_NON_GENERATION:'NON_GEN_CORRECT',INAPPROPRIATE_NON_GENERATION:'NON_GEN_WRONG'})[r.overall_disposition]||'';if(String(r.overall_disposition||'').startsWith('REJECT_'))choice='INCORRECT'}
   if(choice==='INCORRECT'&&reason)choice+=':'+reason;
   const structured=p&&typeof p==='object'&&(Object.hasOwn(p,'reviewerNote')||Object.hasOwn(p,'quickDecision'));const note=structured?(p.reviewerNote||''):(typeof r.comment==='string'?r.comment:'');let consistent=false;const expected=Object.fromEntries(RATING_FIELDS.map(f=>[f,'NOT_ASSESSABLE']));let expectedDisposition='';if(choice==='CORRECT'||choice==='MINOR_CHANGE'){RATING_FIELDS.forEach(f=>expected[f]='PASS');expectedDisposition=choice==='CORRECT'?'ACCEPT_UNCHANGED':'ACCEPT_MINOR_MODIFICATION'}else if(choice.startsWith('INCORRECT:')&&FAIL_MAP[reason]){expected[FAIL_MAP[reason][0]]='FAIL';expectedDisposition=FAIL_MAP[reason][1]}else if(choice==='NON_GEN_CORRECT'||choice==='NON_GEN_WRONG')expectedDisposition=choice==='NON_GEN_CORRECT'?'APPROPRIATE_NON_GENERATION':'INAPPROPRIATE_NON_GENERATION';consistent=expectedDisposition===r.overall_disposition&&RATING_FIELDS.every(f=>r[f]===expected[f]);const displayNote=choice==='MINOR_CHANGE'?(p.minorModificationExplanation||note||''):(note||'');return {choice:consistent?choice:'STORED',note:displayNote,raw:r};
 }
 function allowedChoices(c){return new Set(['','NEEDS_REVIEW',...(c.recommendation.status==='RECOMMEND_EXCLUSION'?GENERATED_OPTIONS:NON_GEN_OPTIONS).map(x=>x[0])])}
 function deriveReview(c,draft){if(!draft||!draft.choice||draft.choice==='NEEDS_REVIEW')return null;if(!allowedChoices(c).has(draft.choice))throw Error('Invalid quality choice for case '+c.sequence);const note=String(draft.note||'').trim();if(note.length>4000)throw Error('Case '+c.sequence+' note exceeds 4,000 characters.');const r={...caseIdentity(c),reviewer_key:reviewer,quick_decision:'',rejection_reason:'',overall_disposition:'',minor_modification_explanation:'',comment:note,reviewed_at_utc:draft.reviewedAt||'',batch_name:CFG.batch,batch_id:strId(CFG.batchId),cohort_fingerprint:CFG.cohortFingerprint,source_revision:CFG.sourceRevision};RATING_FIELDS.forEach(f=>r[f]='NOT_ASSESSABLE');
   if(draft.choice==='CORRECT'||draft.choice==='MINOR_CHANGE'){if(c.recommendation.technicalStatus!=='PASS')throw Error('Case '+c.sequence+' did not pass automated technical validation.');if(draft.choice==='MINOR_CHANGE'&&!note)return null;r.quick_decision=draft.choice;r.overall_disposition=draft.choice==='CORRECT'?'ACCEPT_UNCHANGED':'ACCEPT_MINOR_MODIFICATION';RATING_FIELDS.forEach(f=>r[f]='PASS');if(draft.choice==='MINOR_CHANGE')r.minor_modification_explanation=note;}
   else if(draft.choice.startsWith('INCORRECT:')){const reason=draft.choice.split(':')[1];const [field,overall]=FAIL_MAP[reason];r.quick_decision='INCORRECT';r.rejection_reason=reason;r[field]='FAIL';r.overall_disposition=overall;}
   else {r.quick_decision=draft.choice;r.overall_disposition=draft.choice==='NON_GEN_CORRECT'?'APPROPRIATE_NON_GENERATION':'INAPPROPRIATE_NON_GENERATION';}
   return r;
 }
 function completed(c){try{return !!deriveReview(c,drafts[strId(c.sequence)])}catch{return false}}
 function snapshot(){return {format:'rq2-review-table-backup',version:1,identity:snapshotIdentity(),reviewerKey:reviewer,savedUtc:new Date().toISOString(),drafts:DATA.filter(c=>!baseline(c)&&drafts[strId(c.sequence)]).map(c=>({...caseIdentity(c),...drafts[strId(c.sequence)]}))}}
 function validateBackup(obj){if(!obj||obj.format!=='rq2-review-table-backup'||obj.version!==1)throw Error('This is not a review-table backup. Open a JSON backup exported by this table.');if(!sameIdentity(obj.identity,snapshotIdentity()))throw Error('The backup belongs to a different frozen cohort or source revision.');if(!KEY_RE.test(obj.reviewerKey||''))throw Error('The backup has no valid reviewer key.');if(reviewer&&obj.reviewerKey!==reviewer)throw Error('The backup belongs to reviewer '+obj.reviewerKey+'. Use that reviewer key before restoring.');if(!Array.isArray(obj.drafts))throw Error('The backup has an invalid draft list.');const seen=new Set(),result=Object.create(null);
   for(const d of obj.drafts){const k=strId(d.sequence),c=caseMap.get(k);if(!c||seen.has(k))throw Error('The backup contains a duplicate or unknown case.');seen.add(k);if(!sameCaseIdentity(d,c))throw Error('Case '+k+' does not match this frozen recommendation.');if((c.reviews||[]).some(r=>r.reviewer_key===obj.reviewerKey))throw Error('Case '+k+' is already recorded in the database. This backup cannot overwrite it.');if(!CHOICES.has(d.choice)||!allowedChoices(c).has(d.choice))throw Error('Case '+k+' has an invalid quality choice.');if(typeof d.note!=='string'||d.note.length>4000||typeof d.reviewedAt!=='string'||!Number.isFinite(Date.parse(d.reviewedAt)))throw Error('Case '+k+' has an invalid note or timestamp.');if(['CORRECT','MINOR_CHANGE'].includes(d.choice)&&c.recommendation.technicalStatus!=='PASS')throw Error('Case '+k+' cannot be accepted because technical validation did not pass.');result[k]={choice:d.choice,note:d.note,reviewedAt:d.reviewedAt};}
   return result;
 }
 function importBackupObject(obj){const incoming=validateBackup(obj);if(!reviewer){reviewer=obj.reviewerKey;$('reviewerKey').value=reviewer;loadDrafts();}const conflicts=Object.keys(incoming).filter(k=>drafts[k]&&(drafts[k].choice!==incoming[k].choice||drafts[k].note!==incoming[k].note));if(conflicts.length)throw Error('Restore stopped: '+conflicts.length+' case(s) already have different local decisions. Save the current backup and use a fresh copy of the page to restore the other review.');Object.assign(drafts,incoming);persist();render();toast('Restored '+Object.keys(incoming).length+' local review entries.');return Object.keys(incoming).length;}
 function loadDrafts(){drafts=Object.create(null);recoveryBlocked=false;recoveryRaw='';$('recoveryDownload').hidden=true;if(!reviewer)return;const raw=safeGet(storageKey());if(!raw)return;try{const obj=JSON.parse(raw);const filtered={...obj,drafts:(obj.drafts||[]).filter(d=>{const c=caseMap.get(strId(d.sequence));return !c||!baseline(c)})};drafts=validateBackup(filtered)}catch(e){recoveryBlocked=true;recoveryRaw=raw;$('recoveryDownload').hidden=false;showNotice('Saved browser drafts could not be restored: '+e.message+' The original storage is preserved. Save recovered drafts for recovery. New changes stay in memory; save a new JSON backup before closing.',true)}}
 function persist(){if(!reviewer)return;if(recoveryBlocked){$('saveState').textContent='Recovery needed · new changes in memory only';return}if(safeSet(storageKey(),JSON.stringify(snapshot()))){$('saveState').textContent='Saved in this browser · '+new Date().toLocaleTimeString([],{hour:'2-digit',minute:'2-digit'});}safeSet(baseKey()+':last-reviewer',reviewer);}
 function setReviewer(){const key=$('reviewerKey').value.trim();if(!KEY_RE.test(key)){toast('Use your stable reviewer key: letters, numbers, dots, hyphens or underscores, up to 128 characters.');return}if(key===reviewer)return;reviewer=key;showNotice('');loadDrafts();safeSet(baseKey()+':last-reviewer',reviewer);$('reviewerKey').value=reviewer;$('saveState').textContent=recoveryBlocked?'Recovery needed · new changes in memory only':storageAvailable?'Ready · decisions autosave in this browser':'Memory only · save a backup';render();}
 function changeDraft(c,choice,note){if(!reviewer||baseline(c))return;const k=strId(c.sequence);drafts[k]={choice,note,reviewedAt:new Date().toISOString()};if(!choice&&!note)delete drafts[k];persist();updateRowState(c);updateStats();}
 function reviewCategory(c){const b=baseline(c);const d=b?unpackReview(b):drafts[strId(c.sequence)];if(!d)return 'unreviewed';if(b&&d.choice==='STORED')return 'stored';if(d.choice==='NEEDS_REVIEW')return 'needs';if(!b&&!completed(c))return 'unreviewed';if(['CORRECT','MINOR_CHANGE','NON_GEN_CORRECT'].includes(d.choice))return 'correct';return 'incorrect'}
 function matches(c){const q=$('searchInput').value.trim().toLowerCase(),sf=$('statusFilter').value,rf=$('reviewFilter').value,af=$('applicationFilter').value;if(q&&!searchIndex.get(strId(c.sequence)).includes(q))return false;if(sf&&c.recommendation.status!==sf)return false;if(af&&text(c.event.application)!==af)return false;if(rf==='stored'&&!baseline(c))return false;if(rf==='new'&&(baseline(c)||!completed(c)))return false;if(rf==='unreviewed'&&(baseline(c)||completed(c)))return false;if(['correct','incorrect','needs'].includes(rf)&&reviewCategory(c)!==rf)return false;return true}
 function updateStats(){let stored=0,done=0,pending=0;for(const c of DATA){if(baseline(c))stored++;else if(completed(c))done++;else pending++;}$('totalCount').textContent=DATA.length.toLocaleString();$('storedCount').textContent=stored.toLocaleString();$('newCount').textContent=done.toLocaleString();$('remainingCount').textContent=pending.toLocaleString();const pct=DATA.length?((stored+done)/DATA.length)*100:0;$('progressFill').style.width=pct+'%';$('reviewProgress').setAttribute('aria-valuenow',String(Math.round(pct)));$('exportCsv').disabled=!reviewer||done===0;$('exportCsv').textContent=done?'Export '+done+' new review'+(done===1?'':'s'):'Export new reviews';$('exportJson').disabled=!reviewer||!DATA.length;$('importBackup').disabled=!DATA.length;$('nextPending').disabled=!reviewer||pending===0;}
 function updateRowState(c){const row=rowMap.get(strId(c.sequence));if(!row)return;const stored=baseline(c),d=stored?unpackReview(stored):drafts[strId(c.sequence)]||{};row.classList.toggle('row-stored',!!stored);row.classList.toggle('row-selected',!stored&&completed(c));const select=row.querySelector('[data-review-sequence]'),note=row.querySelector('[data-note-sequence]'),state=row.querySelector('.review-state');select.classList.remove('good','bad','pending');const category=reviewCategory(c);if(category==='correct')select.classList.add('good');if(category==='incorrect')select.classList.add('bad');if(category==='needs')select.classList.add('pending');note.placeholder=d.choice==='MINOR_CHANGE'?'Describe the editorial wording change (required)':'Optional expert note';note.setAttribute('aria-label',d.choice==='MINOR_CHANGE'?'Editorial explanation for case '+c.sequence:'Expert note for case '+c.sequence);state.classList.remove('incomplete','saved');if(stored){state.textContent='Recorded in the data snapshot · version '+text(stored.review_version)+'.';}else if(!reviewer){state.textContent='Set your reviewer key above to start.';}else if(d.choice==='MINOR_CHANGE'&&!String(d.note||'').trim()){state.textContent='Add the wording change to complete this review.';state.classList.add('incomplete');}else if(completed(c)){state.textContent='Complete · included in the new-review CSV.';state.classList.add('saved');}else if(d.choice==='NEEDS_REVIEW'){state.textContent='Pending · saved in backup, excluded from CSV.';}else if(d.note){state.textContent='Note saved · choose a quality decision.';}else{state.textContent='Choose a quality decision.';}}
 function addTextSection(parent,title,value){if(value===null||value===undefined||value==='')return;add(parent,el('h3','',title));if(Array.isArray(value)){const ul=add(parent,el('ul'));value.forEach(x=>add(ul,el('li','',typeof x==='object'?JSON.stringify(x):x)))}else add(parent,el('p','',value));}
 function detailsFor(c){const e=c.event,r=c.recommendation,p=r.payload||{},details=el('details','row-details');add(details,el('summary','','Rationale, scope & full evidence'));details.addEventListener('toggle',()=>{if(!details.open||details.dataset.loaded)return;details.dataset.loaded='true';const box=add(details,el('div','detail-panel'));addTextSection(box,'Model rationale',p.rationale);if(p.scopeAssessment){const sc=p.scopeAssessment;addTextSection(box,'Application / listener / hostname',[sc.applicationKey,sc.listenerKey,sc.hostname].filter(Boolean).join(' · '));addTextSection(box,'Request path (evidence)',sc.requestPath);addTextSection(box,'Policy scope assumption',sc.policyScopeAssumption);}addTextSection(box,'Narrowness',p.narrownessExplanation);addTextSection(box,'Security impact',p.securityImpact);addTextSection(box,'Assumptions',p.assumptions);addTextSection(box,'Missing evidence',p.missingEvidence);if(Array.isArray(p.evidence)&&p.evidence.length){add(box,el('h3','','Supporting evidence'));p.evidence.forEach(v=>{const d=add(box,el('div'));if(!v||typeof v!=='object'||Array.isArray(v)){add(d,el('pre','code',JSON.stringify(v)));return;}add(d,el('strong','',v.source));add(d,el('p','',v.observation));if(v.reference)add(d,el('p','',v.reference));});}addTextSection(box,'Automated errors',r.technicalErrors);addTextSection(box,'Automated warnings',r.technicalWarnings);addTextSection(box,'Observed listener / hostname',[e.listener,e.hostname].filter(Boolean).join(' · '));addTextSection(box,'WAF mode / logged action',[e.wafMode,e.loggedAction].filter(Boolean).join(' · '));addTextSection(box,'Event time',e.time);addTextSection(box,'Full matched data',e.matchValue);if(Array.isArray(c.contexts)&&c.contexts.length){add(box,el('h3','','Application and organizational context'));add(box,el('p','','Source context; not an independent human confirmation.'));c.contexts.forEach(ctx=>{const d=add(box,el('details','sub-detail'));add(d,el('summary','',[ctx.usageRole,ctx.scopeType,ctx.scopeKey].filter(Boolean).join(' · ')));add(d,el('pre','code',ctx.content));});}if(r.bicepSnippet){const d=add(box,el('details','sub-detail'));add(d,el('summary','','Generated Bicep'));add(d,el('pre','code',r.bicepSnippet));}const raw=add(box,el('details','sub-detail'));add(raw,el('summary','','Complete generated JSON and identifiers'));add(raw,el('pre','code',JSON.stringify({identity:caseIdentity(c),recommendation:r},null,2)));});return details;}
 function createRow(c){const e=c.event,r=c.recommendation,p=r.payload||{},b=baseline(c),d=b?unpackReview(b):drafts[strId(c.sequence)]||{},tr=el('tr');tr.dataset.sequence=String(c.sequence);const num=add(tr,el('td'));add(num,el('div','case-number',String(c.sequence).padStart(3,'0')));add(num,el('div','case-sub','Event '+strId(e.id)));const req=add(tr,el('td'));const rh=add(req,el('div','request-head'));add(rh,el('span','app',e.application||'Application not supplied'));if(e.method)add(rh,el('span','pill',e.method));add(req,el('pre','code uri',e.uri||'(Request URI unavailable)'));add(req,el('span','label','Matched '+(e.matchVariable||'data')));add(req,el('pre','code match-value',e.matchValue??'(Match value unavailable)'));if(e.hostname)add(req,el('div','rule-group',e.hostname));const waf=add(tr,el('td'));add(waf,el('div','rule-id',e.ruleId||'—'));add(waf,el('div','rule-message',e.message||'Rule message unavailable'));add(waf,el('div','rule-group',e.ruleGroup));add(waf,el('span','label','Automated validation'));add(waf,el('span','pill '+(r.technicalStatus==='PASS'?'teal':'amber'),r.technicalStatus||'Not supplied'));if(r.narrownessRisk)add(waf,el('div','rule-message','Risk tag: '+r.narrownessRisk));const proposal=add(tr,el('td'));const ph=add(proposal,el('div','proposal-title'));add(ph,el('span','pill '+(r.status==='RECOMMEND_EXCLUSION'?'teal':r.status==='INSUFFICIENT_EVIDENCE'?'amber':'gray'),STATUS_TEXT[r.status]||r.status));if(r.status==='RECOMMEND_EXCLUSION'){const dl=add(proposal,el('dl','mapping'));const mappings=[['Rule(s)',Array.isArray(p.ruleIds)?p.ruleIds.join(', '):p.ruleIds],['Variable',p.matchVariable],['Operator',p.selectorMatchOperator],['Selector',p.selector],['Ruleset',[p.ruleSetType,p.ruleSetVersion].filter(Boolean).join(' ')]];mappings.forEach(([k,v])=>{add(dl,el('dt','',k));add(dl,el('dd',k==='Selector'?'mono':'',v??'Not supplied'))});if(p.policyScopeReviewRequired)add(proposal,el('p','scope-alert','Policy scope requires review. Request path alone does not constrain this exclusion.'));}else add(proposal,el('p','rule-message','No exclusion was generated. Judge whether this decision is appropriate.'));if(p.rationale)add(proposal,el('p','rationale',p.rationale));add(proposal,detailsFor(c));const rev=add(tr,el('td','review-cell'));if(b)add(rev,el('span','stored-icon','✓ Previously recorded · read only'));const select=add(rev,el('select','review-select'));select.dataset.reviewSequence=String(c.sequence);select.setAttribute('aria-label','Quality for case '+c.sequence);select.add(new Option('— Choose quality —',''));const choices=r.status==='RECOMMEND_EXCLUSION'?GENERATED_OPTIONS:NON_GEN_OPTIONS;choices.forEach(([v,t])=>{const o=new Option(t,v);if(!b&&['CORRECT','MINOR_CHANGE'].includes(v)&&r.technicalStatus!=='PASS'){o.disabled=true;o.text+=' (validation not PASS)'}select.add(o)});select.add(new Option('Needs more review','NEEDS_REVIEW'));if(b&&(!d.choice||!Array.from(select.options).some(o=>o.value===d.choice))){const val='STORED';select.add(new Option(text(b.overall_disposition),val));select.value=val}else select.value=d.choice||'';select.disabled=!!b||!reviewer;const note=add(rev,el('textarea','review-note'));note.dataset.noteSequence=String(c.sequence);note.maxLength=4000;note.rows=2;note.value=d.note||'';note.disabled=!!b||!reviewer;add(rev,el('div','review-state'));if(b){const storedDetails=add(rev,el('details','row-details'));add(storedDetails,el('summary','','Original recorded review'));const sb=add(storedDetails,el('div','detail-panel'));add(sb,el('pre','code',JSON.stringify(b,null,2)))}select.addEventListener('change',()=>changeDraft(c,select.value,note.value));note.addEventListener('input',()=>changeDraft(c,select.value,note.value));rowMap.set(strId(c.sequence),tr);return tr;}
 function render(){rowMap.clear();const frag=document.createDocumentFragment();const visible=DATA.filter(matches);for(const c of visible)frag.append(createRow(c));$('caseRows').replaceChildren(frag);if(!visible.length){const tr=el('tr'),td=add(tr,el('td','no-matches','No cases match your filters.'));td.colSpan=5;$('caseRows').append(tr);}for(const c of visible)updateRowState(c);$('visibleCount').textContent=visible.length===DATA.length?'Showing all '+DATA.length+' cases':'Showing '+visible.length+' of '+DATA.length+' cases';$('emptyState').hidden=DATA.length>0;$('tableWrap').hidden=!DATA.length;$('tableControls').hidden=!DATA.length;updateStats();}
 function exportRows(){if(!KEY_RE.test(reviewer))throw Error('Set your reviewer key before exporting.');return DATA.filter(c=>!baseline(c)).map(c=>deriveReview(c,drafts[strId(c.sequence)])).filter(Boolean)}
 function csvCell(v){let value=text(v);if(/^[\s\u0000-\u001f]*[=+@\-]/.test(value))value="'"+value;return '"'+value.replace(/"/g,'""')+'"'}
 function makeCsv(rows){return '\uFEFF'+[CSV_FIELDS.join(','),...rows.map(r=>CSV_FIELDS.map(k=>csvCell(r[k])).join(','))].join('\r\n')+'\r\n'}
 function download(name,content,type){const url=URL.createObjectURL(new Blob([content],{type}));const a=el('a');a.href=url;a.download=name;document.body.append(a);a.click();a.remove();setTimeout(()=>URL.revokeObjectURL(url),10000)}
 function exportCsv(){try{const rows=exportRows();if(!rows.length){toast('There are no new completed reviews to export.');return}download('RQ2_Recommendation_Table_'+rows.length+'_reviews.csv',makeCsv(rows),'text/csv;charset=utf-8');toast('Exported '+rows.length+' new reviews. Existing database reviews were excluded. The CSV is ready for the existing importer.');}catch(e){toast(e.message)}}
 function exportJson(){if(!reviewer){toast('Set your reviewer key first.');return}download('RQ2_Table_'+reviewer+'_backup.json',JSON.stringify(snapshot(),null,2),'application/json;charset=utf-8');toast('Backup saved. It includes completed decisions, pending decisions and notes.');}
 function validateDataset(obj,requireIntegrity=false){if(!obj||!obj.settings||!Array.isArray(obj.cases))throw Error('Choose the full cohort JSON exported by Show-RQ2Review-Table.ps1.');const cfg=obj.settings,cases=obj.cases;if(obj.integrity||requireIntegrity){const checks=obj.integrity;if(!checks||checks.batchStatus!=='COMPLETED'||Number(checks.batchCount)!==1||Number(checks.firstSequence)!==1||Number(checks.lastSequence)!==486)throw Error('The cohort export lacks a valid completed-batch integrity report.');for(const k of ['itemCount','distinctSequenceCount','distinctEventCount','distinctSourceResultCount','distinctRecommendationCount']){if(Number(checks[k])!==486)throw Error('Cohort integrity check failed: '+k)}for(const k of ['incompleteItemCount','missingRecommendationCount','missingEventCount','missingSourceResultCount','recommendationSourceMismatchCount','recommendationEventMismatchCount','sourceResultEventMismatchCount','sourceRevisionMismatchCount','nonAttemptOneRecommendationCount','nonAttemptOneSourceResultCount']){if(checks[k]===undefined||checks[k]===null||Number(checks[k])!==0)throw Error('Cohort integrity check failed: '+k)}}const positiveSafe=v=>(typeof v==='number'||(typeof v==='string'&&/^[1-9][0-9]*$/.test(v)))&&Number.isSafeInteger(Number(v))&&Number(v)>0;if(cfg.batch!==FINAL_BATCH||cfg.sourceRevision!==FINAL_REVISION||Number(cfg.expectedCount)!==486||cases.length!==486)throw Error('This page requires all 486 cases from the frozen final RQ2 batch and source revision.');if(!positiveSafe(cfg.batchId))throw Error('Invalid frozen batch ID.');if(!cfg.batch||!cfg.batchId||!cfg.sourceRevision||!cfg.cohortFingerprint||!Number.isInteger(Number(cfg.expectedCount)))throw Error('The cohort identity is incomplete.');if(cases.length!==Number(cfg.expectedCount))throw Error('The full cohort count does not match its identity.');const sequence=new Set(),events=new Set(),recs=new Set(),results=new Set();for(const c of cases){if(!Number.isInteger(Number(c.sequence))||Number(c.sequence)<1||Number(c.sequence)>cases.length||sequence.has(Number(c.sequence)))throw Error('Invalid or duplicated sequence in cohort.');sequence.add(Number(c.sequence));if(!c.event||!positiveSafe(c.event.id)||!positiveSafe(c.recommendation?.id)||!positiveSafe(c.sourceResultId))throw Error('Missing case identity.');if(events.has(strId(c.event.id))||recs.has(strId(c.recommendation.id))||results.has(strId(c.sourceResultId)))throw Error('Duplicated event, source result or recommendation.');events.add(strId(c.event.id));recs.add(strId(c.recommendation.id));results.add(strId(c.sourceResultId));if(!STATUSES.includes(c.recommendation.status)||c.itemStatus!=='COMPLETED'||c.recommendation.sourceRevision!==cfg.sourceRevision||!c.recommendation.inputFingerprint)throw Error('The cohort contains an incomplete or mismatched recommendation.');if(c.reviews&&!Array.isArray(c.reviews))throw Error('Invalid recorded reviews.');const keys=new Set();for(const r of c.reviews||[]){if(!KEY_RE.test(r.reviewer_key||'')||keys.has(r.reviewer_key)||!positiveSafe(r.review_version)||!positiveSafe(r.exclusion_recommendation_review_id)||!DISPOSITIONS.has(r.overall_disposition)||!RATING_FIELDS.every(f=>RATINGS.has(r[f])))throw Error('Invalid or duplicate reviewer baseline.');const nonGenDisposition=['APPROPRIATE_NON_GENERATION','INAPPROPRIATE_NON_GENERATION'].includes(r.overall_disposition);if((c.recommendation.status!=='RECOMMEND_EXCLUSION')!==nonGenDisposition)throw Error('Recorded review type does not match its recommendation.');keys.add(r.reviewer_key);}}return obj;}
 function loadDataset(obj,requireIntegrity=false){validateDataset(obj,requireIntegrity);DATA=[...obj.cases].sort((a,b)=>Number(a.sequence)-Number(b.sequence));CFG=obj.settings;caseMap=new Map(DATA.map(c=>[strId(c.sequence),c]));searchIndex=new Map(DATA.map(c=>[strId(c.sequence),[c.sequence,strId(c.sequence).padStart(3,'0'),c.event.id,c.event.application,c.event.listener,c.event.hostname,c.event.uri,c.event.ruleId,c.event.ruleGroup,c.event.message,c.event.matchVariable,c.event.matchValue,c.recommendation.payload?.selector,c.recommendation.payload?.rationale,c.recommendation.status].map(text).join(' ').toLowerCase()]));const apps=[...new Set(DATA.map(c=>text(c.event.application)).filter(Boolean))].sort();$('applicationFilter').replaceChildren(new Option('All applications',''));apps.forEach(x=>$('applicationFilter').add(new Option(x,x)));$('searchInput').value='';$('statusFilter').value='';$('reviewFilter').value='';$('applicationFilter').value='';const keys=CFG.reviewerKeys||[...new Set(DATA.flatMap(c=>(c.reviews||[]).map(r=>r.reviewer_key)))];const remembered=safeGet(baseKey()+':last-reviewer');reviewer=KEY_RE.test(CFG.reviewerKey||'')?CFG.reviewerKey:KEY_RE.test(remembered||'')?remembered:keys.length===1&&KEY_RE.test(keys[0])?keys[0]:'';$('reviewerKey').value=reviewer;loadDrafts();$('cohortMeta').textContent=CFG.batch+' · '+DATA.filter(c=>c.recommendation.status==='RECOMMEND_EXCLUSION').length+' proposed exclusions';$('revisionInfo').textContent='Snapshot '+String(CFG.generatedUtc||'date not supplied')+' · source '+String(CFG.sourceRevision).replace(/^sha256:/,'').slice(0,12)+'…';$('revisionInfo').title=CFG.sourceRevision;$('saveState').textContent=reviewer?(recoveryBlocked?'Recovery needed · new changes in memory only':storageAvailable?'Ready · decisions autosave in this browser':'Memory only · save a backup'):'Choose your reviewer key to begin.';loadedCanonical=true;render();}
 function nextPending(){const candidates=DATA.filter(c=>!baseline(c)&&!completed(c));if(!candidates.length)return;const c=candidates.find(c=>c.sequence>lastJump)||candidates[0];lastJump=Number(c.sequence);if(!matches(c)){$('searchInput').value='';$('statusFilter').value='';$('reviewFilter').value='';$('applicationFilter').value='';render()}const row=rowMap.get(strId(c.sequence));row.scrollIntoView({behavior:'smooth',block:'center',inline:'nearest'});const select=row.querySelector('[data-review-sequence]');select.focus({preventScroll:true});row.classList.add('flash');setTimeout(()=>row.classList.remove('flash'),1300)}
 $('recoveryDownload').addEventListener('click',()=>{if(recoveryRaw)download('RQ2_'+reviewer+'_recovered-browser-drafts.json',recoveryRaw,'application/json;charset=utf-8')});$('setReviewer').addEventListener('click',setReviewer);$('reviewerKey').addEventListener('keydown',e=>{if(e.key==='Enter')setReviewer()});$('searchInput').addEventListener('input',()=>{clearTimeout(searchTimer);searchTimer=setTimeout(render,160)});['statusFilter','reviewFilter','applicationFilter'].forEach(id=>$(id).addEventListener('change',render));$('nextPending').addEventListener('click',nextPending);$('exportCsv').addEventListener('click',exportCsv);$('exportJson').addEventListener('click',exportJson);$('importBackup').addEventListener('click',()=>$('backupFile').click());$('loadDataset').addEventListener('click',()=>$('datasetFile').click());$('backupFile').addEventListener('change',async e=>{const f=e.target.files?.[0];if(!f)return;try{if(f.size>20*1024*1024)throw Error('The backup is too large.');importBackupObject(JSON.parse(await f.text()))}catch(err){toast('Restore failed: '+err.message)}finally{e.target.value=''}});$('datasetFile').addEventListener('change',async e=>{const f=e.target.files?.[0];if(!f)return;try{if(f.size>100*1024*1024)throw Error('The cohort file is too large.');loadDataset(JSON.parse(await f.text()),true);showNotice('');toast('Loaded all '+DATA.length+' cases.')}catch(err){toast('Could not load cohort: '+err.message)}finally{e.target.value=''}});
 window.RQ2Test={snapshot,deriveReview,validateBackup,importBackupObject,exportRows,makeCsv,validateDataset,getDataset:()=>({settings:CFG,cases:DATA}),getReviewer:()=>reviewer,getDrafts:()=>JSON.parse(JSON.stringify(drafts))};
 try{const casesText=$('rq2cases').textContent.trim(),settingsText=$('rq2settings').textContent.trim();const cases=casesText.startsWith('__RQ2_')?[]:JSON.parse(casesText),settings=settingsText.startsWith('__RQ2_')?{}:JSON.parse(settingsText);if(cases.length)loadDataset({settings,cases});else{DATA=[];CFG={};render();}}catch(err){DATA=[];CFG={};render();showNotice('The embedded cohort could not be loaded: '+err.message,true)}
})();
</script>
</body>
</html>
'@

if (-not $htmlTemplate.Contains('__RQ2_CASES_JSON__') -or -not $htmlTemplate.Contains('__RQ2_SETTINGS_JSON__')) {
    throw 'The HTML template is incomplete. No output was replaced.'
}
# A single template pass prevents a literal placeholder inside WAF evidence
# from being interpreted as a second replacement instruction.
$html = [Text.RegularExpressions.Regex]::Replace(
    $htmlTemplate,
    '__RQ2_(?:CASES|SETTINGS)_JSON__',
    [Text.RegularExpressions.MatchEvaluator]{
        param($match)
        if ($match.Value -ceq '__RQ2_CASES_JSON__') { return $caseJson }
        return $settingsJson
    }
)
$outputRoot = [IO.Path]::GetFullPath($OutputDirectory)
$null = [IO.Directory]::CreateDirectory($outputRoot)
$htmlPath = Join-Path $outputRoot 'RQ2-Review-Table.html'
$dataPath = Join-Path $outputRoot 'RQ2-Review-Table.data.json'
$htmlTemp = Join-Path $outputRoot ('.rq2-table-' + [guid]::NewGuid().ToString('N') + '.html.tmp')
$dataTemp = Join-Path $outputRoot ('.rq2-table-' + [guid]::NewGuid().ToString('N') + '.json.tmp')
try {
    [IO.File]::WriteAllText($htmlTemp, $html, $utf8)
    [IO.File]::WriteAllText($dataTemp, (ConvertTo-Json -InputObject $snapshot -Depth 100), $utf8)
    [IO.File]::Move($dataTemp, $dataPath, $true)
    [IO.File]::Move($htmlTemp, $htmlPath, $true)
} finally {
    Remove-Item -LiteralPath $htmlTemp, $dataTemp -Force -ErrorAction SilentlyContinue
}

$existingReviewCount = 0
foreach ($case in $cases) { $existingReviewCount += $case['reviews'].Count }
Write-Host ("Ready: {0} cases; {1} saved reviewer records loaded." -f $cases.Count, $existingReviewCount)
Write-Host "Review table: $htmlPath"
Write-Host "Data snapshot: $dataPath"
if (-not $NoOpen) {
    try { Start-Process -FilePath $htmlPath | Out-Null }
    catch { Write-Warning 'The browser could not be opened automatically. Open the Review table path above.' }
}
