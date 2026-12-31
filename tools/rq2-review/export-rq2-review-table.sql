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
