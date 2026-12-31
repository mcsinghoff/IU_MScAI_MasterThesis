\set ON_ERROR_STOP on

-- Reuse the migration-013 integration fixture: it creates a completed
-- stateless Month-1 source, post-completion reusable FEEDBACK, a held-out
-- baseline, and a frozen treatment sourced from that memory.
\ir 013_post_hoc_feedback_memory_source_test.sql

SET ROLE waf_triage_agent;

\ir ../014_wf07_post_hoc_feedback_source.sql

INSERT INTO public.analyst_validation (
    event_id,
    triage_result_id,
    analyst_key,
    validation_purpose,
    classification,
    comment,
    reusable_knowledge,
    validated_at
)
VALUES (
    :holdout_event_id,
    NULL,
    'ground-truth-014',
    'GROUND_TRUTH',
    'TRUE_POSITIVE',
    'Migration 014 held-out truth.',
    false,
    clock_timestamp()
);

SELECT public.build_paired_evaluation_dataset_v3(
    ((:'baseline_run_result'::jsonb)->>'experimentRunId')::bigint,
    ((:'treatment_run_result'::jsonb)->>'experimentRunId')::bigint,
    1,
    'TEMPORAL_HOLDOUT_FROZEN_MEMORY'
) AS dataset \gset wf07_

SELECT pg_temp.assert_true(
    (:'wf07_dataset'::jsonb)->>'schemaVersion' = '3',
    'WF-07 dataset schema version must remain 3'
);

SELECT pg_temp.assert_true(
    (:'wf07_dataset'::jsonb)->'protocolEvidence'->>'algorithmVersion'
        = 'WF07_PROTOCOL_PROVENANCE_V2',
    'WF-07 protocol provenance must be V2'
);

SELECT pg_temp.assert_true(
    (:'wf07_dataset'::jsonb)->'protocolEvidence'->'treatment'->>'memorySourceMode'
        = 'POST_HOC_FEEDBACK',
    'treatment evidence must expose POST_HOC_FEEDBACK'
);

SELECT pg_temp.assert_true(
    (:'wf07_dataset'::jsonb)->'protocolEvidence'->'memorySourceRun'->>'sourceMode'
        = 'POST_HOC_FEEDBACK',
    'memory source evidence must expose POST_HOC_FEEDBACK'
);

SELECT pg_temp.assert_true(
    (:'wf07_dataset'::jsonb)->'protocolEvidence'->'memorySourceRun'->'sourceModeConsistent'
        = 'true'::jsonb,
    'post-hoc source mode must be internally consistent'
);

SELECT pg_temp.assert_true(
    ((:'wf07_dataset'::jsonb)->'protocolEvidence'->'memorySourceRun'
        ->>'feedbackBeforeCompletionCount')::integer = 0,
    'post-hoc source must contain no feedback before completion'
);

SELECT pg_temp.assert_true(
    ((:'wf07_dataset'::jsonb)->'protocolEvidence'->'memorySourceRun'
        ->>'validatedReusableMemoryCount')::integer = 1,
    'post-hoc source must expose its validated reusable memory'
);

SELECT pg_temp.assert_true(
    ((:'wf07_dataset'::jsonb)->'counts'->>'unresolvedGroundTruthCount')::integer = 0,
    'held-out test fixture must resolve ground truth'
);

SELECT pg_temp.assert_true(
    EXISTS (
        SELECT 1
        FROM public.schema_migration
        WHERE version = 14
    ),
    'migration 14 must be recorded'
);

RESET ROLE;
