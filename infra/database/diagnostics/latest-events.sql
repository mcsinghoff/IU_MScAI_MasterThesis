WITH parameters AS (
    SELECT LEAST(GREATEST(:'diag_limit'::integer, 1), 100) AS row_limit
),
rows AS (
    SELECT
        e.event_id,
        e.source_event_id,
        e.source_type,
        e.import_batch,
        e.event_time,
        e.application_key,
        e.listener_key,
        e.hostname,
        e.environment,
        e.waf_mode,
        e.rule_id,
        e.rule_group,
        e.message,
        e.action,
        e.request_method,
        e.request_uri,
        e.match_variable,
        LEFT(COALESCE(e.match_value, ''), 2000) AS match_value_preview,
        e.client_id_pseudonym,
        e.content_hash,
        e.imported_at
    FROM public.waf_event e
    ORDER BY e.event_id DESC
    LIMIT (SELECT row_limit FROM parameters)
)
SELECT jsonb_pretty(
    jsonb_build_object(
        'diagnostic', 'latest-events',
        'generatedAt', NOW(),
        'count', (SELECT COUNT(*) FROM rows),
        'rows', COALESCE(
            (SELECT jsonb_agg(to_jsonb(r) ORDER BY r.event_id DESC) FROM rows r),
            '[]'::jsonb
        )
    )
);
