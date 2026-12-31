\set ON_ERROR_STOP on

SET ROLE waf_triage_agent;

\ir ../001_initial_schema.sql
\ir ../002_analyst_validation_review_metadata.sql
\ir ../003_review_queue_session.sql
\ir ../004_memory_validation_lifecycle.sql
\ir ../005_experiment_batch_runner.sql

CREATE OR REPLACE FUNCTION pg_temp.assert_true(
    p_condition boolean,
    p_message text
)
RETURNS void
LANGUAGE plpgsql
AS $function$
BEGIN
    IF NOT COALESCE(p_condition, false) THEN
        RAISE EXCEPTION 'WF-06 assertion failed: %', p_message;
    END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION pg_temp.expect_prepare_failure(
    p_run_id bigint,
    p_event_ids jsonb,
    p_source_run_id bigint,
    p_expected_message text
)
RETURNS void
LANGUAGE plpgsql
AS $function$
BEGIN
    BEGIN
        PERFORM public.prepare_experiment_batch(
            p_run_id,
            p_event_ids,
            p_source_run_id,
            25,
            7200
        );
        RAISE EXCEPTION 'Expected prepare_experiment_batch to fail';
    EXCEPTION
        WHEN OTHERS THEN
            IF SQLERRM = 'Expected prepare_experiment_batch to fail' THEN
                RAISE;
            END IF;
            IF position(lower(p_expected_message) IN lower(SQLERRM)) = 0 THEN
                RAISE EXCEPTION
                    'Unexpected prepare failure. Expected message containing %, got %',
                    p_expected_message,
                    SQLERRM;
            END IF;
    END;
END;
$function$;

CREATE OR REPLACE FUNCTION pg_temp.assert_context_is_frozen(p_context_version_id bigint)
RETURNS void
LANGUAGE plpgsql
AS $function$
BEGIN
    BEGIN
        UPDATE public.context_version
        SET content_markdown = '# Illicit mutation'
        WHERE context_version_id = p_context_version_id;
        RAISE EXCEPTION 'Expected frozen context mutation to fail';
    EXCEPTION
        WHEN OTHERS THEN
            IF SQLERRM = 'Expected frozen context mutation to fail' THEN
                RAISE;
            END IF;
            IF position('frozen' IN lower(SQLERRM)) = 0 THEN
                RAISE EXCEPTION 'Unexpected frozen-context error: %', SQLERRM;
            END IF;
    END;
END;
$function$;

CREATE OR REPLACE FUNCTION pg_temp.assert_event_is_frozen(p_event_id bigint)
RETURNS void
LANGUAGE plpgsql
AS $function$
BEGIN
    BEGIN
        UPDATE public.waf_event
        SET match_value = 'mutated'
        WHERE event_id = p_event_id;
        RAISE EXCEPTION 'Expected frozen event mutation to fail';
    EXCEPTION
        WHEN OTHERS THEN
            IF SQLERRM = 'Expected frozen event mutation to fail' THEN
                RAISE;
            END IF;
            IF position('frozen' IN lower(SQLERRM)) = 0 THEN
                RAISE EXCEPTION 'Unexpected frozen-event error: %', SQLERRM;
            END IF;
    END;
END;
$function$;

CREATE OR REPLACE FUNCTION pg_temp.assert_condition_is_frozen(p_run_id bigint)
RETURNS void
LANGUAGE plpgsql
AS $function$
BEGIN
    BEGIN
        UPDATE public.experiment_run
        SET configuration = '{"reasoningEffort":"high","textVerbosity":"low"}'::jsonb
        WHERE experiment_run_id = p_run_id;
        RAISE EXCEPTION 'Expected frozen condition mutation to fail';
    EXCEPTION
        WHEN OTHERS THEN
            IF SQLERRM = 'Expected frozen condition mutation to fail' THEN
                RAISE;
            END IF;
            IF position('immutable' IN lower(SQLERRM)) = 0 THEN
                RAISE EXCEPTION 'Unexpected frozen-condition error: %', SQLERRM;
            END IF;
    END;
END;
$function$;

INSERT INTO public.context_version (
    scope_type,
    scope_key,
    version,
    source_path,
    source_commit,
    content_hash,
    content_markdown,
    runtime_context,
    is_active
)
VALUES
    ('ORGANIZATION', 'ORG-TEST', 1, 'knowledge/organization/test.md', 'commit-v1', 'org-v1', '# Organization v1', '{"organization":"v1"}'::jsonb, true),
    ('APPLICATION', 'APP-TEST', 1, 'knowledge/applications/APP-TEST.md', 'commit-v1', 'app-v1', '# Application v1', '{"application":"v1"}'::jsonb, true),
    ('LISTENER', 'LISTENER-TEST', 1, 'knowledge/listeners/LISTENER-TEST.md', 'commit-v1', 'listener-v1', '# Listener v1', '{"listener":"v1"}'::jsonb, true);

SELECT context_version_id AS app_context_v1
FROM public.context_version
WHERE scope_type = 'APPLICATION'
  AND scope_key = 'APP-TEST'
  AND version = 1
\gset

INSERT INTO public.waf_event (
    source_event_id,
    event_time,
    application_key,
    listener_key,
    rule_id,
    rule_group,
    message,
    action,
    request_method,
    request_uri,
    match_variable,
    match_value
)
VALUES
    ('WF06-EVENT-3', '2026-01-01T00:03:00Z', 'APP-TEST', 'LISTENER-TEST', '942300', 'SQLI', 'SQLi 3', 'Matched', 'POST', '/three', 'ARGS:c', 'three'),
    ('WF06-EVENT-1', '2026-01-01T00:01:00Z', 'APP-TEST', 'LISTENER-TEST', '942100', 'SQLI', 'SQLi 1', 'Matched', 'POST', '/one', 'ARGS:a', 'one'),
    ('WF06-EVENT-2', '2026-01-01T00:02:00Z', 'APP-TEST', 'LISTENER-TEST', '942200', 'SQLI', 'SQLi 2', 'Matched', 'POST', '/two', 'ARGS:b', 'two'),
    ('WF06-OUTSIDE', '2026-01-01T00:04:00Z', 'APP-TEST', 'LISTENER-TEST', '942400', 'SQLI', 'SQLi outside', 'Matched', 'POST', '/outside', 'ARGS:d', 'outside');

SELECT event_id AS event_1
FROM public.waf_event
WHERE source_event_id = 'WF06-EVENT-1'
\gset
SELECT event_id AS event_2
FROM public.waf_event
WHERE source_event_id = 'WF06-EVENT-2'
\gset
SELECT event_id AS event_3
FROM public.waf_event
WHERE source_event_id = 'WF06-EVENT-3'
\gset
SELECT event_id AS outside_event
FROM public.waf_event
WHERE source_event_id = 'WF06-OUTSIDE'
\gset

INSERT INTO public.experiment_run (
    run_name,
    memory_enabled,
    model_provider,
    model_name,
    model_version,
    prompt_version,
    configuration,
    status
)
VALUES (
    'wf06-baseline',
    false,
    'OpenAI',
    'gpt-test',
    'test-version',
    'waf-triage-v1',
    '{"reasoningEffort":"low","textVerbosity":"low"}'::jsonb,
    'PLANNED'
)
RETURNING experiment_run_id AS baseline_run_id
\gset

SELECT public.prepare_experiment_batch(
    :baseline_run_id,
    jsonb_build_array(:event_3, :event_1, :event_2),
    NULL,
    2,
    7200
) AS prepared
\gset baseline_first_

SELECT pg_temp.assert_true(
    (:'baseline_first_prepared'::jsonb)->>'cohortAction' = 'CREATED',
    'baseline cohort must be created on first execution'
);
SELECT pg_temp.assert_true(
    ((:'baseline_first_prepared'::jsonb)->>'cohortSize')::integer = 3,
    'baseline cohort must contain three events'
);
SELECT pg_temp.assert_true(
    ((:'baseline_first_prepared'::jsonb)->>'contextCount')::integer = 3,
    'baseline must freeze organization, application, and listener context'
);
SELECT pg_temp.assert_true(
    ((:'baseline_first_prepared'::jsonb)->>'effectiveMaxEvents')::integer = 2,
    'stateless baseline must honor max_events=2'
);
SELECT pg_temp.assert_true(
    (:'baseline_first_prepared'::jsonb)->>'batchState' = 'READY',
    'new baseline cohort must be ready'
);
SELECT pg_temp.assert_true(
    NOT ((:'baseline_first_prepared'::jsonb)->>'batchDefinitionDrift')::boolean,
    'new baseline definition must not report drift'
);
SELECT pg_temp.assert_true(
    (SELECT event_id FROM public.experiment_run_event
     WHERE experiment_run_id = :baseline_run_id AND sequence_number = 1) = :event_1,
    'cohort sequence 1 must be the earliest event'
);
SELECT pg_temp.assert_true(
    (SELECT event_id FROM public.experiment_run_event
     WHERE experiment_run_id = :baseline_run_id AND sequence_number = 2) = :event_2,
    'cohort sequence 2 must be the second event'
);
SELECT pg_temp.assert_true(
    (SELECT event_id FROM public.experiment_run_event
     WHERE experiment_run_id = :baseline_run_id AND sequence_number = 3) = :event_3,
    'cohort sequence 3 must be the latest event'
);
SELECT pg_temp.assert_true(
    (SELECT context_version_id
     FROM public.experiment_run_context
     WHERE experiment_run_id = :baseline_run_id
       AND usage_role = 'APPLICATION'
       AND scope_key = 'APP-TEST') = :app_context_v1,
    'baseline application snapshot must use context v1'
);

UPDATE public.context_version
SET is_active = false
WHERE context_version_id = :app_context_v1;

INSERT INTO public.context_version (
    scope_type,
    scope_key,
    version,
    source_path,
    source_commit,
    content_hash,
    content_markdown,
    runtime_context,
    is_active
)
VALUES (
    'APPLICATION',
    'APP-TEST',
    2,
    'knowledge/applications/APP-TEST.md',
    'commit-v2',
    'app-v2',
    '# Application v2',
    '{"application":"v2"}'::jsonb,
    true
)
RETURNING context_version_id AS app_context_v2
\gset

SELECT pg_temp.assert_context_is_frozen(:app_context_v1);
SELECT pg_temp.assert_event_is_frozen(:event_1);
SELECT pg_temp.assert_condition_is_frozen(:baseline_run_id);

CREATE TEMP TABLE first_claim AS
SELECT *
FROM public.claim_experiment_batch_events(
    :baseline_run_id,
    ((:'baseline_first_prepared'::jsonb)->>'leaseToken')::uuid,
    2
);
SELECT pg_temp.assert_true(
    (SELECT COUNT(*) FROM first_claim) = 2,
    'baseline first claim must contain two events'
);
SELECT pg_temp.assert_true(
    (SELECT MIN(sequence_number) FROM first_claim) = 1
    AND (SELECT MAX(sequence_number) FROM first_claim) = 2,
    'baseline first claim must be chronological'
);

INSERT INTO public.triage_result (
    experiment_run_id,
    event_id,
    attempt_number,
    memory_enabled,
    classification,
    confidence,
    rationale,
    evidence,
    recommended_action,
    model_provider,
    model_name,
    model_version,
    prompt_version
)
SELECT
    experiment_run_id,
    event_id,
    1,
    false,
    'TRUE_POSITIVE',
    0.9,
    'Synthetic baseline result',
    '[]'::jsonb,
    'RETAIN_PROTECTION',
    'OpenAI',
    'gpt-test',
    'test-version',
    'waf-triage-v1'
FROM first_claim;

SELECT public.finish_experiment_batch(
    :baseline_run_id,
    ((:'baseline_first_prepared'::jsonb)->>'leaseToken')::uuid
) AS finished
\gset baseline_partial_
SELECT pg_temp.assert_true(
    (:'baseline_partial_finished'::jsonb)->>'batchState' = 'READY',
    'partial baseline run must remain ready'
);
SELECT pg_temp.assert_true(
    ((:'baseline_partial_finished'::jsonb)->>'completedCount')::integer = 2
    AND ((:'baseline_partial_finished'::jsonb)->>'pendingCount')::integer = 1,
    'partial baseline progress counts are wrong'
);
SELECT pg_temp.assert_true(
    ((:'baseline_partial_finished'::jsonb)->>'leaseReleased')::boolean,
    'partial baseline finalization must release its lease'
);

SELECT public.prepare_experiment_batch(
    :baseline_run_id,
    '[]'::jsonb,
    NULL,
    25,
    7200
) AS prepared
\gset baseline_second_

CREATE TEMP TABLE second_claim AS
SELECT *
FROM public.claim_experiment_batch_events(
    :baseline_run_id,
    ((:'baseline_second_prepared'::jsonb)->>'leaseToken')::uuid,
    25
);
SELECT pg_temp.assert_true(
    (SELECT COUNT(*) FROM second_claim) = 1
    AND (SELECT sequence_number FROM second_claim) = 3,
    'baseline resume must claim only the remaining event'
);

INSERT INTO public.triage_result (
    experiment_run_id,
    event_id,
    attempt_number,
    memory_enabled,
    classification,
    confidence,
    rationale,
    evidence,
    recommended_action,
    model_provider,
    model_name,
    model_version,
    prompt_version
)
SELECT
    experiment_run_id,
    event_id,
    1,
    false,
    'TRUE_POSITIVE',
    0.9,
    'Synthetic baseline result',
    '[]'::jsonb,
    'RETAIN_PROTECTION',
    'OpenAI',
    'gpt-test',
    'test-version',
    'waf-triage-v1'
FROM second_claim;

SELECT public.finish_experiment_batch(
    :baseline_run_id,
    ((:'baseline_second_prepared'::jsonb)->>'leaseToken')::uuid
) AS finished
\gset baseline_complete_
SELECT pg_temp.assert_true(
    (:'baseline_complete_finished'::jsonb)->>'batchState' = 'COMPLETED',
    'baseline must complete after all cohort events'
);
SELECT pg_temp.assert_true(
    (SELECT status FROM public.experiment_run WHERE experiment_run_id = :baseline_run_id) = 'COMPLETED',
    'baseline experiment_run status must be COMPLETED'
);

INSERT INTO public.experiment_run (
    run_name,
    memory_enabled,
    model_provider,
    model_name,
    model_version,
    prompt_version,
    configuration,
    status
)
VALUES (
    'wf06-mismatched-condition',
    true,
    'OpenAI',
    'different-model',
    'test-version',
    'waf-triage-v1',
    '{"reasoningEffort":"low","textVerbosity":"low"}'::jsonb,
    'PLANNED'
)
RETURNING experiment_run_id AS mismatch_run_id
\gset

SELECT pg_temp.expect_prepare_failure(
    :mismatch_run_id,
    '[]'::jsonb,
    :baseline_run_id,
    'identical non-memory model, prompt, and configuration fields'
);

INSERT INTO public.experiment_run (
    run_name,
    memory_enabled,
    model_provider,
    model_name,
    model_version,
    prompt_version,
    configuration,
    status
)
VALUES (
    'wf06-adaptive',
    true,
    'OpenAI',
    'gpt-test',
    'test-version',
    'waf-triage-v1',
    '{"reasoningEffort":"low","textVerbosity":"low"}'::jsonb,
    'PLANNED'
)
RETURNING experiment_run_id AS adaptive_run_id
\gset

SELECT public.prepare_experiment_batch(
    :adaptive_run_id,
    '[]'::jsonb,
    :baseline_run_id,
    100,
    7200
) AS prepared
\gset adaptive_first_

SELECT pg_temp.assert_true(
    (:'adaptive_first_prepared'::jsonb)->>'cohortAction' = 'CLONED',
    'adaptive cohort must clone the baseline cohort'
);
SELECT pg_temp.assert_true(
    (:'adaptive_first_prepared'::jsonb)->>'cohortFingerprint'
      = (:'baseline_complete_finished'::jsonb)->>'cohortFingerprint',
    'paired run cohort fingerprints must match'
);
SELECT pg_temp.assert_true(
    (:'adaptive_first_prepared'::jsonb)->>'contextFingerprint'
      = (:'baseline_complete_finished'::jsonb)->>'contextFingerprint',
    'paired run context fingerprints must match'
);
SELECT pg_temp.assert_true(
    (:'adaptive_first_prepared'::jsonb)->>'conditionFingerprint'
      = (:'baseline_complete_finished'::jsonb)->>'conditionFingerprint',
    'paired non-memory condition fingerprints must match'
);
SELECT pg_temp.assert_true(
    ((:'adaptive_first_prepared'::jsonb)->>'effectiveMaxEvents')::integer = 1,
    'memory-enabled runs must force effectiveMaxEvents=1'
);
SELECT pg_temp.assert_true(
    (SELECT context_version_id
     FROM public.experiment_run_context
     WHERE experiment_run_id = :adaptive_run_id
       AND usage_role = 'APPLICATION'
       AND scope_key = 'APP-TEST') = :app_context_v1,
    'adaptive clone must keep baseline context v1 even though v2 is now active'
);
SELECT pg_temp.assert_true(
    NOT EXISTS (
        SELECT 1
        FROM public.experiment_run_context
        WHERE experiment_run_id = :adaptive_run_id
          AND context_version_id = :app_context_v2
    ),
    'adaptive clone must not consume later active context v2'
);

CREATE TEMP TABLE adaptive_claim AS
SELECT *
FROM public.claim_experiment_batch_events(
    :adaptive_run_id,
    ((:'adaptive_first_prepared'::jsonb)->>'leaseToken')::uuid,
    100
);
SELECT pg_temp.assert_true(
    (SELECT COUNT(*) FROM adaptive_claim) = 1
    AND (SELECT sequence_number FROM adaptive_claim) = 1,
    'adaptive execution must dispatch exactly one earliest event'
);

SELECT public.prepare_experiment_batch(
    :adaptive_run_id,
    '[]'::jsonb,
    NULL,
    1,
    7200
) AS prepared
\gset adaptive_busy_
SELECT pg_temp.assert_true(
    (:'adaptive_busy_prepared'::jsonb)->>'batchState' = 'BUSY'
    AND NOT ((:'adaptive_busy_prepared'::jsonb)->>'leaseAcquired')::boolean,
    'concurrent WF-06 preparation must return BUSY'
);

INSERT INTO public.triage_result (
    experiment_run_id,
    event_id,
    attempt_number,
    memory_enabled,
    classification,
    confidence,
    rationale,
    evidence,
    recommended_action,
    model_provider,
    model_name,
    model_version,
    prompt_version
)
SELECT
    experiment_run_id,
    event_id,
    1,
    true,
    'NEEDS_MANUAL_REVIEW',
    0.6,
    'Synthetic adaptive result',
    '[]'::jsonb,
    'INVESTIGATE',
    'OpenAI',
    'gpt-test',
    'test-version',
    'waf-triage-v1'
FROM adaptive_claim
RETURNING triage_result_id AS adaptive_triage_id
\gset

SELECT public.finish_experiment_batch(
    :adaptive_run_id,
    ((:'adaptive_first_prepared'::jsonb)->>'leaseToken')::uuid
) AS finished
\gset adaptive_wait_feedback_
SELECT pg_temp.assert_true(
    (:'adaptive_wait_feedback_finished'::jsonb)->>'batchState' = 'AWAITING_FEEDBACK',
    'adaptive run must pause after inference until analyst feedback exists'
);

INSERT INTO public.analyst_validation (
    event_id,
    triage_result_id,
    analyst_key,
    validation_purpose,
    classification,
    comment,
    reusable_knowledge
)
SELECT
    tr.event_id,
    tr.triage_result_id,
    'analyst-test',
    'FEEDBACK',
    'NEEDS_MANUAL_REVIEW',
    'Synthetic reusable fact.',
    false
FROM public.triage_result tr
WHERE tr.triage_result_id = :adaptive_triage_id
RETURNING analyst_validation_id AS adaptive_validation_id
\gset

SELECT public.prepare_experiment_batch(
    :adaptive_run_id,
    '[]'::jsonb,
    NULL,
    25,
    7200
) AS prepared
\gset adaptive_unresolved_
SELECT pg_temp.assert_true(
    (:'adaptive_unresolved_prepared'::jsonb)->>'batchState' = 'AWAITING_DECISION',
    'NEEDS_MANUAL_REVIEW feedback must block adaptive progression'
);
SELECT public.finish_experiment_batch(
    :adaptive_run_id,
    ((:'adaptive_unresolved_prepared'::jsonb)->>'leaseToken')::uuid
);

UPDATE public.analyst_validation
SET classification = 'TRUE_POSITIVE',
    reusable_knowledge = true,
    comment = 'Synthetic reusable fact.',
    validated_at = now()
WHERE analyst_validation_id = :adaptive_validation_id;

SELECT public.prepare_experiment_batch(
    :adaptive_run_id,
    '[]'::jsonb,
    NULL,
    25,
    7200
) AS prepared
\gset adaptive_memory_
SELECT pg_temp.assert_true(
    (:'adaptive_memory_prepared'::jsonb)->>'batchState' = 'SYNC_MEMORY'
    AND ((:'adaptive_memory_prepared'::jsonb)->>'memoryValidationId')::bigint = :adaptive_validation_id,
    'reusable feedback without a first memory must request WF-04 synchronization'
);
SELECT public.finish_experiment_batch(
    :adaptive_run_id,
    ((:'adaptive_memory_prepared'::jsonb)->>'leaseToken')::uuid
);

INSERT INTO public.memory_item (
    application_key,
    listener_key,
    rule_id,
    endpoint_pattern,
    match_variable_pattern,
    fact,
    structured_memory,
    status,
    version,
    source_validation_id
)
SELECT
    we.application_key,
    we.listener_key,
    we.rule_id,
    we.request_uri,
    we.match_variable,
    av.comment,
    jsonb_build_object(
        'schemaVersion', 1,
        'normalization', 'DETERMINISTIC_EXACT_V1',
        'sourceValidationId', av.analyst_validation_id,
        'sourceEventId', av.event_id,
        'sourceTriageResultId', av.triage_result_id,
        'sourceAttemptNumber', 1,
        'analystClassification', av.classification,
        'initialClassification', tr.classification,
        'applicationKey', we.application_key,
        'listenerKey', we.listener_key,
        'ruleId', we.rule_id,
        'ruleFamily', NULL,
        'endpointPattern', we.request_uri,
        'matchVariablePattern', we.match_variable,
        'fact', av.comment
    ),
    'VALIDATED',
    1,
    av.analyst_validation_id
FROM public.analyst_validation av
JOIN public.triage_result tr
  ON tr.triage_result_id = av.triage_result_id
JOIN public.waf_event we
  ON we.event_id = av.event_id
WHERE av.analyst_validation_id = :adaptive_validation_id;

SELECT public.prepare_experiment_batch(
    :adaptive_run_id,
    '[]'::jsonb,
    NULL,
    25,
    7200
) AS prepared
\gset adaptive_ready_
SELECT pg_temp.assert_true(
    (:'adaptive_ready_prepared'::jsonb)->>'batchState' = 'READY',
    'adaptive run must become READY after memory synchronization'
);

CREATE TEMP TABLE adaptive_second_claim AS
SELECT *
FROM public.claim_experiment_batch_events(
    :adaptive_run_id,
    ((:'adaptive_ready_prepared'::jsonb)->>'leaseToken')::uuid,
    25
);
SELECT pg_temp.assert_true(
    (SELECT COUNT(*) FROM adaptive_second_claim) = 1
    AND (SELECT sequence_number FROM adaptive_second_claim) = 2,
    'adaptive run must progress to exactly the next cohort event'
);
SELECT public.finish_experiment_batch(
    :adaptive_run_id,
    ((:'adaptive_ready_prepared'::jsonb)->>'leaseToken')::uuid
);

SELECT pg_temp.expect_prepare_failure(
    :baseline_run_id,
    jsonb_build_array(:event_1, :event_2, :outside_event),
    NULL,
    'does not match the immutable existing cohort'
);

SELECT pg_temp.assert_true(
    EXISTS (
        SELECT 1 FROM public.schema_migration WHERE version = 5
    ),
    'schema migration 5 must be recorded'
);
SELECT pg_temp.assert_true(
    has_table_privilege('thesis_ai_reader', 'public.experiment_run_event', 'SELECT'),
    'read-only diagnostics role must read experiment_run_event'
);
SELECT pg_temp.assert_true(
    has_table_privilege('thesis_ai_reader', 'public.experiment_run_context', 'SELECT'),
    'read-only diagnostics role must read experiment_run_context'
);
SELECT pg_temp.assert_true(
    has_table_privilege('thesis_ai_reader', 'public.experiment_run_batch_definition', 'SELECT'),
    'read-only diagnostics role must read batch definitions'
);
SELECT pg_temp.assert_true(
    NOT has_table_privilege('thesis_ai_reader', 'public.experiment_run_batch_lease', 'SELECT'),
    'read-only diagnostics role must not read operational lease tokens'
);

RESET ROLE;

\echo 'Migration 005 WF-06 experiment batch integration test passed.'
