-- connect to db via psql command line tool and run the following command to get the db versions and check if the required tables and functions exist 
-- psql `
--   --host 'db.example.invalid' `
--   --username 'waf_triage_agent' `
--   --dbname 'waf_triage' `
--   --command @"
SELECT
    version,
    description,
    applied_at
FROM public.schema_migration
ORDER BY version;

SELECT
    to_regclass('public.experiment_run_memory_definition')
        AS memory_definition,
    to_regclass('public.experiment_run_memory_snapshot')
        AS memory_snapshot,
    to_regclass('public.experiment_run_cohort_selection')
        AS cohort_selection,
    to_regprocedure(
        'public.prepare_experiment_batch_v2(bigint,jsonb,bigint,integer,text,bigint,timestamp with time zone,timestamp with time zone,jsonb,jsonb,integer)'
    ) AS batch_v2_function;
-- "@
--
--if ($LASTEXITCODE -ne 0) {
--    throw 'Database verification failed.'
--}