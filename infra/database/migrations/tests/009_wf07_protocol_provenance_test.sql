\ir fixtures/wf07-protocol.sql

SELECT public.build_paired_evaluation_dataset_v2(
    :baseline_run_id,
    :frozen_run_id,
    1,
    'TEMPORAL_HOLDOUT_FROZEN_MEMORY'
) AS dataset
\gset frozen_

SELECT pg_temp.assert_true(
    (:'frozen_dataset'::jsonb)->>'schemaVersion' = '2',
    'dataset schema version must be 2'
);
SELECT pg_temp.assert_true(
    ((:'frozen_dataset'::jsonb)->'protocolEvidence'->>'protocolMappingValid')::boolean,
    'frozen protocol mapping must be valid'
);
SELECT pg_temp.assert_true(
    (:'frozen_dataset'::jsonb)->'protocolEvidence'->'baseline'->>'memoryProtocol' = 'NONE'
    AND (:'frozen_dataset'::jsonb)->'protocolEvidence'->'treatment'->>'memoryProtocol' = 'FROZEN_PRIOR_PERIOD',
    'frozen protocol definitions are incorrect'
);
SELECT pg_temp.assert_true(
    (:'frozen_dataset'::jsonb)->'protocolEvidence'->'memorySourceRun'->>'memoryProtocol' = 'ONLINE_ADAPTIVE'
    AND (:'frozen_dataset'::jsonb)->'protocolEvidence'->'memorySourceRun'->>'status' = 'COMPLETED',
    'frozen memory source run evidence is incorrect'
);
SELECT pg_temp.assert_true(
    ((:'frozen_dataset'::jsonb)->'protocolEvidence'->'frozenSnapshot'->>'actualCount')::integer = 1
    AND ((:'frozen_dataset'::jsonb)->'protocolEvidence'->'frozenSnapshot'->>'fingerprintMatchesDefinition')::boolean
    AND ((:'frozen_dataset'::jsonb)->'protocolEvidence'->'frozenSnapshot'->>'metadataMismatchCount')::integer = 0
    AND ((:'frozen_dataset'::jsonb)->'protocolEvidence'->'frozenSnapshot'->>'sourceRunMismatchCount')::integer = 0
    AND ((:'frozen_dataset'::jsonb)->'protocolEvidence'->'frozenSnapshot'->>'sourceNotBeforeEvaluationCount')::integer = 0,
    'frozen snapshot integrity evidence is incorrect'
);
SELECT pg_temp.assert_true(
    ((:'frozen_dataset'::jsonb)->'protocolEvidence'->'retrievals'->>'count')::integer = 1
    AND ((:'frozen_dataset'::jsonb)->'protocolEvidence'->'retrievals'->>'outsideSnapshotCount')::integer = 0
    AND ((:'frozen_dataset'::jsonb)->'protocolEvidence'->'retrievals'->>'sourceRunNotMemorySourceCount')::integer = 0,
    'frozen retrieval evidence is incorrect'
);

SELECT public.build_paired_evaluation_dataset_v2(
    :baseline_run_id,
    :online_run_id,
    1,
    'ONLINE_PREQUENTIAL'
) AS dataset
\gset online_

SELECT pg_temp.assert_true(
    ((:'online_dataset'::jsonb)->'protocolEvidence'->>'protocolMappingValid')::boolean,
    'online protocol mapping must be valid'
);
SELECT pg_temp.assert_true(
    (:'online_dataset'::jsonb)->'protocolEvidence'->'treatment'->>'memoryProtocol' = 'ONLINE_ADAPTIVE',
    'online treatment protocol is incorrect'
);
SELECT pg_temp.assert_true(
    ((:'online_dataset'::jsonb)->'protocolEvidence'->'retrievals'->>'count')::integer = 1
    AND ((:'online_dataset'::jsonb)->'protocolEvidence'->'retrievals'->>'sourceRunNotTreatmentCount')::integer = 0
    AND ((:'online_dataset'::jsonb)->'protocolEvidence'->'retrievals'->>'sourcePositionMissingCount')::integer = 0
    AND ((:'online_dataset'::jsonb)->'protocolEvidence'->'retrievals'->>'sameOrFutureSourceCount')::integer = 0
    AND ((:'online_dataset'::jsonb)->'protocolEvidence'->'retrievals'->>'sameEventSourceCount')::integer = 0,
    'online causal retrieval evidence is incorrect'
);

SELECT public.build_paired_evaluation_dataset_v2(
    :baseline_run_id,
    :frozen_run_id,
    1,
    'ONLINE_PREQUENTIAL'
) AS dataset
\gset wrong_protocol_

SELECT pg_temp.assert_true(
    NOT ((:'wrong_protocol_dataset'::jsonb)->'protocolEvidence'->>'protocolMappingValid')::boolean,
    'wrong protocol mapping must be detected'
);

INSERT INTO public.memory_retrieval (
    triage_result_id, memory_id, retrieval_rank, retrieval_method
)
VALUES (:frozen_result_2, :online_memory_id, 1, 'EXACT');

SELECT public.build_paired_evaluation_dataset_v2(
    :baseline_run_id,
    :frozen_run_id,
    1,
    'TEMPORAL_HOLDOUT_FROZEN_MEMORY'
) AS dataset
\gset contaminated_frozen_

SELECT pg_temp.assert_true(
    ((:'contaminated_frozen_dataset'::jsonb)->'protocolEvidence'->'retrievals'->>'outsideSnapshotCount')::integer = 1
    AND ((:'contaminated_frozen_dataset'::jsonb)->'protocolEvidence'->'retrievals'->>'sourceRunNotMemorySourceCount')::integer = 1,
    'out-of-snapshot frozen retrieval must be detected'
);

INSERT INTO public.memory_retrieval (
    triage_result_id, memory_id, retrieval_rank, retrieval_method
)
VALUES (:online_result_1, :online_memory_id, 1, 'EXACT');

SELECT public.build_paired_evaluation_dataset_v2(
    :baseline_run_id,
    :online_run_id,
    1,
    'ONLINE_PREQUENTIAL'
) AS dataset
\gset contaminated_online_

SELECT pg_temp.assert_true(
    ((:'contaminated_online_dataset'::jsonb)->'protocolEvidence'->'retrievals'->>'sameOrFutureSourceCount')::integer = 1
    AND ((:'contaminated_online_dataset'::jsonb)->'protocolEvidence'->'retrievals'->>'sameEventSourceCount')::integer = 1,
    'same-event online retrieval must be detected'
);

SELECT pg_temp.assert_true(
    EXISTS (
        SELECT 1
        FROM public.schema_migration
        WHERE version = 9
    ),
    'migration 009 was not recorded'
);

RESET ROLE;

\echo 'WF-07 protocol-provenance PostgreSQL integration test passed.'
