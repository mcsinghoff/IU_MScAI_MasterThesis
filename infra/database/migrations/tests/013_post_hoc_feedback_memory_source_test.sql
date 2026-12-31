\set ON_ERROR_STOP on

SET ROLE waf_triage_agent;

\ir ../001_initial_schema.sql
\ir ../002_analyst_validation_review_metadata.sql
\ir ../003_review_queue_session.sql
\ir ../004_memory_validation_lifecycle.sql
\ir ../005_experiment_batch_runner.sql
\ir ../006_paired_evaluation.sql
\ir ../007_frozen_memory_snapshot.sql
\ir ../008_idempotent_experiment_batch_finalization.sql
\ir ../009_wf07_protocol_provenance.sql
\ir ../010_wf07_release_integrity.sql
\ir ../011_wf06_run_management.sql
\ir ../012_path_v2_retrieval_methods.sql
\ir ../013_post_hoc_feedback_memory_source.sql

CREATE OR REPLACE FUNCTION pg_temp.assert_true(p_condition boolean, p_message text)
RETURNS void
LANGUAGE plpgsql
AS $function$
BEGIN
    IF NOT COALESCE(p_condition, false) THEN
        RAISE EXCEPTION 'Migration 013 assertion failed: %', p_message;
    END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION pg_temp.expect_posthoc_timing_failure(
    p_source_experiment_run_id bigint
)
RETURNS void
LANGUAGE plpgsql
AS $function$
BEGIN
    BEGIN
        PERFORM public.resolve_memory_source_mode_v1(p_source_experiment_run_id);
        RAISE EXCEPTION 'Expected post-hoc timing validation to fail';
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM = 'Expected post-hoc timing validation to fail' THEN
            RAISE;
        END IF;
        IF position('before run completion' IN lower(SQLERRM)) = 0 THEN
            RAISE EXCEPTION 'Unexpected post-hoc timing error: %', SQLERRM;
        END IF;
    END;
END;
$function$;

INSERT INTO public.context_version (
    scope_type, scope_key, version, source_path, source_commit,
    content_hash, content_markdown, runtime_context, is_active
) VALUES
    ('ORGANIZATION', 'ORG-013', 1, 'org-013.md', 'c13', 'org013', '# Org', '{}'::jsonb, true),
    ('APPLICATION', 'APP-013', 1, 'app-013.md', 'c13', 'app013', '# App', '{}'::jsonb, true),
    ('LISTENER', 'LISTENER-013', 1, 'listener-013.md', 'c13', 'listener013', '# Listener', '{}'::jsonb, true);

INSERT INTO public.waf_event (
    source_event_id, event_time, application_key, listener_key, rule_id,
    rule_group, message, action, request_method, request_uri,
    match_variable, match_value
) VALUES (
    'POSTHOC-SOURCE-013', '2026-06-15T00:00:00Z', 'APP-013', 'LISTENER-013',
    '942130', 'SQLI', 'source', 'Matched', 'GET', '/source', 'ARGS', 'source'
) RETURNING event_id AS source_event_id \gset

INSERT INTO public.waf_event (
    source_event_id, event_time, application_key, listener_key, rule_id,
    rule_group, message, action, request_method, request_uri,
    match_variable, match_value
) VALUES (
    'POSTHOC-HOLDOUT-013', '2026-07-15T00:00:00Z', 'APP-013', 'LISTENER-013',
    '942130', 'SQLI', 'holdout', 'Matched', 'GET', '/holdout', 'ARGS', 'holdout'
) RETURNING event_id AS holdout_event_id \gset

SELECT public.resolve_experiment_run_v1(
    '{
      "action":"CREATE_BASELINE",
      "runName":"posthoc-source-013",
      "modelName":"gpt-test",
      "modelVersion":"2026-09",
      "reasoningEffort":"medium",
      "textVerbosity":"medium"
    }'::jsonb
) AS result \gset source_run_

SELECT public.prepare_experiment_batch_v2(
    ((:'source_run_result'::jsonb)->>'experimentRunId')::bigint,
    jsonb_build_array(:source_event_id),
    NULL,
    25,
    'NONE',
    NULL,
    NULL,
    NULL,
    '[]'::jsonb,
    '[]'::jsonb,
    7200
) AS prepared \gset source_batch_

INSERT INTO public.triage_result (
    experiment_run_id, event_id, attempt_number, memory_enabled,
    classification, confidence, rationale, evidence, recommended_action,
    model_provider, model_name, model_version, prompt_version
) VALUES (
    ((:'source_run_result'::jsonb)->>'experimentRunId')::bigint,
    :source_event_id,
    1,
    false,
    'FALSE_POSITIVE',
    0.9,
    'source initial prediction',
    '[]'::jsonb,
    'INVESTIGATE',
    'OpenAI',
    'gpt-test',
    '2026-09',
    'waf-triage-v1'
) RETURNING triage_result_id AS source_triage_result_id \gset

SELECT public.finish_experiment_batch(
    ((:'source_run_result'::jsonb)->>'experimentRunId')::bigint,
    ((:'source_batch_prepared'::jsonb)->>'leaseToken')::uuid
) AS finished \gset source_finished_

SELECT pg_temp.assert_true(
    (:'source_finished_finished'::jsonb)->>'batchState' = 'COMPLETED',
    'post-hoc source run must complete before feedback is written'
);

INSERT INTO public.analyst_validation (
    event_id, triage_result_id, analyst_key, validation_purpose,
    classification, comment, reusable_knowledge, validated_at
) VALUES (
    :source_event_id,
    :source_triage_result_id,
    'expert-posthoc-013',
    'FEEDBACK',
    'FALSE_POSITIVE',
    'Reusable post-hoc fact for migration 013.',
    true,
    clock_timestamp()
) RETURNING analyst_validation_id AS source_validation_id \gset

INSERT INTO public.memory_item (
    application_key, listener_key, rule_id, endpoint_pattern,
    match_variable_pattern, fact, structured_memory, status, version,
    source_validation_id
) VALUES (
    'APP-013',
    'LISTENER-013',
    '942130',
    '/source',
    'ARGS',
    'Reusable post-hoc fact for migration 013.',
    jsonb_build_object(
        'schemaVersion', 1,
        'normalization', 'DETERMINISTIC_PATH_V2',
        'sourceEventId', :source_event_id,
        'sourceValidationId', :source_validation_id,
        'fact', 'Reusable post-hoc fact for migration 013.'
    ),
    'VALIDATED',
    1,
    :source_validation_id
) RETURNING memory_id AS source_memory_id \gset

SELECT public.resolve_memory_source_mode_v1(
    ((:'source_run_result'::jsonb)->>'experimentRunId')::bigint
) AS source_mode \gset

SELECT pg_temp.assert_true(
    :'source_mode' = 'POST_HOC_FEEDBACK',
    'completed stateless source with later reusable feedback must resolve as POST_HOC_FEEDBACK'
);

SELECT pg_temp.assert_true(
    EXISTS (
        SELECT 1
        FROM public.experiment_run run
        JOIN public.experiment_run_memory_definition definition
          ON definition.experiment_run_id = run.experiment_run_id
        WHERE run.experiment_run_id = ((:'source_run_result'::jsonb)->>'experimentRunId')::bigint
          AND run.memory_enabled = false
          AND definition.memory_protocol = 'NONE'
    ),
    'post-hoc source must remain truthfully memory-disabled with protocol NONE'
);

SELECT public.resolve_experiment_run_v1(
    '{
      "action":"CREATE_BASELINE",
      "runName":"holdout-baseline-013",
      "modelName":"gpt-test",
      "modelVersion":"2026-09",
      "reasoningEffort":"medium",
      "textVerbosity":"medium"
    }'::jsonb
) AS result \gset baseline_run_

SELECT public.prepare_experiment_batch_v2(
    ((:'baseline_run_result'::jsonb)->>'experimentRunId')::bigint,
    jsonb_build_array(:holdout_event_id),
    NULL,
    25,
    'NONE',
    NULL,
    NULL,
    NULL,
    '[]'::jsonb,
    '[]'::jsonb,
    7200
) AS prepared \gset baseline_batch_

INSERT INTO public.triage_result (
    experiment_run_id, event_id, attempt_number, memory_enabled,
    classification, confidence, rationale, evidence, recommended_action,
    model_provider, model_name, model_version, prompt_version
) VALUES (
    ((:'baseline_run_result'::jsonb)->>'experimentRunId')::bigint,
    :holdout_event_id,
    1,
    false,
    'TRUE_POSITIVE',
    0.9,
    'baseline prediction',
    '[]'::jsonb,
    'RETAIN_PROTECTION',
    'OpenAI',
    'gpt-test',
    '2026-09',
    'waf-triage-v1'
);

SELECT public.finish_experiment_batch(
    ((:'baseline_run_result'::jsonb)->>'experimentRunId')::bigint,
    ((:'baseline_batch_prepared'::jsonb)->>'leaseToken')::uuid
) AS finished \gset baseline_finished_

SELECT pg_temp.assert_true(
    (:'baseline_finished_finished'::jsonb)->>'batchState' = 'COMPLETED',
    'held-out baseline must be completed before cloning'
);

SELECT public.resolve_experiment_run_v1(
    jsonb_build_object(
        'action', 'CREATE_FROZEN_TREATMENT',
        'runName', 'holdout-treatment-posthoc-013',
        'sourceExperimentRunId', ((:'baseline_run_result'::jsonb)->>'experimentRunId')::bigint,
        'memorySourceExperimentRunId', ((:'source_run_result'::jsonb)->>'experimentRunId')::bigint
    )
) AS result \gset treatment_run_

SELECT pg_temp.assert_true(
    (:'treatment_run_result'::jsonb)->>'created' = 'true',
    'frozen treatment must be created from a post-hoc memory source'
);
SELECT pg_temp.assert_true(
    (:'treatment_run_result'::jsonb)->>'memorySourceMode' = 'POST_HOC_FEEDBACK',
    'run-management result must expose POST_HOC_FEEDBACK source mode'
);
SELECT pg_temp.assert_true(
    (:'treatment_run_result'::jsonb)->>'modelName' = 'gpt-test',
    'frozen treatment must inherit the held-out baseline model'
);
SELECT pg_temp.assert_true(
    (:'treatment_run_result'::jsonb)->'configuration'
      = (:'baseline_run_result'::jsonb)->'configuration',
    'frozen treatment must inherit the held-out baseline inference configuration'
);

SELECT public.prepare_experiment_batch_v2(
    ((:'treatment_run_result'::jsonb)->>'experimentRunId')::bigint,
    '[]'::jsonb,
    ((:'baseline_run_result'::jsonb)->>'experimentRunId')::bigint,
    100,
    'FROZEN_PRIOR_PERIOD',
    ((:'source_run_result'::jsonb)->>'experimentRunId')::bigint,
    NULL,
    NULL,
    '[]'::jsonb,
    '[]'::jsonb,
    7200
) AS prepared \gset treatment_batch_

SELECT pg_temp.assert_true(
    (:'treatment_batch_prepared'::jsonb)->>'memorySourceMode' = 'POST_HOC_FEEDBACK',
    'batch preparation must expose POST_HOC_FEEDBACK source mode'
);
SELECT pg_temp.assert_true(
    ((:'treatment_batch_prepared'::jsonb)->>'memorySnapshotCount')::integer = 1,
    'frozen treatment must snapshot the one validated reusable memory'
);
SELECT pg_temp.assert_true(
    (:'treatment_batch_prepared'::jsonb)->>'cohortFingerprint'
      = (:'baseline_finished_finished'::jsonb)->>'cohortFingerprint',
    'frozen treatment must clone the exact held-out baseline cohort'
);
SELECT pg_temp.assert_true(
    EXISTS (
        SELECT 1
        FROM public.experiment_run_memory_definition definition
        WHERE definition.experiment_run_id = ((:'treatment_run_result'::jsonb)->>'experimentRunId')::bigint
          AND definition.memory_protocol = 'FROZEN_PRIOR_PERIOD'
          AND definition.memory_source_experiment_run_id = ((:'source_run_result'::jsonb)->>'experimentRunId')::bigint
          AND definition.memory_source_mode = 'POST_HOC_FEEDBACK'
          AND definition.memory_snapshot_count = 1
    ),
    'frozen treatment definition must persist source mode and snapshot metadata'
);
SELECT pg_temp.assert_true(
    EXISTS (
        SELECT 1
        FROM public.experiment_run_memory_snapshot snapshot
        WHERE snapshot.experiment_run_id = ((:'treatment_run_result'::jsonb)->>'experimentRunId')::bigint
          AND snapshot.memory_id = :source_memory_id
    ),
    'frozen treatment must snapshot the exact source memory row'
);

CREATE TEMP TABLE treatment_claim AS
SELECT *
FROM public.claim_experiment_batch_events(
    ((:'treatment_run_result'::jsonb)->>'experimentRunId')::bigint,
    ((:'treatment_batch_prepared'::jsonb)->>'leaseToken')::uuid,
    100
);

SELECT pg_temp.assert_true(
    (SELECT COUNT(*) FROM treatment_claim) = 1,
    'frozen treatment must claim the held-out event'
);

INSERT INTO public.triage_result (
    experiment_run_id, event_id, attempt_number, memory_enabled,
    classification, confidence, rationale, evidence, recommended_action,
    model_provider, model_name, model_version, prompt_version
)
SELECT
    ((:'treatment_run_result'::jsonb)->>'experimentRunId')::bigint,
    claim.event_id,
    1,
    true,
    'TRUE_POSITIVE',
    0.9,
    'treatment prediction',
    '[]'::jsonb,
    'RETAIN_PROTECTION',
    'OpenAI',
    'gpt-test',
    '2026-09',
    'waf-triage-v1'
FROM treatment_claim claim;

SELECT public.finish_experiment_batch(
    ((:'treatment_run_result'::jsonb)->>'experimentRunId')::bigint,
    ((:'treatment_batch_prepared'::jsonb)->>'leaseToken')::uuid
) AS finished \gset treatment_finished_

SELECT pg_temp.assert_true(
    (:'treatment_finished_finished'::jsonb)->>'batchState' = 'COMPLETED',
    'post-hoc frozen treatment must complete normally'
);
SELECT pg_temp.assert_true(
    (public.get_experiment_batch_state(
        ((:'treatment_run_result'::jsonb)->>'experimentRunId')::bigint
     )->>'memorySourceMode') = 'POST_HOC_FEEDBACK',
    'batch state must retain the post-hoc source mode'
);

-- Negative guard: a memory-disabled run whose FEEDBACK was written before the
-- run completed is not a POST_HOC_FEEDBACK source.
INSERT INTO public.waf_event (
    source_event_id, event_time, application_key, listener_key, rule_id,
    rule_group, message, action, request_method, request_uri,
    match_variable, match_value
) VALUES (
    'EARLY-FEEDBACK-013', '2026-05-01T00:00:00Z', 'APP-013', 'LISTENER-013',
    '942130', 'SQLI', 'early', 'Matched', 'GET', '/early', 'ARGS', 'early'
) RETURNING event_id AS early_event_id \gset

SELECT public.resolve_experiment_run_v1(
    '{
      "action":"CREATE_BASELINE",
      "runName":"early-feedback-source-013",
      "modelName":"gpt-test",
      "modelVersion":"2026-09",
      "reasoningEffort":"medium",
      "textVerbosity":"medium"
    }'::jsonb
) AS result \gset early_run_

SELECT public.prepare_experiment_batch_v2(
    ((:'early_run_result'::jsonb)->>'experimentRunId')::bigint,
    jsonb_build_array(:early_event_id),
    NULL, 25, 'NONE', NULL, NULL, NULL, '[]'::jsonb, '[]'::jsonb, 7200
) AS prepared \gset early_batch_

INSERT INTO public.triage_result (
    experiment_run_id, event_id, attempt_number, memory_enabled,
    classification, confidence, rationale, evidence, recommended_action,
    model_provider, model_name, model_version, prompt_version
) VALUES (
    ((:'early_run_result'::jsonb)->>'experimentRunId')::bigint,
    :early_event_id,
    1,
    false,
    'FALSE_POSITIVE',
    0.9,
    'early feedback source',
    '[]'::jsonb,
    'INVESTIGATE',
    'OpenAI', 'gpt-test', '2026-09', 'waf-triage-v1'
) RETURNING triage_result_id AS early_triage_result_id \gset

INSERT INTO public.analyst_validation (
    event_id, triage_result_id, analyst_key, validation_purpose,
    classification, comment, reusable_knowledge, validated_at
) VALUES (
    :early_event_id,
    :early_triage_result_id,
    'expert-early-013',
    'FEEDBACK',
    'FALSE_POSITIVE',
    'Feedback intentionally written before completion.',
    true,
    clock_timestamp()
) RETURNING analyst_validation_id AS early_validation_id \gset

INSERT INTO public.memory_item (
    application_key, listener_key, rule_id, endpoint_pattern,
    match_variable_pattern, fact, structured_memory, status, version,
    source_validation_id
) VALUES (
    'APP-013', 'LISTENER-013', '942130', '/early', 'ARGS',
    'Feedback intentionally written before completion.',
    '{}'::jsonb, 'VALIDATED', 1, :early_validation_id
);

SELECT pg_sleep(0.01);
SELECT public.finish_experiment_batch(
    ((:'early_run_result'::jsonb)->>'experimentRunId')::bigint,
    ((:'early_batch_prepared'::jsonb)->>'leaseToken')::uuid
);

SELECT pg_temp.expect_posthoc_timing_failure(
    ((:'early_run_result'::jsonb)->>'experimentRunId')::bigint
);

SELECT pg_temp.assert_true(
    EXISTS (
        SELECT 1
        FROM public.schema_migration
        WHERE version = 13
    ),
    'migration 13 must be recorded'
);

RESET ROLE;
