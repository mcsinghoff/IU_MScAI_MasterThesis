WITH parameters AS (
    SELECT LEAST(GREATEST(:'diag_limit'::integer, 1), 100) AS row_limit
),
rows AS (
    SELECT
        av.analyst_validation_id,
        av.event_id,
        av.triage_result_id,
        av.analyst_key,
        av.validation_purpose,
        av.classification,
        av.comment,
        av.reusable_knowledge,
        av.validated_at,
        tr.experiment_run_id,
        tr.classification AS initial_classification,
        tr.confidence AS initial_confidence,
        e.event_time,
        e.application_key,
        e.listener_key,
        e.rule_id,
        e.request_uri,
        e.match_variable
    FROM public.analyst_validation av
    JOIN public.waf_event e ON e.event_id = av.event_id
    LEFT JOIN public.triage_result tr ON tr.triage_result_id = av.triage_result_id
    ORDER BY av.analyst_validation_id DESC
    LIMIT (SELECT row_limit FROM parameters)
)
SELECT jsonb_pretty(
    jsonb_build_object(
        'diagnostic', 'latest-validations',
        'generatedAt', NOW(),
        'count', (SELECT COUNT(*) FROM rows),
        'rows', COALESCE(
            (SELECT jsonb_agg(to_jsonb(r) ORDER BY r.analyst_validation_id DESC) FROM rows r),
            '[]'::jsonb
        )
    )
);
