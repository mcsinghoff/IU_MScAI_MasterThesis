WITH counts AS (
    SELECT jsonb_build_object(
        'schemaMigration', (SELECT COUNT(*) FROM public.schema_migration),
        'contextVersion', (SELECT COUNT(*) FROM public.context_version),
        'crsRule', (SELECT COUNT(*) FROM public.crs_rule),
        'experimentRun', (SELECT COUNT(*) FROM public.experiment_run),
        'wafEvent', (SELECT COUNT(*) FROM public.waf_event),
        'triageResult', (SELECT COUNT(*) FROM public.triage_result),
        'triageContextUsage', (SELECT COUNT(*) FROM public.triage_context_usage),
        'analystValidation', (SELECT COUNT(*) FROM public.analyst_validation),
        'memoryItem', (SELECT COUNT(*) FROM public.memory_item),
        'memoryRetrieval', (SELECT COUNT(*) FROM public.memory_retrieval)
    ) AS value
),
latest AS (
    SELECT jsonb_build_object(
        'eventImportedAt', (SELECT MAX(imported_at) FROM public.waf_event),
        'triageCreatedAt', (SELECT MAX(created_at) FROM public.triage_result),
        'validationCreatedAt', (SELECT MAX(validated_at) FROM public.analyst_validation),
        'memoryCreatedAt', (SELECT MAX(created_at) FROM public.memory_item),
        'contextCreatedAt', (SELECT MAX(created_at) FROM public.context_version)
    ) AS value
)
SELECT jsonb_pretty(
    jsonb_build_object(
        'diagnostic', 'summary',
        'generatedAt', NOW(),
        'database', current_database(),
        'databaseUser', current_user,
        'serverVersion', current_setting('server_version'),
        'transactionReadOnly', current_setting('transaction_read_only')::boolean,
        'schemaVersion', COALESCE((SELECT MAX(version) FROM public.schema_migration), 0),
        'counts', counts.value,
        'latest', latest.value
    )
)
FROM counts
CROSS JOIN latest;
