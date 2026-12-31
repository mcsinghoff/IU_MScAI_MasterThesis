\set ON_ERROR_STOP on

SET ROLE waf_triage_agent;

\ir ../001_initial_schema.sql
\ir ../002_analyst_validation_review_metadata.sql
\ir ../003_review_queue_session.sql
\ir ../004_memory_validation_lifecycle.sql
\ir ../005_experiment_batch_runner.sql
\ir ../006_paired_evaluation.sql

CREATE OR REPLACE FUNCTION pg_temp.assert_true(
    p_condition boolean,
    p_message text
)
RETURNS void
LANGUAGE plpgsql
AS $function$
BEGIN
    IF NOT COALESCE(p_condition, false) THEN
        RAISE EXCEPTION 'WF-07 assertion failed: %', p_message;
    END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION pg_temp.expect_evaluation_update_failure(
    p_evaluation_id bigint
)
RETURNS void
LANGUAGE plpgsql
AS $function$
BEGIN
    BEGIN
        UPDATE public.experiment_evaluation
        SET evaluation_name = 'illicit mutation'
        WHERE evaluation_id = p_evaluation_id;
        RAISE EXCEPTION 'Expected immutable evaluation update to fail';
    EXCEPTION
        WHEN OTHERS THEN
            IF SQLERRM = 'Expected immutable evaluation update to fail' THEN
                RAISE;
            END IF;
            IF position('immutable' IN lower(SQLERRM)) = 0 THEN
                RAISE EXCEPTION 'Unexpected evaluation immutability error: %', SQLERRM;
            END IF;
    END;
END;
$function$;

INSERT INTO public.context_version (
    scope_type,
    scope_key,
    version,
    source_path,
    content_hash,
    content_markdown,
    runtime_context,
    is_active
)
VALUES
    ('ORGANIZATION', 'ORG-EVAL', 1, 'knowledge/organization/eval.md', 'org-eval-v1', '# Organization', '{}'::jsonb, true),
    ('APPLICATION', 'APP-EVAL', 1, 'knowledge/applications/APP-EVAL.md', 'app-eval-v1', '# Application', '{}'::jsonb, true),
    ('LISTENER', 'LISTENER-EVAL', 1, 'knowledge/listeners/LISTENER-EVAL.md', 'listener-eval-v1', '# Listener', '{}'::jsonb, true);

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
    ('WF07-TRAIN', '2026-01-15T00:00:00Z', 'APP-EVAL', 'LISTENER-EVAL', '942100', 'SQLI', 'Training event', 'Matched', 'POST', '/train', 'ARGS:a', 'training', 'train-hash'),
    ('WF07-EVENT-1', '2026-02-01T00:00:00Z', 'APP-EVAL', 'LISTENER-EVAL', '942100', 'SQLI', 'Evaluation 1', 'Matched', 'POST', '/one', 'ARGS:a', 'one', 'cluster-a'),
    ('WF07-EVENT-2', '2026-02-15T00:00:00Z', 'APP-EVAL', 'LISTENER-EVAL', '942200', 'SQLI', 'Evaluation 2', 'Matched', 'POST', '/two', 'ARGS:b', 'two', 'cluster-b'),
    ('WF07-EVENT-3', '2026-03-01T00:00:00Z', 'APP-EVAL', 'LISTENER-EVAL', '941100', 'XSS', 'Evaluation 3', 'Matched', 'POST', '/three', 'ARGS:c', 'three', 'cluster-c');

SELECT event_id AS train_event_id FROM public.waf_event WHERE source_event_id = 'WF07-TRAIN' \gset
SELECT event_id AS event_1 FROM public.waf_event WHERE source_event_id = 'WF07-EVENT-1' \gset
SELECT event_id AS event_2 FROM public.waf_event WHERE source_event_id = 'WF07-EVENT-2' \gset
SELECT event_id AS event_3 FROM public.waf_event WHERE source_event_id = 'WF07-EVENT-3' \gset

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
VALUES
    ('wf07-training', false, 'OpenAI', 'gpt-test', 'v1', 'waf-triage-v1', '{"reasoningEffort":"low"}'::jsonb, 'COMPLETED'),
    ('wf07-baseline', false, 'OpenAI', 'gpt-test', 'v1', 'waf-triage-v1', '{"reasoningEffort":"low"}'::jsonb, 'PLANNED'),
    ('wf07-treatment', true, 'OpenAI', 'gpt-test', 'v1', 'waf-triage-v1', '{"reasoningEffort":"low"}'::jsonb, 'PLANNED');

SELECT experiment_run_id AS training_run_id FROM public.experiment_run WHERE run_name = 'wf07-training' \gset
SELECT experiment_run_id AS baseline_run_id FROM public.experiment_run WHERE run_name = 'wf07-baseline' \gset
SELECT experiment_run_id AS treatment_run_id FROM public.experiment_run WHERE run_name = 'wf07-treatment' \gset

INSERT INTO public.triage_result (
    experiment_run_id,
    event_id,
    attempt_number,
    memory_enabled,
    classification,
    confidence,
    rationale,
    model_provider,
    model_name,
    model_version,
    prompt_version
)
VALUES (
    :training_run_id,
    :train_event_id,
    1,
    false,
    'TRUE_POSITIVE',
    0.9,
    'Training prediction',
    'OpenAI',
    'gpt-test',
    'v1',
    'waf-triage-v1'
)
RETURNING triage_result_id AS training_triage_id
\gset

INSERT INTO public.analyst_validation (
    event_id,
    triage_result_id,
    analyst_key,
    validation_purpose,
    classification,
    comment,
    reusable_knowledge
)
VALUES (
    :train_event_id,
    :training_triage_id,
    'trainer',
    'FEEDBACK',
    'TRUE_POSITIVE',
    'Validated month-one reusable fact.',
    true
)
RETURNING analyst_validation_id AS training_validation_id
\gset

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
VALUES (
    'APP-EVAL',
    'LISTENER-EVAL',
    '942100',
    '/one',
    'ARGS:a',
    'Validated month-one reusable fact.',
    jsonb_build_object(
        'schemaVersion', 1,
        'analystClassification', 'TRUE_POSITIVE',
        'fact', 'Validated month-one reusable fact.'
    ),
    'VALIDATED',
    1,
    :training_validation_id
)
RETURNING memory_id AS training_memory_id
\gset

SELECT public.prepare_experiment_batch(
    :baseline_run_id,
    jsonb_build_array(:event_3, :event_1, :event_2),
    NULL,
    25,
    7200
) AS prepared
\gset baseline_

INSERT INTO public.triage_result (
    experiment_run_id,
    event_id,
    attempt_number,
    memory_enabled,
    classification,
    confidence,
    rationale,
    model_provider,
    model_name,
    model_version,
    prompt_version,
    input_tokens,
    output_tokens,
    latency_ms
)
SELECT
    :baseline_run_id,
    ere.event_id,
    1,
    false,
    CASE ere.sequence_number
        WHEN 1 THEN 'FALSE_POSITIVE'
        WHEN 2 THEN 'TRUE_POSITIVE'
        ELSE 'TRUE_POSITIVE'
    END,
    0.8,
    'Baseline prediction',
    'OpenAI',
    'gpt-test',
    'v1',
    'waf-triage-v1',
    100 + ere.sequence_number,
    20 + ere.sequence_number,
    500 + ere.sequence_number
FROM public.experiment_run_event ere
WHERE ere.experiment_run_id = :baseline_run_id;

SELECT public.finish_experiment_batch(
    :baseline_run_id,
    ((:'baseline_prepared'::jsonb)->>'leaseToken')::uuid
) AS finished
\gset baseline_finished_

SELECT pg_temp.assert_true(
    (:'baseline_finished_finished'::jsonb)->>'batchState' = 'COMPLETED',
    'baseline run must complete'
);

SELECT public.prepare_experiment_batch(
    :treatment_run_id,
    '[]'::jsonb,
    :baseline_run_id,
    25,
    7200
) AS prepared
\gset treatment_

INSERT INTO public.triage_result (
    experiment_run_id,
    event_id,
    attempt_number,
    memory_enabled,
    classification,
    confidence,
    rationale,
    model_provider,
    model_name,
    model_version,
    prompt_version,
    input_tokens,
    output_tokens,
    latency_ms
)
SELECT
    :treatment_run_id,
    ere.event_id,
    1,
    true,
    CASE ere.sequence_number
        WHEN 1 THEN 'TRUE_POSITIVE'
        WHEN 2 THEN 'NEEDS_MANUAL_REVIEW'
        ELSE 'FALSE_POSITIVE'
    END,
    0.8,
    'Treatment prediction',
    'OpenAI',
    'gpt-test',
    'v1',
    'waf-triage-v1',
    120 + ere.sequence_number,
    25 + ere.sequence_number,
    550 + ere.sequence_number
FROM public.experiment_run_event ere
WHERE ere.experiment_run_id = :treatment_run_id;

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
    'feedback-gate',
    'FEEDBACK',
    'TRUE_POSITIVE',
    NULL,
    false
FROM public.triage_result tr
WHERE tr.experiment_run_id = :treatment_run_id
  AND tr.attempt_number = 1;

SELECT triage_result_id AS treatment_event_1_result
FROM public.triage_result
WHERE experiment_run_id = :treatment_run_id
  AND event_id = :event_1
\gset

INSERT INTO public.memory_retrieval (
    triage_result_id,
    memory_id,
    retrieval_rank,
    retrieval_method
)
VALUES (
    :treatment_event_1_result,
    :training_memory_id,
    1,
    'EXACT'
);

SELECT public.finish_experiment_batch(
    :treatment_run_id,
    ((:'treatment_prepared'::jsonb)->>'leaseToken')::uuid
) AS finished
\gset treatment_finished_

SELECT pg_temp.assert_true(
    (:'treatment_finished_finished'::jsonb)->>'batchState' = 'COMPLETED',
    'treatment run must complete after feedback checkpoints'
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
VALUES
    (:event_1, NULL, 'expert-a', 'GROUND_TRUTH', 'TRUE_POSITIVE', NULL, false),
    (:event_2, NULL, 'expert-a', 'GROUND_TRUTH', 'FALSE_POSITIVE', NULL, false),
    (:event_2, NULL, 'expert-b', 'GROUND_TRUTH', 'FALSE_POSITIVE', NULL, false),
    (:event_3, NULL, 'expert-a', 'GROUND_TRUTH', 'FALSE_POSITIVE', NULL, false),
    (:event_3, NULL, 'expert-b', 'GROUND_TRUTH', 'TRUE_POSITIVE', NULL, false),
    (:event_3, NULL, 'adjudicator', 'ADJUDICATION', 'FALSE_POSITIVE', NULL, false);

SELECT public.build_paired_evaluation_dataset(
    :baseline_run_id,
    :treatment_run_id,
    1
) AS dataset
\gset wf07_

SELECT pg_temp.assert_true(
    ((:'wf07_dataset'::jsonb)->'counts'->>'cohortSize')::integer = 3,
    'evaluation dataset must contain three paired events'
);
SELECT pg_temp.assert_true(
    ((:'wf07_dataset'::jsonb)->'counts'->>'unresolvedGroundTruthCount')::integer = 0,
    'all synthetic ground truth must resolve'
);
SELECT pg_temp.assert_true(
    ((:'wf07_dataset'::jsonb)->'counts'->>'singleExpertCount')::integer = 1
    AND ((:'wf07_dataset'::jsonb)->'counts'->>'consensusCount')::integer = 1
    AND ((:'wf07_dataset'::jsonb)->'counts'->>'adjudicatedCount')::integer = 1,
    'ground-truth source counts are wrong'
);
SELECT pg_temp.assert_true(
    ((:'wf07_dataset'::jsonb)->'counts'->>'baselineMemoryRetrievalCount')::integer = 0,
    'baseline must have no memory retrievals'
);
SELECT pg_temp.assert_true(
    ((:'wf07_dataset'::jsonb)->'counts'->>'treatmentMemoryRetrievalCount')::integer = 1,
    'treatment memory retrieval count is wrong'
);
SELECT pg_temp.assert_true(
    ((:'wf07_dataset'::jsonb)->'counts'->>'treatmentMemorySourceNotBeforeTestCount')::integer = 0,
    'month-one memory must predate the evaluation cohort'
);
SELECT pg_temp.assert_true(
    ((:'wf07_dataset'::jsonb)->'counts'->>'treatmentMemorySourceTimeMissingEventCount')::integer = 0,
    'all treatment memory sources must have timestamps'
);
SELECT pg_temp.assert_true(
    ((:'wf07_dataset'::jsonb)->'counts'->>'treatmentMemorySourceFromEvaluatedRunEventCount')::integer = 0,
    'frozen holdout memory must not originate in either evaluated run'
);
SELECT pg_temp.assert_true(
    ((:'wf07_dataset'::jsonb)->'counts'->>'treatmentMemoryExactSourceDuplicateEventCount')::integer = 0,
    'synthetic treatment memory is not an exact source duplicate'
);
SELECT pg_temp.assert_true(
    (:'wf07_dataset'::jsonb)->'pairing'->>'treatmentClonedFromBaseline' = 'true',
    'treatment must be linked to the baseline cohort'
);

WITH dataset AS (
    SELECT :'wf07_dataset'::jsonb AS value
),
events AS (
    SELECT jsonb_agg(jsonb_build_object(
        'event_id', (row_data->>'eventId')::bigint,
        'sequence_number', (row_data->>'sequenceNumber')::integer,
        'event_time', row_data->>'eventTime',
        'month_bucket', row_data->>'monthBucket',
        'application_key', row_data->>'applicationKey',
        'listener_key', row_data->>'listenerKey',
        'rule_id', row_data->>'ruleId',
        'rule_group', row_data->>'ruleGroup',
        'content_hash', row_data->>'contentHash',
        'cluster_key', row_data->>'clusterKey',
        'ground_truth_label', row_data->>'groundTruthLabel',
        'ground_truth_source', row_data->>'groundTruthSource',
        'ground_truth_validation_ids', row_data->'groundTruthValidationIds',
        'ground_truth_votes', row_data->'groundTruthVotes',
        'ground_truth_vote_count', (row_data->>'groundTruthVoteCount')::integer,
        'adjudication_count', (row_data->>'adjudicationCount')::integer,
        'baseline_triage_result_id', (row_data->>'baselineTriageResultId')::bigint,
        'baseline_prediction', row_data->>'baselinePrediction',
        'baseline_correct', (row_data->>'baselinePrediction') = (row_data->>'groundTruthLabel'),
        'baseline_input_tokens', (row_data->>'baselineInputTokens')::integer,
        'baseline_output_tokens', (row_data->>'baselineOutputTokens')::integer,
        'baseline_latency_ms', (row_data->>'baselineLatencyMs')::integer,
        'baseline_memory_ids', row_data->'baselineMemoryIds',
        'treatment_triage_result_id', (row_data->>'treatmentTriageResultId')::bigint,
        'treatment_prediction', row_data->>'treatmentPrediction',
        'treatment_correct', (row_data->>'treatmentPrediction') = (row_data->>'groundTruthLabel'),
        'treatment_input_tokens', (row_data->>'treatmentInputTokens')::integer,
        'treatment_output_tokens', (row_data->>'treatmentOutputTokens')::integer,
        'treatment_latency_ms', (row_data->>'treatmentLatencyMs')::integer,
        'treatment_memory_ids', row_data->'treatmentMemoryIds',
        'treatment_memory_source_run_ids', row_data->'treatmentMemorySourceRunIds',
        'treatment_memory_minimum_source_event_time', row_data->>'treatmentMemoryMinimumSourceEventTime',
        'treatment_memory_maximum_source_event_time', row_data->>'treatmentMemoryMaximumSourceEventTime',
        'treatment_memory_source_time_missing_count', (row_data->>'treatmentMemorySourceTimeMissingCount')::integer,
        'treatment_memory_source_from_evaluated_run_count', (row_data->>'treatmentMemorySourceFromEvaluatedRunCount')::integer,
        'treatment_memory_exact_source_duplicate', (row_data->>'treatmentMemoryExactSourceDuplicate')::boolean
    ) ORDER BY (row_data->>'sequenceNumber')::integer) AS value
    FROM dataset
    CROSS JOIN LATERAL jsonb_array_elements(dataset.value->'rows') row_data
),
payload AS (
    SELECT jsonb_build_object(
        'evaluationName', 'wf07-integration',
        'baselineExperimentRunId', :baseline_run_id,
        'treatmentExperimentRunId', :treatment_run_id,
        'protocol', 'TEMPORAL_HOLDOUT_FROZEN_MEMORY',
        'metricAlgorithmVersion', 'WF07_PAIRED_STRICT_ABSTENTION_V1',
        'groundTruthPolicy', 'ADJUDICATION_ELSE_UNANIMOUS_LATEST_EXPERT_VOTES_V1',
        'minimumGroundTruthVotes', 1,
        'bootstrapIterations', 100,
        'bootstrapSeed', 42,
        'minimumGroupSize', 1,
        'datasetFingerprint', (SELECT value->>'datasetFingerprint' FROM dataset),
        'sourceRevision', 'integration-test',
        'parameters', '{}'::jsonb,
        'metrics', '{"baseline":{},"treatment":{}}'::jsonb,
        'pairedComparison', '{}'::jsonb,
        'strata', '{}'::jsonb,
        'operational', '{}'::jsonb,
        'groundTruthSummary', '{}'::jsonb,
        'evaluatedEventCount', 3
    ) AS value
)
SELECT public.persist_paired_evaluation(payload.value, events.value) AS persisted
FROM payload CROSS JOIN events
\gset first_

SELECT pg_temp.assert_true(
    (:'first_persisted'::jsonb)->>'evaluationAction' = 'CREATED',
    'first evaluation persistence must create a snapshot'
);
SELECT pg_temp.assert_true(
    ((:'first_persisted'::jsonb)->>'evaluatedEventCount')::integer = 3,
    'persisted event count is wrong'
);

SELECT public.persist_paired_evaluation(
    jsonb_build_object(
        'evaluationName', 'wf07-integration-repeat',
        'baselineExperimentRunId', :baseline_run_id,
        'treatmentExperimentRunId', :treatment_run_id,
        'protocol', 'TEMPORAL_HOLDOUT_FROZEN_MEMORY',
        'metricAlgorithmVersion', 'WF07_PAIRED_STRICT_ABSTENTION_V1',
        'groundTruthPolicy', 'ADJUDICATION_ELSE_UNANIMOUS_LATEST_EXPERT_VOTES_V1',
        'minimumGroundTruthVotes', 1,
        'bootstrapIterations', 100,
        'bootstrapSeed', 42,
        'minimumGroupSize', 1,
        'datasetFingerprint', (:'wf07_dataset'::jsonb)->>'datasetFingerprint',
        'sourceRevision', 'integration-test',
        'parameters', '{}'::jsonb,
        'metrics', '{"baseline":{},"treatment":{}}'::jsonb,
        'pairedComparison', '{}'::jsonb,
        'strata', '{}'::jsonb,
        'operational', '{}'::jsonb,
        'groundTruthSummary', '{}'::jsonb,
        'evaluatedEventCount', 3
    ),
    (
        SELECT jsonb_agg(to_jsonb(event_row) - 'evaluation_id')
        FROM public.experiment_evaluation_event event_row
        WHERE event_row.evaluation_id = ((:'first_persisted'::jsonb)->>'evaluationId')::bigint
    )
) AS persisted
\gset second_

SELECT pg_temp.assert_true(
    (:'second_persisted'::jsonb)->>'evaluationAction' = 'EXISTING',
    'identical evaluation inputs must be idempotent'
);
SELECT pg_temp.assert_true(
    (SELECT COUNT(*) FROM public.experiment_evaluation) = 1,
    'idempotent persistence must not duplicate evaluation summaries'
);
SELECT pg_temp.assert_true(
    (SELECT COUNT(*) FROM public.experiment_evaluation_event) = 3,
    'idempotent persistence must not duplicate event snapshots'
);

SELECT pg_temp.expect_evaluation_update_failure(
    ((:'first_persisted'::jsonb)->>'evaluationId')::bigint
);

SELECT pg_temp.assert_true(
    EXISTS (SELECT 1 FROM public.schema_migration WHERE version = 6),
    'schema migration 6 must be recorded'
);
SELECT pg_temp.assert_true(
    has_table_privilege('thesis_ai_reader', 'public.experiment_evaluation', 'SELECT'),
    'diagnostics reader must read evaluation summaries'
);
SELECT pg_temp.assert_true(
    has_table_privilege('thesis_ai_reader', 'public.experiment_evaluation_event', 'SELECT'),
    'diagnostics reader must read event-level evaluation snapshots'
);
SELECT pg_temp.assert_true(
    NOT has_table_privilege('thesis_ai_reader', 'public.experiment_evaluation', 'UPDATE'),
    'diagnostics reader must not update evaluation summaries'
);

RESET ROLE;

\echo 'Migration 006 WF-07 paired evaluation integration test passed.'
