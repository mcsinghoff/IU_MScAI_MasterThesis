WITH parameters AS (
    SELECT LEAST(GREATEST(:'diag_limit'::integer, 1), 100) AS row_limit
),
rows AS (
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
        tr.input_tokens,
        tr.output_tokens,
        tr.latency_ms,
        tr.response_metadata,
        tr.created_at,
        e.event_time,
        e.application_key,
        e.listener_key,
        e.rule_id,
        e.request_method,
        e.request_uri,
        e.match_variable,
        (SELECT COUNT(*) FROM public.triage_context_usage tcu WHERE tcu.triage_result_id = tr.triage_result_id) AS context_usage_count,
        (SELECT COUNT(*) FROM public.memory_retrieval mr WHERE mr.triage_result_id = tr.triage_result_id) AS memory_retrieval_count,
        (SELECT COUNT(*) FROM public.analyst_validation av WHERE av.triage_result_id = tr.triage_result_id) AS validation_count
    FROM public.triage_result tr
    JOIN public.experiment_run er ON er.experiment_run_id = tr.experiment_run_id
    JOIN public.waf_event e ON e.event_id = tr.event_id
    ORDER BY tr.triage_result_id DESC
    LIMIT (SELECT row_limit FROM parameters)
)
SELECT jsonb_pretty(
    jsonb_build_object(
        'diagnostic', 'latest-triage',
        'generatedAt', NOW(),
        'count', (SELECT COUNT(*) FROM rows),
        'rows', COALESCE(
            (SELECT jsonb_agg(to_jsonb(r) ORDER BY r.triage_result_id DESC) FROM rows r),
            '[]'::jsonb
        )
    )
);
