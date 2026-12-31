BEGIN;

-- Retire the secondary WF-07 evaluation protocol without rewriting historical
-- migrations or immutable evaluation snapshots. ONLINE_ADAPTIVE remains
-- available as a prior-period memory source for the frozen protocol.
DO $prerequisites$
BEGIN
    IF EXISTS (
        SELECT 1 FROM generate_series(1, 14) AS required(version)
        WHERE NOT EXISTS (SELECT 1 FROM public.schema_migration m WHERE m.version = required.version)
    ) THEN
        RAISE EXCEPTION 'Migration 018 requires WF-07 migrations 001 through 014';
    END IF;
END;
$prerequisites$;

-- A NOT VALID CHECK applies to new writes without scanning or rewriting
-- historical evaluations (including any previously recorded secondary runs).
DO $constraint$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'public.experiment_evaluation'::regclass
          AND conname = 'experiment_evaluation_frozen_protocol_only'
    ) THEN
        ALTER TABLE public.experiment_evaluation
            ADD CONSTRAINT experiment_evaluation_frozen_protocol_only
            CHECK (protocol = 'TEMPORAL_HOLDOUT_FROZEN_MEMORY') NOT VALID;
    END IF;
END;
$constraint$;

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
    IF v_protocol IS DISTINCT FROM 'TEMPORAL_HOLDOUT_FROZEN_MEMORY' THEN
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

CREATE OR REPLACE FUNCTION public.build_paired_evaluation_dataset_v3(
    p_baseline_experiment_run_id bigint,
    p_treatment_experiment_run_id bigint,
    p_minimum_ground_truth_votes integer DEFAULT 1,
    p_evaluation_protocol text DEFAULT 'TEMPORAL_HOLDOUT_FROZEN_MEMORY'
)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = pg_catalog, public
AS $function$
DECLARE
    v_dataset jsonb;
    v_extra_baseline integer;
    v_extra_treatment integer;
    v_source_run_id bigint;
    v_source_mode text;
    v_source_memory_enabled boolean;
    v_source_memory_protocol text;
    v_source_completed_at timestamptz;
    v_feedback_count integer := 0;
    v_feedback_before_completion_count integer := 0;
    v_validated_reusable_memory_count integer := 0;
    v_source_mode_consistent boolean := false;
BEGIN
    IF p_evaluation_protocol IS DISTINCT FROM 'TEMPORAL_HOLDOUT_FROZEN_MEMORY' THEN
        RAISE EXCEPTION 'WF-07 requires an explicit supported evaluation protocol';
    END IF;

    v_dataset := public.build_paired_evaluation_dataset_v2(
        p_baseline_experiment_run_id,
        p_treatment_experiment_run_id,
        p_minimum_ground_truth_votes,
        p_evaluation_protocol
    );

    SELECT
        COUNT(*) FILTER (WHERE r.experiment_run_id = p_baseline_experiment_run_id),
        COUNT(*) FILTER (WHERE r.experiment_run_id = p_treatment_experiment_run_id)
    INTO v_extra_baseline, v_extra_treatment
    FROM public.triage_result r
    WHERE r.attempt_number = 1
      AND r.experiment_run_id IN (
          p_baseline_experiment_run_id,
          p_treatment_experiment_run_id
      )
      AND NOT EXISTS (
          SELECT 1
          FROM public.experiment_run_event cohort
          WHERE cohort.experiment_run_id = r.experiment_run_id
            AND cohort.event_id = r.event_id
      );

    v_dataset := v_dataset || jsonb_build_object(
        'schemaVersion', 3,
        'counts', (v_dataset->'counts') || jsonb_build_object(
            'baselineExtraAttempt1ResultCount', v_extra_baseline,
            'treatmentExtraAttempt1ResultCount', v_extra_treatment
        )
    );

    -- Migration 013 introduced an explicit memory-source mode on frozen
    -- treatment definitions. Preserve legacy ONLINE_ADAPTIVE frozen runs by
    -- inferring that mode when the new column is NULL.
    SELECT
        treatment_definition.memory_source_experiment_run_id,
        COALESCE(
            treatment_definition.memory_source_mode,
            CASE
                WHEN source_run.memory_enabled = true
                 AND source_definition.memory_protocol = 'ONLINE_ADAPTIVE'
                    THEN 'ONLINE_ADAPTIVE'
                ELSE NULL
            END
        ),
        source_run.memory_enabled,
        source_definition.memory_protocol,
        source_run.completed_at
    INTO
        v_source_run_id,
        v_source_mode,
        v_source_memory_enabled,
        v_source_memory_protocol,
        v_source_completed_at
    FROM public.experiment_run_memory_definition treatment_definition
    LEFT JOIN public.experiment_run source_run
      ON source_run.experiment_run_id =
         treatment_definition.memory_source_experiment_run_id
    LEFT JOIN public.experiment_run_memory_definition source_definition
      ON source_definition.experiment_run_id =
         treatment_definition.memory_source_experiment_run_id
    WHERE treatment_definition.experiment_run_id =
          p_treatment_experiment_run_id;

    IF v_source_run_id IS NOT NULL THEN
        SELECT
            COUNT(*)::integer,
            COUNT(*) FILTER (
                WHERE validation.validated_at < v_source_completed_at
            )::integer
        INTO
            v_feedback_count,
            v_feedback_before_completion_count
        FROM public.analyst_validation validation
        JOIN public.triage_result result
          ON result.triage_result_id = validation.triage_result_id
        WHERE result.experiment_run_id = v_source_run_id
          AND result.attempt_number = 1
          AND validation.validation_purpose = 'FEEDBACK';

        SELECT COUNT(*)::integer
        INTO v_validated_reusable_memory_count
        FROM public.memory_item memory
        JOIN public.analyst_validation validation
          ON validation.analyst_validation_id = memory.source_validation_id
        JOIN public.triage_result result
          ON result.triage_result_id = validation.triage_result_id
        WHERE result.experiment_run_id = v_source_run_id
          AND result.attempt_number = 1
          AND validation.validation_purpose = 'FEEDBACK'
          AND validation.reusable_knowledge = true
          AND btrim(COALESCE(validation.comment, '')) <> ''
          AND memory.status = 'VALIDATED';
    END IF;

    v_source_mode_consistent := CASE
        WHEN v_source_mode = 'ONLINE_ADAPTIVE' THEN
            v_source_memory_enabled = true
            AND v_source_memory_protocol = 'ONLINE_ADAPTIVE'
        WHEN v_source_mode = 'POST_HOC_FEEDBACK' THEN
            v_source_memory_enabled = false
            AND v_source_memory_protocol = 'NONE'
            AND v_source_completed_at IS NOT NULL
            AND v_feedback_count > 0
            AND v_feedback_before_completion_count = 0
            AND v_validated_reusable_memory_count > 0
        ELSE false
    END;

    v_dataset := jsonb_set(
        v_dataset,
        '{protocolEvidence,algorithmVersion}',
        to_jsonb('WF07_PROTOCOL_PROVENANCE_V2'::text),
        true
    );
    v_dataset := jsonb_set(
        v_dataset,
        '{protocolEvidence,treatment,memorySourceMode}',
        COALESCE(to_jsonb(v_source_mode), 'null'::jsonb),
        true
    );
    v_dataset := jsonb_set(
        v_dataset,
        '{protocolEvidence,memorySourceRun,sourceMode}',
        COALESCE(to_jsonb(v_source_mode), 'null'::jsonb),
        true
    );
    v_dataset := jsonb_set(
        v_dataset,
        '{protocolEvidence,memorySourceRun,feedbackCount}',
        to_jsonb(v_feedback_count),
        true
    );
    v_dataset := jsonb_set(
        v_dataset,
        '{protocolEvidence,memorySourceRun,feedbackBeforeCompletionCount}',
        to_jsonb(v_feedback_before_completion_count),
        true
    );
    v_dataset := jsonb_set(
        v_dataset,
        '{protocolEvidence,memorySourceRun,validatedReusableMemoryCount}',
        to_jsonb(v_validated_reusable_memory_count),
        true
    );
    v_dataset := jsonb_set(
        v_dataset,
        '{protocolEvidence,memorySourceRun,sourceModeConsistent}',
        to_jsonb(v_source_mode_consistent),
        true
    );

    RETURN v_dataset;
END;
$function$;

INSERT INTO public.schema_migration (version, description)
VALUES (18, 'Retire secondary WF-07 evaluation protocol for new evaluations')
ON CONFLICT (version) DO NOTHING;

COMMIT;
