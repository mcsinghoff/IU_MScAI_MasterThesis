\set ON_ERROR_STOP on

SET ROLE waf_triage_agent;

\ir ../001_initial_schema.sql
\ir ../002_analyst_validation_review_metadata.sql
\ir ../003_review_queue_session.sql
\ir ../004_memory_validation_lifecycle.sql
\ir ../005_experiment_batch_runner.sql
\ir ../007_frozen_memory_snapshot.sql
\ir ../008_idempotent_experiment_batch_finalization.sql

CREATE OR REPLACE FUNCTION pg_temp.assert_true(p_condition boolean, p_message text)
RETURNS void
LANGUAGE plpgsql
AS $function$
BEGIN
    IF NOT COALESCE(p_condition, false) THEN
        RAISE EXCEPTION 'WF-06 v3 assertion failed: %', p_message;
    END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION pg_temp.expect_wrong_owner_failure(
    p_experiment_run_id bigint,
    p_wrong_token uuid
)
RETURNS void
LANGUAGE plpgsql
AS $function$
BEGIN
    BEGIN
        PERFORM public.finish_experiment_batch(p_experiment_run_id, p_wrong_token);
        RAISE EXCEPTION 'Expected competing lease-owner finalization to fail';
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM = 'Expected competing lease-owner finalization to fail' THEN RAISE; END IF;
        IF position('owned by another execution' IN lower(SQLERRM)) = 0 THEN
            RAISE EXCEPTION 'Unexpected competing-owner error: %', SQLERRM;
        END IF;
    END;
END;
$function$;

INSERT INTO public.experiment_run (
    run_name,
    memory_enabled,
    model_provider,
    model_name,
    model_version,
    prompt_version,
    configuration,
    status
) VALUES (
    'WF06-LEASE-FINALIZE-TEST',
    false,
    'OpenAI',
    'gpt-5.6',
    'test',
    'waf-triage-v1',
    '{"reasoningEffort":"low","textVerbosity":"low"}'::jsonb,
    'RUNNING'
)
RETURNING experiment_run_id AS test_run_id
\gset

-- No lease exists: finalization must be idempotent and non-fatal.
SELECT public.finish_experiment_batch(
    :test_run_id,
    '11111111-1111-4111-8111-111111111111'::uuid
) AS missing_lease_result
\gset

SELECT pg_temp.assert_true(
    (:'missing_lease_result'::jsonb->>'leaseReleased')::boolean = false,
    'missing lease must report leaseReleased=false'
);
SELECT pg_temp.assert_true(
    (:'missing_lease_result'::jsonb->>'leaseAlreadyAbsent')::boolean = true,
    'missing lease must report leaseAlreadyAbsent=true'
);

-- A different existing token still represents a real competing owner and must fail.
INSERT INTO public.experiment_run_batch_lease (
    experiment_run_id,
    lease_token,
    acquired_at,
    expires_at
) VALUES (
    :test_run_id,
    '22222222-2222-4222-8222-222222222222'::uuid,
    now(),
    now() + interval '2 hours'
);

SELECT pg_temp.expect_wrong_owner_failure(
    :test_run_id,
    '33333333-3333-4333-8333-333333333333'::uuid
);

SELECT pg_temp.assert_true(
    EXISTS (
        SELECT 1
        FROM public.experiment_run_batch_lease
        WHERE experiment_run_id = :test_run_id
          AND lease_token = '22222222-2222-4222-8222-222222222222'::uuid
    ),
    'wrong-owner finalization must not remove the current lease'
);

-- The actual owner can finalize and release the lease.
SELECT public.finish_experiment_batch(
    :test_run_id,
    '22222222-2222-4222-8222-222222222222'::uuid
) AS owned_lease_result
\gset

SELECT pg_temp.assert_true(
    (:'owned_lease_result'::jsonb->>'leaseReleased')::boolean = true,
    'matching owner must release the lease'
);
SELECT pg_temp.assert_true(
    (:'owned_lease_result'::jsonb->>'leaseAlreadyAbsent')::boolean = false,
    'matching owner must report that the lease existed'
);
SELECT pg_temp.assert_true(
    NOT EXISTS (
        SELECT 1
        FROM public.experiment_run_batch_lease
        WHERE experiment_run_id = :test_run_id
    ),
    'matching owner finalization must delete the lease'
);

SELECT pg_temp.assert_true(
    EXISTS (
        SELECT 1
        FROM public.schema_migration
        WHERE version = 8
    ),
    'schema migration 8 must be recorded'
);

RESET ROLE;
