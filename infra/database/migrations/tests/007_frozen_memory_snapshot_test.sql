\set ON_ERROR_STOP on

SET ROLE waf_triage_agent;

\ir ../001_initial_schema.sql
\ir ../002_analyst_validation_review_metadata.sql
\ir ../003_review_queue_session.sql
\ir ../004_memory_validation_lifecycle.sql
\ir ../005_experiment_batch_runner.sql
\ir ../007_frozen_memory_snapshot.sql

CREATE OR REPLACE FUNCTION pg_temp.assert_true(p_condition boolean, p_message text)
RETURNS void
LANGUAGE plpgsql
AS $function$
BEGIN
    IF NOT COALESCE(p_condition, false) THEN
        RAISE EXCEPTION 'WF-06 v2 assertion failed: %', p_message;
    END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION pg_temp.assert_memory_content_frozen(p_memory_id bigint)
RETURNS void
LANGUAGE plpgsql
AS $function$
BEGIN
    BEGIN
        UPDATE public.memory_item
        SET fact = fact || ' illicit mutation'
        WHERE memory_id = p_memory_id;
        RAISE EXCEPTION 'Expected frozen memory mutation to fail';
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM = 'Expected frozen memory mutation to fail' THEN RAISE; END IF;
        IF position('frozen' IN lower(SQLERRM)) = 0 THEN
            RAISE EXCEPTION 'Unexpected frozen-memory error: %', SQLERRM;
        END IF;
    END;
END;
$function$;

CREATE OR REPLACE FUNCTION pg_temp.expect_temporal_failure(
    p_treatment_run_id bigint,
    p_baseline_run_id bigint,
    p_memory_source_run_id bigint
)
RETURNS void
LANGUAGE plpgsql
AS $function$
BEGIN
    BEGIN
        PERFORM public.prepare_experiment_batch_v2(
            p_treatment_run_id,
            '[]'::jsonb,
            p_baseline_run_id,
            25,
            'FROZEN_PRIOR_PERIOD',
            p_memory_source_run_id,
            NULL,
            NULL,
            '[]'::jsonb,
            '[]'::jsonb,
            7200
        );
        RAISE EXCEPTION 'Expected temporal leakage guard to fail';
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM = 'Expected temporal leakage guard to fail' THEN RAISE; END IF;
        IF position('must end before' IN lower(SQLERRM)) = 0 THEN
            RAISE EXCEPTION 'Unexpected temporal guard error: %', SQLERRM;
        END IF;
    END;
END;
$function$;

INSERT INTO public.context_version (
    scope_type, scope_key, version, source_path, source_commit,
    content_hash, content_markdown, runtime_context, is_active
) VALUES
    ('ORGANIZATION', 'ORG-TEST', 1, 'org.md', 'c1', 'org1', '# Org', '{}'::jsonb, true),
    ('APPLICATION', 'APP-TEST', 1, 'app.md', 'c1', 'app1', '# App', '{}'::jsonb, true),
    ('APPLICATION', 'APP-OTHER', 1, 'other.md', 'c1', 'other1', '# Other', '{}'::jsonb, true),
    ('LISTENER', 'LISTENER-TEST', 1, 'listener.md', 'c1', 'listener1', '# Listener', '{}'::jsonb, true);

INSERT INTO public.waf_event (
    source_event_id, event_time, application_key, listener_key, rule_id,
    rule_group, message, action, request_method, request_uri,
    match_variable, match_value
) VALUES
    ('ADAPT-1', '2026-04-02T00:00:00Z', 'APP-TEST', 'LISTENER-TEST', '942100', 'SQLI', 'adapt1', 'Matched', 'POST', '/api', 'ARGS:a', 'one'),
    ('ADAPT-2', '2026-04-20T00:00:00Z', 'APP-TEST', 'LISTENER-TEST', '942100', 'SQLI', 'adapt2', 'Matched', 'POST', '/api', 'ARGS:a', 'two'),
    ('HOLDOUT-1', '2026-05-02T00:00:00Z', 'APP-TEST', 'LISTENER-TEST', '942100', 'SQLI', 'holdout1', 'Matched', 'POST', '/api', 'ARGS:a', 'three'),
    ('HOLDOUT-2', '2026-06-02T00:00:00Z', 'APP-TEST', 'LISTENER-TEST', '942100', 'SQLI', 'holdout2', 'Matched', 'POST', '/api', 'ARGS:a', 'four'),
    ('HOLDOUT-OTHER', '2026-05-15T00:00:00Z', 'APP-OTHER', 'LISTENER-TEST', '942100', 'SQLI', 'other', 'Matched', 'POST', '/api', 'ARGS:a', 'other');

INSERT INTO public.experiment_run (
    run_name, memory_enabled, model_provider, model_name, model_version,
    prompt_version, configuration, status
) VALUES (
    'month1-adaptation', true, 'OpenAI', 'gpt-test', 'v1', 'prompt-v1',
    '{"reasoningEffort":"low"}'::jsonb, 'PLANNED'
) RETURNING experiment_run_id AS adaptation_run_id \gset

SELECT public.prepare_experiment_batch_v2(
    :adaptation_run_id, '[]'::jsonb, NULL, 25, 'ONLINE_ADAPTIVE', NULL,
    '2026-04-01T00:00:00Z', '2026-05-01T00:00:00Z',
    '["APP-TEST"]'::jsonb, '[]'::jsonb, 7200
) AS prepared \gset adaptation_

SELECT pg_temp.assert_true(
    (:'adaptation_prepared'::jsonb)->>'memoryProtocol' = 'ONLINE_ADAPTIVE',
    'adaptation protocol must be ONLINE_ADAPTIVE'
);
SELECT pg_temp.assert_true(
    ((:'adaptation_prepared'::jsonb)->>'cohortSize')::integer = 2,
    'adaptation date range must contain two events'
);
SELECT pg_temp.assert_true(
    ((:'adaptation_prepared'::jsonb)->>'effectiveMaxEvents')::integer = 1,
    'online adaptation must force one event per claim'
);

INSERT INTO public.triage_result (
    experiment_run_id, event_id, attempt_number, memory_enabled,
    classification, confidence, rationale, evidence, recommended_action,
    model_provider, model_name, model_version, prompt_version
)
SELECT :adaptation_run_id, cohort.event_id, 1, true,
       'TRUE_POSITIVE', 0.9, 'adaptation', '[]'::jsonb, 'RETAIN_PROTECTION',
       'OpenAI', 'gpt-test', 'v1', 'prompt-v1'
FROM public.experiment_run_event cohort
WHERE cohort.experiment_run_id = :adaptation_run_id;

INSERT INTO public.analyst_validation (
    event_id, triage_result_id, analyst_key, validation_purpose,
    classification, comment, reusable_knowledge, validated_at
)
SELECT result.event_id, result.triage_result_id, 'expert-1', 'FEEDBACK',
       'TRUE_POSITIVE',
       CASE WHEN cohort.sequence_number = 1 THEN 'Reusable prior-period fact.' ELSE 'No reusable fact.' END,
       cohort.sequence_number = 1,
       now()
FROM public.triage_result result
JOIN public.experiment_run_event cohort
  ON cohort.experiment_run_id = result.experiment_run_id
 AND cohort.event_id = result.event_id
WHERE result.experiment_run_id = :adaptation_run_id;

INSERT INTO public.memory_item (
    application_key, listener_key, rule_id, endpoint_pattern,
    match_variable_pattern, fact, structured_memory, status, version,
    source_validation_id
)
SELECT event.application_key, event.listener_key, event.rule_id, event.request_uri,
       event.match_variable, validation.comment,
       jsonb_build_object('fact', validation.comment, 'sourceEventId', validation.event_id, 'analystClassification', validation.classification),
       'VALIDATED', 1, validation.analyst_validation_id
FROM public.analyst_validation validation
JOIN public.triage_result result ON result.triage_result_id = validation.triage_result_id
JOIN public.waf_event event ON event.event_id = validation.event_id
WHERE result.experiment_run_id = :adaptation_run_id
  AND validation.reusable_knowledge = true
RETURNING memory_id AS reusable_memory_id \gset

SELECT public.finish_experiment_batch(
    :adaptation_run_id,
    ((:'adaptation_prepared'::jsonb)->>'leaseToken')::uuid
) AS finished \gset adaptation_finished_
SELECT pg_temp.assert_true(
    (:'adaptation_finished_finished'::jsonb)->>'batchState' = 'COMPLETED',
    'adaptation run must complete after all feedback/memory exists'
);

INSERT INTO public.experiment_run (
    run_name, memory_enabled, model_provider, model_name, model_version,
    prompt_version, configuration, status
) VALUES (
    'holdout-baseline', false, 'OpenAI', 'gpt-test', 'v1', 'prompt-v1',
    '{"reasoningEffort":"low"}'::jsonb, 'PLANNED'
) RETURNING experiment_run_id AS baseline_run_id \gset

SELECT public.prepare_experiment_batch_v2(
    :baseline_run_id, '[]'::jsonb, NULL, 100, 'NONE', NULL,
    '2026-05-01T00:00:00Z', '2026-07-01T00:00:00Z',
    '["APP-TEST"]'::jsonb, '[]'::jsonb, 7200
) AS prepared \gset baseline_
SELECT pg_temp.assert_true(
    ((:'baseline_prepared'::jsonb)->>'cohortSize')::integer = 2,
    'holdout filter must exclude APP-OTHER'
);
SELECT pg_temp.assert_true(
    (:'baseline_prepared'::jsonb)->>'cohortSelectionMethod' = 'DATE_RANGE',
    'baseline selection must be recorded as DATE_RANGE'
);

INSERT INTO public.triage_result (
    experiment_run_id, event_id, attempt_number, memory_enabled,
    classification, confidence, rationale, evidence, recommended_action,
    model_provider, model_name, model_version, prompt_version
)
SELECT :baseline_run_id, cohort.event_id, 1, false,
       'TRUE_POSITIVE', 0.9, 'baseline', '[]'::jsonb, 'RETAIN_PROTECTION',
       'OpenAI', 'gpt-test', 'v1', 'prompt-v1'
FROM public.experiment_run_event cohort
WHERE cohort.experiment_run_id = :baseline_run_id;

SELECT public.finish_experiment_batch(
    :baseline_run_id,
    ((:'baseline_prepared'::jsonb)->>'leaseToken')::uuid
) AS finished \gset baseline_finished_
SELECT pg_temp.assert_true(
    (:'baseline_finished_finished'::jsonb)->>'batchState' = 'COMPLETED',
    'holdout baseline must complete'
);

INSERT INTO public.experiment_run (
    run_name, memory_enabled, model_provider, model_name, model_version,
    prompt_version, configuration, status
) VALUES (
    'holdout-frozen-treatment', true, 'OpenAI', 'gpt-test', 'v1', 'prompt-v1',
    '{"reasoningEffort":"low"}'::jsonb, 'PLANNED'
) RETURNING experiment_run_id AS treatment_run_id \gset

SELECT public.prepare_experiment_batch_v2(
    :treatment_run_id, '[]'::jsonb, :baseline_run_id, 100,
    'FROZEN_PRIOR_PERIOD', :adaptation_run_id,
    NULL, NULL, '[]'::jsonb, '[]'::jsonb, 7200
) AS prepared \gset treatment_

SELECT pg_temp.assert_true(
    (:'treatment_prepared'::jsonb)->>'memoryProtocol' = 'FROZEN_PRIOR_PERIOD',
    'treatment must use FROZEN_PRIOR_PERIOD'
);
SELECT pg_temp.assert_true(
    ((:'treatment_prepared'::jsonb)->>'memorySnapshotCount')::integer = 1,
    'treatment snapshot must contain exactly one reusable Month-1 memory'
);
SELECT pg_temp.assert_true(
    ((:'treatment_prepared'::jsonb)->>'effectiveMaxEvents')::integer = 100,
    'frozen treatment must not be forced to one event'
);
SELECT pg_temp.assert_true(
    (:'treatment_prepared'::jsonb)->>'cohortFingerprint'
      = (:'baseline_finished_finished'::jsonb)->>'cohortFingerprint',
    'baseline and frozen treatment cohort fingerprints must match'
);
SELECT pg_temp.assert_true(
    (:'treatment_prepared'::jsonb)->>'contextFingerprint'
      = (:'baseline_finished_finished'::jsonb)->>'contextFingerprint',
    'baseline and frozen treatment context fingerprints must match'
);
SELECT pg_temp.assert_true(
    EXISTS (
        SELECT 1 FROM public.experiment_run_memory_snapshot snapshot
        WHERE snapshot.experiment_run_id = :treatment_run_id
          AND snapshot.memory_id = :reusable_memory_id
    ),
    'frozen treatment must snapshot the exact prior memory ID'
);

CREATE TEMP TABLE frozen_claim AS
SELECT * FROM public.claim_experiment_batch_events(
    :treatment_run_id,
    ((:'treatment_prepared'::jsonb)->>'leaseToken')::uuid,
    100
);
SELECT pg_temp.assert_true(
    (SELECT COUNT(*) FROM frozen_claim) = 2,
    'frozen treatment must claim both held-out events in one bounded claim'
);

INSERT INTO public.triage_result (
    experiment_run_id, event_id, attempt_number, memory_enabled,
    classification, confidence, rationale, evidence, recommended_action,
    model_provider, model_name, model_version, prompt_version
)
SELECT :treatment_run_id, claim.event_id, 1, true,
       'TRUE_POSITIVE', 0.9, 'treatment', '[]'::jsonb, 'RETAIN_PROTECTION',
       'OpenAI', 'gpt-test', 'v1', 'prompt-v1'
FROM frozen_claim claim;

SELECT public.finish_experiment_batch(
    :treatment_run_id,
    ((:'treatment_prepared'::jsonb)->>'leaseToken')::uuid
) AS finished \gset treatment_finished_
SELECT pg_temp.assert_true(
    (:'treatment_finished_finished'::jsonb)->>'batchState' = 'COMPLETED',
    'frozen treatment must complete without held-out FEEDBACK validations'
);

SELECT pg_temp.assert_memory_content_frozen(:reusable_memory_id);

-- An overlapping test period must be rejected for a frozen treatment.
INSERT INTO public.experiment_run (
    run_name, memory_enabled, model_provider, model_name, model_version,
    prompt_version, configuration, status
) VALUES (
    'overlap-baseline', false, 'OpenAI', 'gpt-test', 'v1', 'prompt-v1',
    '{"reasoningEffort":"low"}'::jsonb, 'PLANNED'
) RETURNING experiment_run_id AS overlap_baseline_id \gset

SELECT public.prepare_experiment_batch_v2(
    :overlap_baseline_id, '[]'::jsonb, NULL, 25, 'NONE', NULL,
    '2026-04-15T00:00:00Z', '2026-05-01T00:00:00Z',
    '["APP-TEST"]'::jsonb, '[]'::jsonb, 7200
) AS prepared \gset overlap_
INSERT INTO public.triage_result (
    experiment_run_id, event_id, attempt_number, memory_enabled,
    classification, confidence, rationale, evidence, recommended_action,
    model_provider, model_name, model_version, prompt_version
)
SELECT :overlap_baseline_id, cohort.event_id, 1, false,
       'TRUE_POSITIVE', 0.9, 'overlap', '[]'::jsonb, 'RETAIN_PROTECTION',
       'OpenAI', 'gpt-test', 'v1', 'prompt-v1'
FROM public.experiment_run_event cohort
WHERE cohort.experiment_run_id = :overlap_baseline_id;
SELECT public.finish_experiment_batch(
    :overlap_baseline_id,
    ((:'overlap_prepared'::jsonb)->>'leaseToken')::uuid
);

INSERT INTO public.experiment_run (
    run_name, memory_enabled, model_provider, model_name, model_version,
    prompt_version, configuration, status
) VALUES (
    'overlap-treatment', true, 'OpenAI', 'gpt-test', 'v1', 'prompt-v1',
    '{"reasoningEffort":"low"}'::jsonb, 'PLANNED'
) RETURNING experiment_run_id AS overlap_treatment_id \gset
SELECT pg_temp.expect_temporal_failure(
    :overlap_treatment_id,
    :overlap_baseline_id,
    :adaptation_run_id
);

SELECT pg_temp.assert_true(
    EXISTS (SELECT 1 FROM public.schema_migration WHERE version = 7),
    'schema migration 7 must be recorded'
);
SELECT pg_temp.assert_true(
    has_table_privilege('thesis_ai_reader', 'public.experiment_run_memory_definition', 'SELECT'),
    'reader must inspect memory definition provenance'
);
SELECT pg_temp.assert_true(
    has_table_privilege('thesis_ai_reader', 'public.experiment_run_memory_snapshot', 'SELECT'),
    'reader must inspect frozen memory membership'
);
SELECT pg_temp.assert_true(
    has_table_privilege('thesis_ai_reader', 'public.experiment_run_cohort_selection', 'SELECT'),
    'reader must inspect temporal cohort selection metadata'
);

RESET ROLE;
\echo 'Migration 007 WF-06 frozen-memory integration test passed.'
