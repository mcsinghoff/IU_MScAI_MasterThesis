\set ON_ERROR_STOP on

SET ROLE waf_triage_agent;

\ir ../001_initial_schema.sql
\ir ../002_analyst_validation_review_metadata.sql
\ir ../003_review_queue_session.sql
\ir ../004_memory_validation_lifecycle.sql
\ir ../005_experiment_batch_runner.sql
\ir ../007_frozen_memory_snapshot.sql
\ir ../011_wf06_run_management.sql

CREATE OR REPLACE FUNCTION pg_temp.assert_true(p_condition boolean, p_message text)
RETURNS void
LANGUAGE plpgsql
AS $function$
BEGIN
    IF NOT COALESCE(p_condition, false) THEN
        RAISE EXCEPTION 'WF-06 run-management assertion failed: %', p_message;
    END IF;
END;
$function$;

SELECT public.resolve_experiment_run_v1(
    '{
      "action":"CREATE_BASELINE",
      "runName":"baseline-a",
      "modelName":"gpt-test",
      "modelVersion":"2026-09",
      "reasoningEffort":"medium",
      "textVerbosity":"low"
    }'::jsonb
) AS result \gset baseline_

SELECT pg_temp.assert_true((:'baseline_result'::jsonb)->>'created' = 'true', 'baseline must be created');
SELECT pg_temp.assert_true((:'baseline_result'::jsonb)->>'memoryEnabled' = 'false', 'baseline must disable memory');
SELECT pg_temp.assert_true((:'baseline_result'::jsonb)->>'requestedMemoryProtocol' = 'NONE', 'baseline protocol must be NONE');
SELECT pg_temp.assert_true((:'baseline_result'::jsonb)->>'modelName' = 'gpt-test', 'baseline model must be retained');

SELECT pg_temp.assert_true(
    EXISTS (
        SELECT 1
        FROM public.experiment_run_request request
        WHERE request.experiment_run_id = ((:'baseline_result'::jsonb)->>'experimentRunId')::bigint
          AND request.create_action = 'CREATE_BASELINE'
          AND request.source_experiment_run_id IS NULL
          AND request.memory_source_experiment_run_id IS NULL
    ),
    'baseline run-management provenance must be persisted'
);

SELECT public.resolve_experiment_run_v1(
    '{
      "action":"CREATE_BASELINE",
      "runName":"baseline-a",
      "modelName":"gpt-test",
      "modelVersion":"2026-09",
      "reasoningEffort":"medium",
      "textVerbosity":"low"
    }'::jsonb
) AS result \gset baseline_retry_

SELECT pg_temp.assert_true((:'baseline_retry_result'::jsonb)->>'created' = 'false', 'retry must reuse the baseline');
SELECT pg_temp.assert_true(
    ((:'baseline_retry_result'::jsonb)->>'experimentRunId')::bigint = ((:'baseline_result'::jsonb)->>'experimentRunId')::bigint,
    'retry must return the same run ID'
);

UPDATE public.experiment_run
SET status = 'COMPLETED', started_at = now(), completed_at = now()
WHERE experiment_run_id = ((:'baseline_result'::jsonb)->>'experimentRunId')::bigint;

SELECT public.resolve_experiment_run_v1(
    jsonb_build_object(
      'action', 'CREATE_ONLINE_ADAPTIVE',
      'runName', 'online-clone-a',
      'sourceExperimentRunId', ((:'baseline_result'::jsonb)->>'experimentRunId')::bigint
    )
) AS result \gset online_

SELECT pg_temp.assert_true((:'online_result'::jsonb)->>'created' = 'true', 'online clone must be created');
SELECT pg_temp.assert_true((:'online_result'::jsonb)->>'memoryEnabled' = 'true', 'online clone must enable memory');
SELECT pg_temp.assert_true((:'online_result'::jsonb)->>'requestedMemoryProtocol' = 'ONLINE_ADAPTIVE', 'online protocol must be ONLINE_ADAPTIVE');
SELECT pg_temp.assert_true((:'online_result'::jsonb)->>'modelName' = 'gpt-test', 'online clone must inherit model');
SELECT pg_temp.assert_true(
    (:'online_result'::jsonb)->'configuration' = (:'baseline_result'::jsonb)->'configuration',
    'online clone must inherit configuration'
);

INSERT INTO public.experiment_run_memory_definition (
    experiment_run_id,
    memory_protocol,
    memory_snapshot_fingerprint,
    memory_snapshot_count
) VALUES (
    ((:'online_result'::jsonb)->>'experimentRunId')::bigint,
    'ONLINE_ADAPTIVE',
    md5(''),
    0
);

UPDATE public.experiment_run
SET status = 'COMPLETED', started_at = now(), completed_at = now()
WHERE experiment_run_id = ((:'online_result'::jsonb)->>'experimentRunId')::bigint;

SELECT public.resolve_experiment_run_v1(
    jsonb_build_object(
      'action', 'CREATE_FROZEN_TREATMENT',
      'runName', 'frozen-treatment-a',
      'sourceExperimentRunId', ((:'baseline_result'::jsonb)->>'experimentRunId')::bigint,
      'memorySourceExperimentRunId', ((:'online_result'::jsonb)->>'experimentRunId')::bigint
    )
) AS result \gset frozen_

SELECT pg_temp.assert_true((:'frozen_result'::jsonb)->>'created' = 'true', 'frozen treatment must be created');
SELECT pg_temp.assert_true((:'frozen_result'::jsonb)->>'memoryEnabled' = 'true', 'frozen treatment must enable memory');
SELECT pg_temp.assert_true((:'frozen_result'::jsonb)->>'requestedMemoryProtocol' = 'FROZEN_PRIOR_PERIOD', 'frozen protocol must be FROZEN_PRIOR_PERIOD');
SELECT pg_temp.assert_true((:'frozen_result'::jsonb)->>'modelName' = 'gpt-test', 'frozen treatment must inherit model');

SELECT pg_temp.assert_true(
    EXISTS (
        SELECT 1
        FROM public.experiment_run_request request
        WHERE request.experiment_run_id = ((:'frozen_result'::jsonb)->>'experimentRunId')::bigint
          AND request.create_action = 'CREATE_FROZEN_TREATMENT'
          AND request.source_experiment_run_id = ((:'baseline_result'::jsonb)->>'experimentRunId')::bigint
          AND request.memory_source_experiment_run_id = ((:'online_result'::jsonb)->>'experimentRunId')::bigint
    ),
    'frozen run-management provenance must persist both source run IDs'
);

SELECT public.resolve_experiment_run_v1(
    jsonb_build_object(
      'action', 'RESUME',
      'experimentRunId', ((:'frozen_result'::jsonb)->>'experimentRunId')::bigint
    )
) AS result \gset resume_

SELECT pg_temp.assert_true((:'resume_result'::jsonb)->>'created' = 'false', 'resume must not create a run');
SELECT pg_temp.assert_true(
    ((:'resume_result'::jsonb)->>'experimentRunId')::bigint = ((:'frozen_result'::jsonb)->>'experimentRunId')::bigint,
    'resume must return the requested run ID'
);

DO $expect_failure$
BEGIN
    BEGIN
        PERFORM public.resolve_experiment_run_v1(
            '{"action":"CREATE_BASELINE","runName":"bad-baseline","modelName":""}'::jsonb
        );
        RAISE EXCEPTION 'Expected missing modelName failure';
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM = 'Expected missing modelName failure' THEN RAISE; END IF;
        IF position('modelname' IN lower(SQLERRM)) = 0 THEN
            RAISE EXCEPTION 'Unexpected missing-model error: %', SQLERRM;
        END IF;
    END;
END;
$expect_failure$;

SELECT pg_temp.assert_true(
    EXISTS (SELECT 1 FROM public.schema_migration WHERE version = 11),
    'migration 11 must be recorded'
);

RESET ROLE;
