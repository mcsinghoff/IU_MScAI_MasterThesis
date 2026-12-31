WITH parameters AS (
    SELECT LEAST(GREATEST(:'diag_limit'::integer, 1), 100) AS row_limit
),
rows AS (
    SELECT
        cv.context_version_id,
        cv.scope_type,
        cv.scope_key,
        cv.version,
        cv.source_path,
        cv.source_commit,
        cv.content_hash,
        cv.runtime_context,
        cv.is_active,
        cv.created_at
    FROM public.context_version cv
    ORDER BY cv.context_version_id DESC
    LIMIT (SELECT row_limit FROM parameters)
)
SELECT jsonb_pretty(
    jsonb_build_object(
        'diagnostic', 'context-history',
        'generatedAt', NOW(),
        'count', (SELECT COUNT(*) FROM rows),
        'rows', COALESCE(
            (SELECT jsonb_agg(to_jsonb(r) ORDER BY r.context_version_id DESC) FROM rows r),
            '[]'::jsonb
        )
    )
);
