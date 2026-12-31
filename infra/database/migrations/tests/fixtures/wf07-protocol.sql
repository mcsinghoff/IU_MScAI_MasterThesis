\set ON_ERROR_STOP on

SET ROLE waf_triage_agent;

\ir ../../001_initial_schema.sql
\ir ../../002_analyst_validation_review_metadata.sql
\ir ../../003_review_queue_session.sql
\ir ../../004_memory_validation_lifecycle.sql
\ir ../../005_experiment_batch_runner.sql
\ir ../../006_paired_evaluation.sql
\ir ../../007_frozen_memory_snapshot.sql
\ir ../../008_idempotent_experiment_batch_finalization.sql
\ir ../../009_wf07_protocol_provenance.sql

CREATE OR REPLACE FUNCTION pg_temp.assert_true(
    p_condition boolean,
    p_message text
)
RETURNS void
LANGUAGE plpgsql
AS $function$
BEGIN
    IF NOT COALESCE(p_condition, false) THEN
        RAISE EXCEPTION 'WF-07 protocol-provenance assertion failed: %', p_message;
    END IF;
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
    ('ORGANIZATION', 'ORG-PROTOCOL', 1, 'org.md', 'c1', 'org-1', '# Organization', '{}'::jsonb, true),
    ('APPLICATION', 'APP-PROTOCOL', 1, 'app.md', 'c1', 'app-1', '# Application', '{}'::jsonb, true),
    ('LISTENER', 'LISTENER-PROTOCOL', 1, 'listener.md', 'c1', 'listener-1', '# Listener', '{}'::jsonb, true);

SELECT context_version_id AS organization_context_id
FROM public.context_version
WHERE scope_type = 'ORGANIZATION' AND scope_key = 'ORG-PROTOCOL'
\gset
SELECT context_version_id AS application_context_id
FROM public.context_version
WHERE scope_type = 'APPLICATION' AND scope_key = 'APP-PROTOCOL'
\gset
SELECT context_version_id AS listener_context_id
FROM public.context_version
WHERE scope_type = 'LISTENER' AND scope_key = 'LISTENER-PROTOCOL'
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
    match_value,
    content_hash
)
VALUES
    ('WF07-PROTOCOL-ADAPT', '2026-01-10T10:00:00Z', 'APP-PROTOCOL', 'LISTENER-PROTOCOL', '942100', 'SQLI', 'adaptation', 'Matched', 'POST', '/api/a', 'ARGS:message', 'select', 'adapt-hash'),
    ('WF07-PROTOCOL-EVAL-1', '2026-02-10T10:00:00Z', 'APP-PROTOCOL', 'LISTENER-PROTOCOL', '942100', 'SQLI', 'evaluation 1', 'Blocked', 'POST', '/api/a', 'ARGS:message', 'union select', 'eval-hash-1'),
    ('WF07-PROTOCOL-EVAL-2', '2026-02-11T10:00:00Z', 'APP-PROTOCOL', 'LISTENER-PROTOCOL', '942200', 'SQLI', 'evaluation 2', 'Matched', 'POST', '/api/b', 'ARGS:payload', 'sleep(5)', 'eval-hash-2');

SELECT event_id AS adaptation_event_id
FROM public.waf_event WHERE source_event_id = 'WF07-PROTOCOL-ADAPT' \gset
SELECT event_id AS evaluation_event_1
FROM public.waf_event WHERE source_event_id = 'WF07-PROTOCOL-EVAL-1' \gset
SELECT event_id AS evaluation_event_2
FROM public.waf_event WHERE source_event_id = 'WF07-PROTOCOL-EVAL-2' \gset

INSERT INTO public.experiment_run (
    run_name, memory_enabled, model_provider, model_name, model_version,
    prompt_version, configuration, status
)
VALUES
    ('wf07-protocol-adaptation', true, 'OpenAI', 'gpt-test', 'v1', 'waf-triage-v1', '{"reasoningEffort":"low"}'::jsonb, 'PLANNED'),
    ('wf07-protocol-baseline', false, 'OpenAI', 'gpt-test', 'v1', 'waf-triage-v1', '{"reasoningEffort":"low"}'::jsonb, 'PLANNED'),
    ('wf07-protocol-frozen', true, 'OpenAI', 'gpt-test', 'v1', 'waf-triage-v1', '{"reasoningEffort":"low"}'::jsonb, 'PLANNED'),
    ('wf07-protocol-online', true, 'OpenAI', 'gpt-test', 'v1', 'waf-triage-v1', '{"reasoningEffort":"low"}'::jsonb, 'PLANNED');

SELECT experiment_run_id AS adaptation_run_id
FROM public.experiment_run WHERE run_name = 'wf07-protocol-adaptation' \gset
SELECT experiment_run_id AS baseline_run_id
FROM public.experiment_run WHERE run_name = 'wf07-protocol-baseline' \gset
SELECT experiment_run_id AS frozen_run_id
FROM public.experiment_run WHERE run_name = 'wf07-protocol-frozen' \gset
SELECT experiment_run_id AS online_run_id
FROM public.experiment_run WHERE run_name = 'wf07-protocol-online' \gset

INSERT INTO public.experiment_run_event (
    experiment_run_id,
    event_id,
    sequence_number
)
VALUES
    (:adaptation_run_id, :adaptation_event_id, 1),
    (:baseline_run_id, :evaluation_event_1, 1),
    (:baseline_run_id, :evaluation_event_2, 2),
    (:frozen_run_id, :evaluation_event_1, 1),
    (:frozen_run_id, :evaluation_event_2, 2),
    (:online_run_id, :evaluation_event_1, 1),
    (:online_run_id, :evaluation_event_2, 2);

INSERT INTO public.experiment_run_context (
    experiment_run_id,
    usage_role,
    scope_key,
    context_version_id
)
SELECT run_id, scope_type, scope_key, context_version_id
FROM (
    VALUES
        (:adaptation_run_id),
        (:baseline_run_id),
        (:frozen_run_id),
        (:online_run_id)
) runs(run_id)
CROSS JOIN (
    VALUES
        ('ORGANIZATION', 'ORG-PROTOCOL', :organization_context_id),
        ('APPLICATION', 'APP-PROTOCOL', :application_context_id),
        ('LISTENER', 'LISTENER-PROTOCOL', :listener_context_id)
) contexts(scope_type, scope_key, context_version_id);

INSERT INTO public.experiment_run_batch_definition (
    experiment_run_id,
    source_experiment_run_id,
    cohort_fingerprint,
    context_fingerprint,
    condition_fingerprint
)
VALUES
    (:adaptation_run_id, NULL, 'adaptation-cohort', 'context-fingerprint', 'condition-fingerprint'),
    (:baseline_run_id, NULL, 'evaluation-cohort', 'context-fingerprint', 'condition-fingerprint'),
    (:frozen_run_id, :baseline_run_id, 'evaluation-cohort', 'context-fingerprint', 'condition-fingerprint'),
    (:online_run_id, :baseline_run_id, 'evaluation-cohort', 'context-fingerprint', 'condition-fingerprint');

INSERT INTO public.experiment_run_memory_definition (
    experiment_run_id,
    memory_protocol,
    memory_snapshot_fingerprint,
    memory_snapshot_count
)
VALUES
    (:adaptation_run_id, 'ONLINE_ADAPTIVE', md5(''), 0),
    (:baseline_run_id, 'NONE', md5(''), 0),
    (:online_run_id, 'ONLINE_ADAPTIVE', md5(''), 0);

INSERT INTO public.triage_result (
    experiment_run_id, event_id, attempt_number, memory_enabled,
    classification, confidence, rationale, evidence, recommended_action,
    model_provider, model_name, model_version, prompt_version
)
VALUES (
    :adaptation_run_id, :adaptation_event_id, 1, true,
    'TRUE_POSITIVE', 0.9000, 'adaptation result', '[]'::jsonb,
    'RETAIN_PROTECTION', 'OpenAI', 'gpt-test', 'v1', 'waf-triage-v1'
)
RETURNING triage_result_id AS adaptation_triage_result_id
\gset

INSERT INTO public.analyst_validation (
    event_id, triage_result_id, analyst_key, validation_purpose,
    classification, comment, reusable_knowledge, validated_at
)
VALUES (
    :adaptation_event_id, :adaptation_triage_result_id, 'expert-a', 'FEEDBACK',
    'TRUE_POSITIVE', 'Stable prior-period fact.', true, '2026-01-11T00:00:00Z'
)
RETURNING analyst_validation_id AS adaptation_validation_id
\gset

INSERT INTO public.memory_item (
    application_key, listener_key, rule_id, endpoint_pattern,
    match_variable_pattern, fact, structured_memory, status, version,
    source_validation_id
)
VALUES (
    'APP-PROTOCOL', 'LISTENER-PROTOCOL', '942100', '/api/a',
    'ARGS:message', 'Stable prior-period fact.',
    jsonb_build_object(
        'sourceValidationId', :adaptation_validation_id,
        'sourceTriageResultId', :adaptation_triage_result_id,
        'sourceEventId', :adaptation_event_id,
        'fact', 'Stable prior-period fact.'
    ),
    'VALIDATED', 1, :adaptation_validation_id
)
RETURNING memory_id AS adaptation_memory_id
\gset

UPDATE public.experiment_run
SET status = 'COMPLETED',
    started_at = '2026-01-01T00:00:00Z',
    completed_at = '2026-01-31T23:59:59Z'
WHERE experiment_run_id = :adaptation_run_id;

INSERT INTO public.experiment_run_memory_definition (
    experiment_run_id,
    memory_protocol,
    memory_source_experiment_run_id,
    source_max_event_time,
    memory_snapshot_fingerprint,
    memory_snapshot_count
)
VALUES (
    :frozen_run_id,
    'FROZEN_PRIOR_PERIOD',
    :adaptation_run_id,
    '2026-01-10T10:00:00Z',
    md5(:'adaptation_memory_id' || ':1:' || :'adaptation_validation_id'),
    1
);

INSERT INTO public.experiment_run_memory_snapshot (
    experiment_run_id,
    memory_id,
    memory_version,
    source_validation_id
)
VALUES (
    :frozen_run_id,
    :adaptation_memory_id,
    1,
    :adaptation_validation_id
);

INSERT INTO public.triage_result (
    experiment_run_id, event_id, attempt_number, memory_enabled,
    classification, confidence, rationale, evidence, recommended_action,
    model_provider, model_name, model_version, prompt_version
)
VALUES
    (:baseline_run_id, :evaluation_event_1, 1, false, 'FALSE_POSITIVE', 0.60, 'baseline 1', '[]'::jsonb, 'CONSIDER_EXCLUSION', 'OpenAI', 'gpt-test', 'v1', 'waf-triage-v1'),
    (:baseline_run_id, :evaluation_event_2, 1, false, 'TRUE_POSITIVE', 0.80, 'baseline 2', '[]'::jsonb, 'RETAIN_PROTECTION', 'OpenAI', 'gpt-test', 'v1', 'waf-triage-v1'),
    (:frozen_run_id, :evaluation_event_1, 1, true, 'TRUE_POSITIVE', 0.90, 'frozen 1', '[]'::jsonb, 'RETAIN_PROTECTION', 'OpenAI', 'gpt-test', 'v1', 'waf-triage-v1'),
    (:frozen_run_id, :evaluation_event_2, 1, true, 'TRUE_POSITIVE', 0.85, 'frozen 2', '[]'::jsonb, 'RETAIN_PROTECTION', 'OpenAI', 'gpt-test', 'v1', 'waf-triage-v1'),
    (:online_run_id, :evaluation_event_1, 1, true, 'TRUE_POSITIVE', 0.90, 'online 1', '[]'::jsonb, 'RETAIN_PROTECTION', 'OpenAI', 'gpt-test', 'v1', 'waf-triage-v1'),
    (:online_run_id, :evaluation_event_2, 1, true, 'FALSE_POSITIVE', 0.70, 'online 2', '[]'::jsonb, 'CONSIDER_EXCLUSION', 'OpenAI', 'gpt-test', 'v1', 'waf-triage-v1');

SELECT triage_result_id AS frozen_result_1
FROM public.triage_result
WHERE experiment_run_id = :frozen_run_id AND event_id = :evaluation_event_1 \gset
SELECT triage_result_id AS frozen_result_2
FROM public.triage_result
WHERE experiment_run_id = :frozen_run_id AND event_id = :evaluation_event_2 \gset
SELECT triage_result_id AS online_result_1
FROM public.triage_result
WHERE experiment_run_id = :online_run_id AND event_id = :evaluation_event_1 \gset
SELECT triage_result_id AS online_result_2
FROM public.triage_result
WHERE experiment_run_id = :online_run_id AND event_id = :evaluation_event_2 \gset

INSERT INTO public.memory_retrieval (
    triage_result_id, memory_id, retrieval_rank, retrieval_method
)
VALUES (:frozen_result_1, :adaptation_memory_id, 1, 'EXACT');

INSERT INTO public.analyst_validation (
    event_id, triage_result_id, analyst_key, validation_purpose,
    classification, comment, reusable_knowledge, validated_at
)
VALUES (
    :evaluation_event_1, :online_result_1, 'expert-a', 'FEEDBACK',
    'TRUE_POSITIVE', 'Online fact learned from event one.', true,
    '2026-02-10T11:00:00Z'
)
RETURNING analyst_validation_id AS online_validation_id
\gset

INSERT INTO public.memory_item (
    application_key, listener_key, rule_id, endpoint_pattern,
    match_variable_pattern, fact, structured_memory, status, version,
    source_validation_id
)
VALUES (
    'APP-PROTOCOL', 'LISTENER-PROTOCOL', '942100', '/api/a',
    'ARGS:message', 'Online fact learned from event one.',
    jsonb_build_object(
        'sourceValidationId', :online_validation_id,
        'sourceTriageResultId', :online_result_1,
        'sourceEventId', :evaluation_event_1,
        'fact', 'Online fact learned from event one.'
    ),
    'VALIDATED', 1, :online_validation_id
)
RETURNING memory_id AS online_memory_id
\gset

INSERT INTO public.memory_retrieval (
    triage_result_id, memory_id, retrieval_rank, retrieval_method
)
VALUES (:online_result_2, :online_memory_id, 1, 'EXACT');

INSERT INTO public.analyst_validation (
    event_id, triage_result_id, analyst_key, validation_purpose,
    classification, comment, reusable_knowledge, validated_at
)
VALUES
    (:evaluation_event_1, NULL, 'adjudicator', 'ADJUDICATION', 'TRUE_POSITIVE', NULL, false, '2026-03-01T00:00:00Z'),
    (:evaluation_event_2, NULL, 'adjudicator', 'ADJUDICATION', 'TRUE_POSITIVE', NULL, false, '2026-03-01T00:00:00Z');

UPDATE public.experiment_run
SET status = 'COMPLETED',
    started_at = '2026-02-01T00:00:00Z',
    completed_at = '2026-02-28T23:59:59Z'
WHERE experiment_run_id IN (
    :baseline_run_id,
    :frozen_run_id,
    :online_run_id
);
