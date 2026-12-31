\set ON_ERROR_STOP on

\ir ../001_initial_schema.sql
\ir ../002_analyst_validation_review_metadata.sql
\ir ../003_review_queue_session.sql

INSERT INTO public.experiment_run (
    run_name, memory_enabled, model_provider, model_name, prompt_version,
    configuration, status
) VALUES (
    'memory-lifecycle-test', true, 'OpenAI', 'gpt-test', 'waf-triage-v1',
    '{"reasoningEffort":"low","textVerbosity":"low"}'::jsonb, 'RUNNING'
) RETURNING experiment_run_id \gset run_

INSERT INTO public.waf_event (
    source_event_id, event_time, application_key, listener_key, rule_id,
    rule_group, message, action, request_method, request_uri,
    match_variable, match_value
) VALUES (
    'TEST-EVENT-1', '2026-01-01T00:00:00Z', 'APP-TEST', 'LISTENER-TEST', '942200',
    'REQUEST-942-APPLICATION-ATTACK-SQLI', 'SQL Injection Attack', 'Matched',
    'POST', '/', 'ARGS:0', 'encoded-test-value'
) RETURNING event_id \gset event_

INSERT INTO public.triage_result (
    experiment_run_id, event_id, attempt_number, memory_enabled,
    classification, confidence, rationale, evidence, recommended_action,
    model_provider, model_name, prompt_version
) VALUES (
    :run_experiment_run_id, :event_event_id, 1, true,
    'NEEDS_MANUAL_REVIEW', 0.68, 'Synthetic test result', '[]'::jsonb, 'INVESTIGATE',
    'OpenAI', 'gpt-test', 'waf-triage-v1'
) RETURNING triage_result_id \gset triage_

INSERT INTO public.analyst_validation (
    event_id, triage_result_id, analyst_key, validation_purpose,
    classification, comment, reusable_knowledge
) VALUES (
    :event_event_id, :triage_triage_result_id, 'analyst-test', 'FEEDBACK',
    'NEEDS_MANUAL_REVIEW', 'UTF Encoding must be analyzed.', true
) RETURNING analyst_validation_id \gset validation_

INSERT INTO public.memory_item (
    application_key, listener_key, rule_id, rule_family,
    endpoint_pattern, match_variable_pattern, fact, structured_memory,
    status, version, source_validation_id
) VALUES (
    'APP-TEST', 'LISTENER-TEST', '942200', NULL,
    '/', 'ARGS:0', 'UTF Encoding must be analyzed.',
    jsonb_build_object(
        'schemaVersion', 1,
        'normalization', 'DETERMINISTIC_EXACT_V1',
        'sourceValidationId', :validation_analyst_validation_id,
        'sourceEventId', :event_event_id,
        'sourceTriageResultId', :triage_triage_result_id,
        'sourceAttemptNumber', 1,
        'analystClassification', 'NEEDS_MANUAL_REVIEW',
        'initialClassification', 'NEEDS_MANUAL_REVIEW',
        'applicationKey', 'APP-TEST',
        'listenerKey', 'LISTENER-TEST',
        'ruleId', '942200',
        'ruleFamily', NULL,
        'endpointPattern', '/',
        'matchVariablePattern', 'ARGS:0',
        'fact', 'UTF Encoding must be analyzed.'
    ),
    'VALIDATED', 1, :validation_analyst_validation_id
);

-- Reproduce the live defect before migration 004 exists.
UPDATE public.analyst_validation
SET classification = 'TRUE_POSITIVE', validated_at = now()
WHERE analyst_validation_id = :validation_analyst_validation_id;

DO $pre_migration$
DECLARE
    v_snapshot text;
    v_current text;
BEGIN
    SELECT mi.structured_memory->>'analystClassification', av.classification
    INTO v_snapshot, v_current
    FROM public.memory_item mi
    JOIN public.analyst_validation av
      ON av.analyst_validation_id = mi.source_validation_id
    WHERE av.analyst_key = 'analyst-test'
      AND mi.status = 'VALIDATED';

    IF v_snapshot <> 'NEEDS_MANUAL_REVIEW' OR v_current <> 'TRUE_POSITIVE' THEN
        RAISE EXCEPTION 'Test setup did not reproduce stale memory.';
    END IF;
END;
$pre_migration$;

\ir ../004_memory_validation_lifecycle.sql

DO $backfill$
DECLARE
    v_validation_id bigint;
    v_v1_id bigint;
    v_v2_id bigint;
BEGIN
    SELECT analyst_validation_id INTO v_validation_id
    FROM public.analyst_validation WHERE analyst_key = 'analyst-test';

    IF (SELECT COUNT(*) FROM public.memory_item WHERE source_validation_id = v_validation_id) <> 2 THEN
        RAISE EXCEPTION 'Backfill must preserve v1 and create exactly one v2.';
    END IF;

    SELECT memory_id INTO v_v1_id
    FROM public.memory_item
    WHERE source_validation_id = v_validation_id
      AND version = 1 AND status = 'SUPERSEDED';

    SELECT memory_id INTO v_v2_id
    FROM public.memory_item
    WHERE source_validation_id = v_validation_id
      AND version = 2
      AND status = 'VALIDATED'
      AND structured_memory->>'analystClassification' = 'TRUE_POSITIVE'
      AND structured_memory->>'initialClassification' = 'NEEDS_MANUAL_REVIEW'
      AND fact = 'UTF Encoding must be analyzed.'
      AND supersedes_memory_id = v_v1_id;

    IF v_v1_id IS NULL OR v_v2_id IS NULL THEN
        RAISE EXCEPTION 'Backfill did not create the corrected provenance chain.';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM public.schema_migration WHERE version = 4) THEN
        RAISE EXCEPTION 'Migration 004 was not recorded.';
    END IF;
END;
$backfill$;

-- Exercise the trigger as the n8n database role.
GRANT SELECT, UPDATE ON public.analyst_validation TO waf_triage_agent;
GRANT SELECT, INSERT, UPDATE ON public.memory_item TO waf_triage_agent;
GRANT SELECT ON public.triage_result, public.waf_event, public.crs_rule TO waf_triage_agent;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO waf_triage_agent;

SET ROLE waf_triage_agent;
UPDATE public.analyst_validation
SET comment = 'Updated reusable fact.', validated_at = now()
WHERE analyst_key = 'analyst-test';
RESET ROLE;

DO $version_update$
DECLARE
    v_validation_id bigint;
    v_v2_id bigint;
BEGIN
    SELECT analyst_validation_id INTO v_validation_id
    FROM public.analyst_validation WHERE analyst_key = 'analyst-test';

    SELECT memory_id INTO v_v2_id
    FROM public.memory_item
    WHERE source_validation_id = v_validation_id
      AND version = 2 AND status = 'SUPERSEDED';

    IF NOT EXISTS (
        SELECT 1 FROM public.memory_item
        WHERE source_validation_id = v_validation_id
          AND version = 3
          AND status = 'VALIDATED'
          AND fact = 'Updated reusable fact.'
          AND structured_memory->>'analystClassification' = 'TRUE_POSITIVE'
          AND supersedes_memory_id = v_v2_id
    ) THEN
        RAISE EXCEPTION 'Source edit did not create memory v3.';
    END IF;

    IF (SELECT COUNT(*) FROM public.memory_item
        WHERE source_validation_id = v_validation_id AND status = 'VALIDATED') <> 1 THEN
        RAISE EXCEPTION 'Exactly one active memory must remain.';
    END IF;
END;
$version_update$;

-- Normalized whitespace-only edits must not create another version.
SET ROLE waf_triage_agent;
UPDATE public.analyst_validation
SET comment = '   Updated reusable fact.   ', validated_at = now()
WHERE analyst_key = 'analyst-test';
RESET ROLE;

DO $no_spurious_version$
BEGIN
    IF (SELECT COUNT(*)
        FROM public.memory_item mi
        JOIN public.analyst_validation av
          ON av.analyst_validation_id = mi.source_validation_id
        WHERE av.analyst_key = 'analyst-test') <> 3 THEN
        RAISE EXCEPTION 'Whitespace-only edit created an unnecessary memory version.';
    END IF;
END;
$no_spurious_version$;

-- Removing reusable approval revokes the active version but preserves history.
SET ROLE waf_triage_agent;
UPDATE public.analyst_validation
SET reusable_knowledge = false, validated_at = now()
WHERE analyst_key = 'analyst-test';
RESET ROLE;

DO $revoke$
DECLARE
    v_validation_id bigint;
BEGIN
    SELECT analyst_validation_id INTO v_validation_id
    FROM public.analyst_validation WHERE analyst_key = 'analyst-test';

    IF EXISTS (
        SELECT 1 FROM public.memory_item
        WHERE source_validation_id = v_validation_id AND status = 'VALIDATED'
    ) THEN
        RAISE EXCEPTION 'Memory stayed active after reusable approval was removed.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.memory_item
        WHERE source_validation_id = v_validation_id
          AND version = 3 AND status = 'REVOKED'
    ) THEN
        RAISE EXCEPTION 'Latest memory was not revoked.';
    END IF;

    IF (SELECT COUNT(*) FROM public.memory_item WHERE source_validation_id = v_validation_id) <> 3 THEN
        RAISE EXCEPTION 'Revocation deleted memory history.';
    END IF;
END;
$revoke$;

-- The trigger must never create a first memory; first creation remains WF-04.
INSERT INTO public.waf_event (
    source_event_id, event_time, application_key, listener_key,
    rule_id, request_uri, match_variable
) VALUES (
    'TEST-EVENT-2', '2026-01-02T00:00:00Z', 'APP-TEST', 'LISTENER-TEST',
    '942150', '/', 'MATCHED_VARS'
) RETURNING event_id \gset event2_

INSERT INTO public.triage_result (
    experiment_run_id, event_id, attempt_number, memory_enabled,
    classification, confidence, evidence, model_provider, model_name, prompt_version
) VALUES (
    :run_experiment_run_id, :event2_event_id, 1, true,
    'NEEDS_MANUAL_REVIEW', 0.5, '[]'::jsonb, 'OpenAI', 'gpt-test', 'waf-triage-v1'
) RETURNING triage_result_id \gset triage2_

INSERT INTO public.analyst_validation (
    event_id, triage_result_id, analyst_key, validation_purpose,
    classification, comment, reusable_knowledge
) VALUES (
    :event2_event_id, :triage2_triage_result_id, 'analyst-no-memory', 'FEEDBACK',
    'NEEDS_MANUAL_REVIEW', 'Awaiting explicit WF-04 creation.', true
);

SET ROLE waf_triage_agent;
UPDATE public.analyst_validation
SET classification = 'TRUE_POSITIVE', validated_at = now()
WHERE analyst_key = 'analyst-no-memory';
RESET ROLE;

DO $first_creation_boundary$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM public.memory_item mi
        JOIN public.analyst_validation av
          ON av.analyst_validation_id = mi.source_validation_id
        WHERE av.analyst_key = 'analyst-no-memory'
    ) THEN
        RAISE EXCEPTION 'Trigger created a first memory outside WF-04.';
    END IF;
END;
$first_creation_boundary$;

\echo 'Migration 004 memory-validation lifecycle integration test passed.'
