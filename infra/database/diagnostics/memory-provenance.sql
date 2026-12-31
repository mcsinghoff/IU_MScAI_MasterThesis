WITH parameters AS (
    SELECT :'record_id'::bigint AS memory_id
),
target AS (
    SELECT mi.*
    FROM public.memory_item mi
    JOIN parameters p ON p.memory_id = mi.memory_id
),
source_validation AS (
    SELECT
        av.analyst_validation_id,
        av.event_id,
        av.triage_result_id,
        av.analyst_key,
        av.validation_purpose,
        av.classification,
        av.comment,
        av.reusable_knowledge,
        av.validated_at
    FROM public.analyst_validation av
    JOIN target t ON t.source_validation_id = av.analyst_validation_id
),
source_triage AS (
    SELECT
        tr.triage_result_id,
        tr.experiment_run_id,
        er.run_name,
        tr.event_id,
        tr.attempt_number,
        tr.memory_enabled,
        tr.classification,
        tr.confidence,
        tr.rationale,
        tr.evidence,
        tr.recommended_action,
        tr.model_provider,
        tr.model_name,
        tr.model_version,
        tr.prompt_version,
        tr.created_at
    FROM source_validation sv
    JOIN public.triage_result tr
      ON tr.triage_result_id = sv.triage_result_id
    JOIN public.experiment_run er
      ON er.experiment_run_id = tr.experiment_run_id
),
source_event AS (
    SELECT
        e.event_id,
        e.source_event_id,
        e.event_time,
        e.application_key,
        e.listener_key,
        e.environment,
        e.waf_mode,
        e.rule_id,
        e.rule_group,
        e.message,
        e.action,
        e.request_method,
        e.request_uri,
        e.match_variable,
        e.match_value,
        e.content_hash,
        e.normalized_event,
        e.imported_at
    FROM source_validation sv
    JOIN public.waf_event e ON e.event_id = sv.event_id
),
predecessor AS (
    SELECT parent.*
    FROM target t
    JOIN public.memory_item parent
      ON parent.memory_id = t.supersedes_memory_id
),
successors AS (
    SELECT COALESCE(
        jsonb_agg(to_jsonb(child) ORDER BY child.version, child.memory_id),
        '[]'::jsonb
    ) AS value
    FROM target t
    JOIN public.memory_item child
      ON child.supersedes_memory_id = t.memory_id
)
SELECT jsonb_pretty(
    jsonb_build_object(
        'diagnostic', 'memory-provenance',
        'generatedAt', NOW(),
        'requestedMemoryId', (SELECT memory_id FROM parameters),
        'found', EXISTS(SELECT 1 FROM target),
        'memory', (SELECT to_jsonb(t) FROM target t),
        'sourceValidation', (SELECT to_jsonb(sv) FROM source_validation sv),
        'sourceTriageResult', (SELECT to_jsonb(st) FROM source_triage st),
        'sourceEvent', (SELECT to_jsonb(se) FROM source_event se),
        'supersedes', (SELECT to_jsonb(p) FROM predecessor p),
        'supersededBy', (SELECT value FROM successors)
    )
);
