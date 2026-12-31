-- Read-only deployment readiness, not an experiment-readiness/accuracy claim.
WITH required_tables(version, name) AS (
    VALUES
      (1, 'public.waf_event'), (1, 'public.triage_result'),
      (1, 'public.analyst_validation'), (1, 'public.memory_item'), (1, 'public.memory_retrieval'),
      (5, 'public.experiment_run_event'), (5, 'public.experiment_run_batch_definition'),
      (6, 'public.experiment_evaluation'), (6, 'public.experiment_evaluation_event'),
      (7, 'public.experiment_run_memory_definition'), (7, 'public.experiment_run_memory_snapshot')
), required_functions(version, signature) AS (
    VALUES
      (6, 'public.build_paired_evaluation_dataset(bigint,bigint,integer)'),
      (6, 'public.persist_paired_evaluation(jsonb,jsonb)'),
      (9, 'public.build_paired_evaluation_dataset_v2(bigint,bigint,integer,text)'),
      (14, 'public.build_paired_evaluation_dataset_v3(bigint,bigint,integer,text)'),
      (14, 'public.persist_paired_evaluation_v2(jsonb,jsonb)'),
      (13, 'public.resolve_memory_source_mode_v1(bigint)')
), checks AS (
    SELECT version, name AS object_name, to_regclass(name) IS NOT NULL AS present,
           true AS executable
    FROM required_tables
    UNION ALL
    SELECT version, signature, to_regprocedure(signature) IS NOT NULL,
           COALESCE(has_function_privilege(current_user, to_regprocedure(signature), 'EXECUTE'), false)
    FROM required_functions
), versions AS (
    SELECT COALESCE(jsonb_agg(version ORDER BY version), '[]'::jsonb) AS applied
    FROM public.schema_migration
)
SELECT jsonb_build_object(
    'database', current_database(),
    'databaseUser', current_user,
    'transactionReadOnly', current_setting('transaction_read_only')::boolean,
    'requiredSchemaVersion', 14,
    'appliedVersions', versions.applied,
    'missingVersions', (
        SELECT COALESCE(jsonb_agg(v ORDER BY v), '[]'::jsonb)
        FROM generate_series(1, 14) v
        WHERE NOT EXISTS (SELECT 1 FROM public.schema_migration m WHERE m.version = v)
    ),
    'objects', (SELECT jsonb_agg(jsonb_build_object(
        'version', version, 'name', object_name, 'present', present, 'executable', executable
    ) ORDER BY version, object_name) FROM checks),
    'ready', NOT EXISTS (
        SELECT 1 FROM generate_series(1, 14) v
        WHERE NOT EXISTS (SELECT 1 FROM public.schema_migration m WHERE m.version = v)
    ) AND NOT EXISTS (SELECT 1 FROM checks WHERE NOT present OR NOT executable)
)
FROM versions;
