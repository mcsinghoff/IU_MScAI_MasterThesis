WITH parameters AS (
    SELECT LEAST(GREATEST(:'diag_limit'::integer, 1), 100) AS row_limit
),
rows AS (
    SELECT
        mi.memory_id,
        mi.application_key,
        mi.listener_key,
        mi.rule_id,
        mi.rule_family,
        mi.endpoint_pattern,
        mi.match_variable_pattern,
        mi.fact,
        mi.structured_memory,
        mi.status,
        mi.version,
        mi.source_validation_id,
        mi.supersedes_memory_id,
        mi.created_at,
        mi.retired_at,
        av.analyst_key,
        av.classification AS analyst_classification,
        av.validated_at,
        tr.experiment_run_id,
        tr.triage_result_id AS source_triage_result_id,
        e.event_id AS source_event_id,
        e.event_time AS source_event_time
    FROM public.memory_item mi
    JOIN public.analyst_validation av
      ON av.analyst_validation_id = mi.source_validation_id
    LEFT JOIN public.triage_result tr
      ON tr.triage_result_id = av.triage_result_id
    JOIN public.waf_event e
      ON e.event_id = av.event_id
    WHERE mi.status = 'VALIDATED'
    ORDER BY mi.memory_id DESC
    LIMIT (SELECT row_limit FROM parameters)
)
SELECT jsonb_pretty(
    jsonb_build_object(
        'diagnostic', 'active-memories',
        'generatedAt', NOW(),
        'count', (SELECT COUNT(*) FROM rows),
        'rows', COALESCE(
            (SELECT jsonb_agg(to_jsonb(r) ORDER BY r.memory_id DESC) FROM rows r),
            '[]'::jsonb
        )
    )
);
