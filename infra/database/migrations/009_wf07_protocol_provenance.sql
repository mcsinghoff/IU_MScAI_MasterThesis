BEGIN;

-- WF-07 protocol-provenance hardening.
--
-- Migration 006 remains the authoritative paired dataset/ground-truth builder.
-- This additive V2 wrapper appends independent evidence from the explicit
-- WF-06 memory protocol and immutable snapshot structures introduced by
-- migration 007. WF-07 can therefore verify what memory protocol actually ran,
-- rather than inferring it only from timestamps and memory_enabled.

CREATE OR REPLACE FUNCTION public.build_paired_evaluation_dataset_v2(
    p_baseline_experiment_run_id bigint,
    p_treatment_experiment_run_id bigint,
    p_minimum_ground_truth_votes integer DEFAULT 1,
    p_evaluation_protocol text DEFAULT 'TEMPORAL_HOLDOUT_FROZEN_MEMORY'
)
RETURNS jsonb
LANGUAGE plpgsql
AS $function$
DECLARE
    v_protocol text;
    v_base_dataset jsonb;
    v_protocol_evidence jsonb;
BEGIN
    v_protocol := upper(NULLIF(btrim(COALESCE(p_evaluation_protocol, '')), ''));
    IF v_protocol NOT IN (
        'TEMPORAL_HOLDOUT_FROZEN_MEMORY',
        'ONLINE_PREQUENTIAL'
    ) THEN
        RAISE EXCEPTION 'unsupported WF-07 evaluation protocol %', v_protocol;
    END IF;

    -- Preserve all migration-006 pairing, prediction, ground-truth and dataset
    -- fingerprint behavior. Protocol evidence is additive.
    v_base_dataset := public.build_paired_evaluation_dataset(
        p_baseline_experiment_run_id,
        p_treatment_experiment_run_id,
        p_minimum_ground_truth_votes
    );

    WITH
    baseline_run AS (
        SELECT
            run.experiment_run_id,
            run.memory_enabled,
            run.status
        FROM public.experiment_run run
        WHERE run.experiment_run_id = p_baseline_experiment_run_id
    ),
    treatment_run AS (
        SELECT
            run.experiment_run_id,
            run.memory_enabled,
            run.status
        FROM public.experiment_run run
        WHERE run.experiment_run_id = p_treatment_experiment_run_id
    ),
    baseline_definition AS (
        SELECT definition.*
        FROM public.experiment_run_memory_definition definition
        WHERE definition.experiment_run_id = p_baseline_experiment_run_id
    ),
    treatment_definition AS (
        SELECT definition.*
        FROM public.experiment_run_memory_definition definition
        WHERE definition.experiment_run_id = p_treatment_experiment_run_id
    ),
    evaluation_bounds AS (
        SELECT
            MIN(event.event_time) AS evaluation_start,
            MAX(event.event_time) AS evaluation_end
        FROM public.experiment_run_event cohort
        JOIN public.waf_event event
          ON event.event_id = cohort.event_id
        WHERE cohort.experiment_run_id = p_baseline_experiment_run_id
    ),
    memory_source_run AS (
        SELECT
            definition.memory_source_experiment_run_id AS experiment_run_id,
            source_run.status,
            source_run.memory_enabled,
            source_definition.memory_protocol,
            MAX(source_event.event_time) AS actual_max_event_time
        FROM treatment_run treatment
        LEFT JOIN treatment_definition definition ON true
        LEFT JOIN public.experiment_run source_run
          ON source_run.experiment_run_id = definition.memory_source_experiment_run_id
        LEFT JOIN public.experiment_run_memory_definition source_definition
          ON source_definition.experiment_run_id = source_run.experiment_run_id
        LEFT JOIN public.experiment_run_event source_cohort
          ON source_cohort.experiment_run_id = source_run.experiment_run_id
        LEFT JOIN public.waf_event source_event
          ON source_event.event_id = source_cohort.event_id
        GROUP BY
            definition.memory_source_experiment_run_id,
            source_run.status,
            source_run.memory_enabled,
            source_definition.memory_protocol
    ),
    snapshot_rows AS (
        SELECT
            snapshot.memory_id,
            snapshot.memory_version,
            snapshot.source_validation_id,
            memory.version AS current_memory_version,
            memory.source_validation_id AS current_source_validation_id,
            validation.triage_result_id AS source_triage_result_id,
            source_result.experiment_run_id AS source_experiment_run_id,
            source_result.event_id AS source_event_id,
            source_event.event_time AS source_event_time
        FROM treatment_run treatment
        LEFT JOIN public.experiment_run_memory_snapshot snapshot
          ON snapshot.experiment_run_id = treatment.experiment_run_id
        LEFT JOIN public.memory_item memory
          ON memory.memory_id = snapshot.memory_id
        LEFT JOIN public.analyst_validation validation
          ON validation.analyst_validation_id = snapshot.source_validation_id
        LEFT JOIN public.triage_result source_result
          ON source_result.triage_result_id = validation.triage_result_id
        LEFT JOIN public.waf_event source_event
          ON source_event.event_id = source_result.event_id
    ),
    snapshot_aggregate AS (
        SELECT
            COUNT(memory_id)::integer AS actual_count,
            md5(COALESCE(
                string_agg(
                    memory_id::text || ':' ||
                    memory_version::text || ':' ||
                    source_validation_id::text,
                    ',' ORDER BY memory_id
                ) FILTER (WHERE memory_id IS NOT NULL),
                ''
            )) AS actual_fingerprint,
            COUNT(*) FILTER (
                WHERE memory_id IS NOT NULL
                  AND (
                      current_memory_version IS DISTINCT FROM memory_version
                      OR current_source_validation_id IS DISTINCT FROM source_validation_id
                  )
            )::integer AS metadata_mismatch_count,
            COUNT(*) FILTER (
                WHERE memory_id IS NOT NULL
                  AND source_triage_result_id IS NULL
            )::integer AS source_result_missing_count,
            COUNT(*) FILTER (
                WHERE memory_id IS NOT NULL
                  AND source_experiment_run_id IS DISTINCT FROM
                      (SELECT memory_source_experiment_run_id FROM treatment_definition)
            )::integer AS source_run_mismatch_count,
            COUNT(*) FILTER (
                WHERE memory_id IS NOT NULL
                  AND source_event_time IS NULL
            )::integer AS source_time_missing_count,
            COUNT(*) FILTER (
                WHERE memory_id IS NOT NULL
                  AND source_event_time >= (SELECT evaluation_start FROM evaluation_bounds)
            )::integer AS source_not_before_evaluation_count,
            COUNT(*) FILTER (
                WHERE memory_id IS NOT NULL
                  AND source_event_time >
                      (SELECT source_max_event_time FROM treatment_definition)
            )::integer AS source_after_recorded_cutoff_count,
            COUNT(*) FILTER (
                WHERE memory_id IS NOT NULL
                  AND source_experiment_run_id IN (
                      p_baseline_experiment_run_id,
                      p_treatment_experiment_run_id
                  )
            )::integer AS source_from_evaluated_run_count
        FROM snapshot_rows
    ),
    retrieval_rows AS (
        SELECT
            retrieval.memory_retrieval_id,
            retrieval.memory_id,
            target_result.event_id AS target_event_id,
            target_position.sequence_number AS target_sequence_number,
            memory.version AS current_memory_version,
            memory.source_validation_id AS current_source_validation_id,
            validation.triage_result_id AS source_triage_result_id,
            source_result.experiment_run_id AS source_experiment_run_id,
            source_result.event_id AS source_event_id,
            source_event.event_time AS source_event_time,
            source_position.sequence_number AS source_sequence_number,
            snapshot.memory_id AS snapshot_memory_id,
            snapshot.memory_version AS snapshot_memory_version,
            snapshot.source_validation_id AS snapshot_source_validation_id
        FROM treatment_run treatment
        LEFT JOIN public.triage_result target_result
          ON target_result.experiment_run_id = treatment.experiment_run_id
         AND target_result.attempt_number = 1
        LEFT JOIN public.memory_retrieval retrieval
          ON retrieval.triage_result_id = target_result.triage_result_id
        LEFT JOIN public.experiment_run_event target_position
          ON target_position.experiment_run_id = treatment.experiment_run_id
         AND target_position.event_id = target_result.event_id
        LEFT JOIN public.memory_item memory
          ON memory.memory_id = retrieval.memory_id
        LEFT JOIN public.analyst_validation validation
          ON validation.analyst_validation_id = memory.source_validation_id
        LEFT JOIN public.triage_result source_result
          ON source_result.triage_result_id = validation.triage_result_id
        LEFT JOIN public.waf_event source_event
          ON source_event.event_id = source_result.event_id
        LEFT JOIN public.experiment_run_event source_position
          ON source_position.experiment_run_id = treatment.experiment_run_id
         AND source_position.event_id = source_result.event_id
        LEFT JOIN public.experiment_run_memory_snapshot snapshot
          ON snapshot.experiment_run_id = treatment.experiment_run_id
         AND snapshot.memory_id = retrieval.memory_id
    ),
    retrieval_aggregate AS (
        SELECT
            COUNT(memory_retrieval_id)::integer AS retrieval_count,
            COUNT(DISTINCT memory_id)::integer AS distinct_memory_count,
            COUNT(*) FILTER (
                WHERE memory_retrieval_id IS NOT NULL
                  AND target_sequence_number IS NULL
            )::integer AS target_position_missing_count,
            COUNT(*) FILTER (
                WHERE memory_retrieval_id IS NOT NULL
                  AND source_triage_result_id IS NULL
            )::integer AS source_result_missing_count,
            COUNT(*) FILTER (
                WHERE memory_retrieval_id IS NOT NULL
                  AND source_event_time IS NULL
            )::integer AS source_time_missing_count,
            COUNT(*) FILTER (
                WHERE memory_retrieval_id IS NOT NULL
                  AND source_experiment_run_id IN (
                      p_baseline_experiment_run_id,
                      p_treatment_experiment_run_id
                  )
            )::integer AS source_from_evaluated_run_count,
            COUNT(*) FILTER (
                WHERE memory_retrieval_id IS NOT NULL
                  AND snapshot_memory_id IS NULL
            )::integer AS outside_snapshot_count,
            COUNT(*) FILTER (
                WHERE memory_retrieval_id IS NOT NULL
                  AND snapshot_memory_id IS NOT NULL
                  AND (
                      snapshot_memory_version IS DISTINCT FROM current_memory_version
                      OR snapshot_source_validation_id IS DISTINCT FROM current_source_validation_id
                  )
            )::integer AS snapshot_metadata_mismatch_count,
            COUNT(*) FILTER (
                WHERE memory_retrieval_id IS NOT NULL
                  AND source_experiment_run_id IS DISTINCT FROM
                      (SELECT memory_source_experiment_run_id FROM treatment_definition)
            )::integer AS source_run_not_memory_source_count,
            COUNT(*) FILTER (
                WHERE memory_retrieval_id IS NOT NULL
                  AND source_experiment_run_id IS DISTINCT FROM p_treatment_experiment_run_id
            )::integer AS source_run_not_treatment_count,
            COUNT(*) FILTER (
                WHERE memory_retrieval_id IS NOT NULL
                  AND source_sequence_number IS NULL
            )::integer AS source_position_missing_count,
            COUNT(*) FILTER (
                WHERE memory_retrieval_id IS NOT NULL
                  AND source_sequence_number IS NOT NULL
                  AND target_sequence_number IS NOT NULL
                  AND source_sequence_number >= target_sequence_number
            )::integer AS same_or_future_source_count,
            COUNT(*) FILTER (
                WHERE memory_retrieval_id IS NOT NULL
                  AND source_event_id IS NOT NULL
                  AND source_event_id = target_event_id
            )::integer AS same_event_source_count
        FROM retrieval_rows
    )
    SELECT jsonb_build_object(
        'schemaVersion', 1,
        'algorithmVersion', 'WF07_PROTOCOL_PROVENANCE_V1',
        'expectedEvaluationProtocol', v_protocol,
        'requiredBaselineMemoryProtocol', 'NONE',
        'requiredTreatmentMemoryProtocol', CASE
            WHEN v_protocol = 'TEMPORAL_HOLDOUT_FROZEN_MEMORY'
                THEN 'FROZEN_PRIOR_PERIOD'
            ELSE 'ONLINE_ADAPTIVE'
        END,
        'protocolMappingValid',
            baseline_definition.memory_protocol = 'NONE'
            AND treatment_definition.memory_protocol = CASE
                WHEN v_protocol = 'TEMPORAL_HOLDOUT_FROZEN_MEMORY'
                    THEN 'FROZEN_PRIOR_PERIOD'
                ELSE 'ONLINE_ADAPTIVE'
            END,
        'evaluationBounds', jsonb_build_object(
            'start', evaluation_bounds.evaluation_start,
            'end', evaluation_bounds.evaluation_end
        ),
        'baseline', jsonb_build_object(
            'definitionFound', baseline_definition.experiment_run_id IS NOT NULL,
            'memoryEnabled', baseline_run.memory_enabled,
            'memoryProtocol', baseline_definition.memory_protocol
        ),
        'treatment', jsonb_build_object(
            'definitionFound', treatment_definition.experiment_run_id IS NOT NULL,
            'memoryEnabled', treatment_run.memory_enabled,
            'memoryProtocol', treatment_definition.memory_protocol,
            'memorySourceExperimentRunId', treatment_definition.memory_source_experiment_run_id,
            'sourceMaxEventTime', treatment_definition.source_max_event_time,
            'recordedSnapshotCount', treatment_definition.memory_snapshot_count,
            'recordedSnapshotFingerprint', treatment_definition.memory_snapshot_fingerprint
        ),
        'memorySourceRun', jsonb_build_object(
            'found', memory_source_run.experiment_run_id IS NOT NULL,
            'experimentRunId', memory_source_run.experiment_run_id,
            'status', memory_source_run.status,
            'memoryEnabled', memory_source_run.memory_enabled,
            'memoryProtocol', memory_source_run.memory_protocol,
            'actualMaxEventTime', memory_source_run.actual_max_event_time,
            'recordedMaxEventTimeMatches',
                memory_source_run.actual_max_event_time IS NOT DISTINCT FROM
                    treatment_definition.source_max_event_time
        ),
        'frozenSnapshot', jsonb_build_object(
            'actualCount', snapshot_aggregate.actual_count,
            'actualFingerprint', snapshot_aggregate.actual_fingerprint,
            'fingerprintMatchesDefinition',
                snapshot_aggregate.actual_count IS NOT DISTINCT FROM
                    treatment_definition.memory_snapshot_count
                AND snapshot_aggregate.actual_fingerprint IS NOT DISTINCT FROM
                    treatment_definition.memory_snapshot_fingerprint,
            'metadataMismatchCount', snapshot_aggregate.metadata_mismatch_count,
            'sourceResultMissingCount', snapshot_aggregate.source_result_missing_count,
            'sourceRunMismatchCount', snapshot_aggregate.source_run_mismatch_count,
            'sourceTimeMissingCount', snapshot_aggregate.source_time_missing_count,
            'sourceNotBeforeEvaluationCount',
                snapshot_aggregate.source_not_before_evaluation_count,
            'sourceAfterRecordedCutoffCount',
                snapshot_aggregate.source_after_recorded_cutoff_count,
            'sourceFromEvaluatedRunCount',
                snapshot_aggregate.source_from_evaluated_run_count
        ),
        'retrievals', jsonb_build_object(
            'count', retrieval_aggregate.retrieval_count,
            'distinctMemoryCount', retrieval_aggregate.distinct_memory_count,
            'targetPositionMissingCount',
                retrieval_aggregate.target_position_missing_count,
            'sourceResultMissingCount',
                retrieval_aggregate.source_result_missing_count,
            'sourceTimeMissingCount', retrieval_aggregate.source_time_missing_count,
            'sourceFromEvaluatedRunCount',
                retrieval_aggregate.source_from_evaluated_run_count,
            'outsideSnapshotCount', retrieval_aggregate.outside_snapshot_count,
            'snapshotMetadataMismatchCount',
                retrieval_aggregate.snapshot_metadata_mismatch_count,
            'sourceRunNotMemorySourceCount',
                retrieval_aggregate.source_run_not_memory_source_count,
            'sourceRunNotTreatmentCount',
                retrieval_aggregate.source_run_not_treatment_count,
            'sourcePositionMissingCount',
                retrieval_aggregate.source_position_missing_count,
            'sameOrFutureSourceCount',
                retrieval_aggregate.same_or_future_source_count,
            'sameEventSourceCount', retrieval_aggregate.same_event_source_count
        )
    )
    INTO v_protocol_evidence
    FROM baseline_run
    CROSS JOIN treatment_run
    LEFT JOIN baseline_definition ON true
    LEFT JOIN treatment_definition ON true
    CROSS JOIN evaluation_bounds
    CROSS JOIN memory_source_run
    CROSS JOIN snapshot_aggregate
    CROSS JOIN retrieval_aggregate;

    RETURN v_base_dataset || jsonb_build_object(
        'schemaVersion', 2,
        'protocolEvidence', v_protocol_evidence
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.build_paired_evaluation_dataset_v2(
    bigint,
    bigint,
    integer,
    text
) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.build_paired_evaluation_dataset_v2(
    bigint,
    bigint,
    integer,
    text
) TO waf_triage_agent;

INSERT INTO public.schema_migration (version, description)
VALUES (
    9,
    'Add independent WF-07 protocol and memory-snapshot provenance checks'
)
ON CONFLICT (version) DO NOTHING;

COMMIT;
