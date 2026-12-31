WITH parameters AS (
    SELECT LEAST(GREATEST(:'diag_limit'::integer, 1), 100) AS row_limit
),
rows AS (
    SELECT
        er.experiment_run_id,
        er.run_name,
        er.memory_enabled,
        er.model_provider,
        er.model_name,
        er.model_version,
        er.prompt_version,
        er.configuration,
        er.status,
        er.started_at,
        er.completed_at,
        er.created_at,
        (SELECT COUNT(*) FROM public.triage_result tr WHERE tr.experiment_run_id = er.experiment_run_id) AS triage_result_count,
        (SELECT COUNT(*)
         FROM public.analyst_validation av
         JOIN public.triage_result tr ON tr.triage_result_id = av.triage_result_id
         WHERE tr.experiment_run_id = er.experiment_run_id) AS validation_count,
        (SELECT COUNT(*)
         FROM public.memory_retrieval mr
         JOIN public.triage_result tr ON tr.triage_result_id = mr.triage_result_id
         WHERE tr.experiment_run_id = er.experiment_run_id) AS memory_retrieval_count,
        COALESCE((
            SELECT jsonb_object_agg(classification, classification_count)
            FROM (
                SELECT tr.classification, COUNT(*) AS classification_count
                FROM public.triage_result tr
                WHERE tr.experiment_run_id = er.experiment_run_id
                GROUP BY tr.classification
            ) grouped
        ), '{}'::jsonb) AS classification_counts
    FROM public.experiment_run er
    ORDER BY er.experiment_run_id DESC
    LIMIT (SELECT row_limit FROM parameters)
)
SELECT jsonb_pretty(
    jsonb_build_object(
        'diagnostic', 'experiment-runs',
        'generatedAt', NOW(),
        'count', (SELECT COUNT(*) FROM rows),
        'rows', COALESCE(
            (SELECT jsonb_agg(to_jsonb(r) ORDER BY r.experiment_run_id DESC) FROM rows r),
            '[]'::jsonb
        )
    )
);
