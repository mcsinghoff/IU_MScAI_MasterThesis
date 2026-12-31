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
        cv.content_markdown,
        cv.runtime_context,
        cv.is_active,
        cv.created_at
    FROM public.context_version cv
    WHERE cv.is_active = true
    ORDER BY
        CASE cv.scope_type
            WHEN 'ORGANIZATION' THEN 1
            WHEN 'APPLICATION' THEN 2
            WHEN 'LISTENER' THEN 3
            ELSE 4
        END,
        cv.scope_key
    LIMIT (SELECT row_limit FROM parameters)
)
SELECT jsonb_pretty(
    jsonb_build_object(
        'diagnostic', 'active-context',
        'generatedAt', NOW(),
        'count', (SELECT COUNT(*) FROM rows),
        'rows', COALESCE(
            (SELECT jsonb_agg(to_jsonb(r) ORDER BY r.scope_type, r.scope_key) FROM rows r),
            '[]'::jsonb
        )
    )
);
