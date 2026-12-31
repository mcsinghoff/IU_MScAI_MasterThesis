BEGIN;

-- Migration 014 aligns WF-07 with migration 013. It preserves the existing
-- paired metric algorithm and immutable evaluation schema while accepting both
-- scientifically valid frozen-memory source modes:
--   ONLINE_ADAPTIVE
--   POST_HOC_FEEDBACK
--
-- No historical experiment rows or evaluation snapshots are rewritten.

DO $prerequisites$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM generate_series(1, 13) AS required(version)
        WHERE NOT EXISTS (
            SELECT 1
            FROM public.schema_migration migration
            WHERE migration.version = required.version
        )
    ) THEN
        RAISE EXCEPTION 'Migration 014 requires migrations 001 through 013';
    END IF;
END;
$prerequisites$;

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
    IF p_evaluation_protocol IS NULL OR p_evaluation_protocol NOT IN (
        'TEMPORAL_HOLDOUT_FROZEN_MEMORY', 'ONLINE_PREQUENTIAL'
    ) THEN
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

CREATE OR REPLACE FUNCTION public.persist_paired_evaluation_v2(p_payload jsonb, p_event_rows jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = pg_catalog, public
AS $function$
DECLARE
    v_dataset jsonb;
    v_evidence jsonb;
    v_protocol text;
    v_key text;
    v_result jsonb;
    v_snapshot jsonb;
    v_event_rows jsonb;
BEGIN
    IF jsonb_typeof(p_payload) IS DISTINCT FROM 'object'
       OR jsonb_typeof(p_event_rows) IS DISTINCT FROM 'array' THEN
        RAISE EXCEPTION 'WF-07 persistence requires an object payload and an event-row array';
    END IF;
    IF p_payload->>'metricAlgorithmVersion' IS DISTINCT FROM 'WF07_PAIRED_STRICT_ABSTENTION_V2' THEN
        RAISE EXCEPTION 'WF-07 checked persistence requires metric algorithm V2';
    END IF;
    v_protocol := p_payload->>'protocol';

    -- Short SHARE locks protect the revalidation + write from concurrent source
    -- inserts/updates/deletes, including phantom retrievals and changed labels.
    -- Bootstrap computation happens BEFORE these locks, never inside them.
    -- Deliberately coarse for this research artifact; run evaluation off-peak.
    -- A lock timeout fails safely instead of waiting indefinitely.
    PERFORM set_config('lock_timeout', '10s', true);
    LOCK TABLE public.analyst_validation,
        public.experiment_run,
        public.experiment_run_batch_definition,
        public.experiment_run_event,
        public.experiment_run_memory_definition,
        public.experiment_run_memory_snapshot,
        public.memory_item,
        public.memory_retrieval,
        public.triage_result,
        public.waf_event
    IN SHARE MODE;

    v_dataset := public.build_paired_evaluation_dataset_v3(
        (p_payload->>'baselineExperimentRunId')::bigint,
        (p_payload->>'treatmentExperimentRunId')::bigint,
        (p_payload->>'minimumGroundTruthVotes')::integer,
        v_protocol
    );
    v_evidence := v_dataset->'protocolEvidence';
    IF v_evidence IS DISTINCT FROM p_payload->'parameters'->'protocolEvidence' THEN
        RAISE EXCEPTION 'WF-07 protocol evidence changed between computation and persistence';
    END IF;
    IF v_evidence->>'algorithmVersion' IS DISTINCT FROM 'WF07_PROTOCOL_PROVENANCE_V2'
       OR v_evidence->'protocolMappingValid' IS DISTINCT FROM 'true'::jsonb THEN
        RAISE EXCEPTION 'WF-07 protocol provenance is missing or inconsistent';
    END IF;
    FOREACH v_key IN ARRAY ARRAY['baselineExtraAttempt1ResultCount', 'treatmentExtraAttempt1ResultCount'] LOOP
        IF v_dataset->'counts'->v_key IS DISTINCT FROM '0'::jsonb THEN
            RAISE EXCEPTION 'WF-07 initial predictions outside cohort: %', v_key;
        END IF;
    END LOOP;
    FOREACH v_key IN ARRAY ARRAY['targetPositionMissingCount', 'sourceResultMissingCount'] LOOP
        IF v_evidence->'retrievals'->v_key IS DISTINCT FROM '0'::jsonb THEN
            RAISE EXCEPTION 'WF-07 invalid retrieval provenance: %', v_key;
        END IF;
    END LOOP;

    IF v_protocol = 'TEMPORAL_HOLDOUT_FROZEN_MEMORY' THEN
        IF v_evidence->'memorySourceRun'->'found' IS DISTINCT FROM 'true'::jsonb
           OR v_evidence->'memorySourceRun'->>'status' IS DISTINCT FROM 'COMPLETED'
           OR v_evidence->'memorySourceRun'->'sourceModeConsistent' IS DISTINCT FROM 'true'::jsonb
           OR v_evidence->'memorySourceRun'->'recordedMaxEventTimeMatches' IS DISTINCT FROM 'true'::jsonb
           OR COALESCE((v_evidence->'treatment'->>'recordedSnapshotCount')::integer, 0) <= 0
           OR v_evidence->'frozenSnapshot'->'fingerprintMatchesDefinition' IS DISTINCT FROM 'true'::jsonb THEN
            RAISE EXCEPTION 'WF-07 frozen memory source or snapshot is invalid';
        END IF;

        IF v_evidence->'memorySourceRun'->>'sourceMode' = 'ONLINE_ADAPTIVE' THEN
            IF v_evidence->'memorySourceRun'->'memoryEnabled' IS DISTINCT FROM 'true'::jsonb
               OR v_evidence->'memorySourceRun'->>'memoryProtocol' IS DISTINCT FROM 'ONLINE_ADAPTIVE' THEN
                RAISE EXCEPTION 'WF-07 ONLINE_ADAPTIVE memory source is inconsistent';
            END IF;
        ELSIF v_evidence->'memorySourceRun'->>'sourceMode' = 'POST_HOC_FEEDBACK' THEN
            IF v_evidence->'memorySourceRun'->'memoryEnabled' IS DISTINCT FROM 'false'::jsonb
               OR v_evidence->'memorySourceRun'->>'memoryProtocol' IS DISTINCT FROM 'NONE'
               OR COALESCE((v_evidence->'memorySourceRun'->>'feedbackCount')::integer, 0) <= 0
               OR COALESCE((v_evidence->'memorySourceRun'->>'feedbackBeforeCompletionCount')::integer, -1) <> 0
               OR COALESCE((v_evidence->'memorySourceRun'->>'validatedReusableMemoryCount')::integer, 0) <= 0 THEN
                RAISE EXCEPTION 'WF-07 POST_HOC_FEEDBACK memory source is inconsistent';
            END IF;
        ELSE
            RAISE EXCEPTION 'WF-07 frozen memory source mode is unsupported';
        END IF;
        FOREACH v_key IN ARRAY ARRAY[
            'metadataMismatchCount', 'sourceResultMissingCount', 'sourceRunMismatchCount',
            'sourceTimeMissingCount', 'sourceNotBeforeEvaluationCount',
            'sourceAfterRecordedCutoffCount', 'sourceFromEvaluatedRunCount'
        ] LOOP
            IF v_evidence->'frozenSnapshot'->v_key IS DISTINCT FROM '0'::jsonb THEN
                RAISE EXCEPTION 'WF-07 frozen snapshot fails %', v_key;
            END IF;
        END LOOP;
        FOREACH v_key IN ARRAY ARRAY[
            'outsideSnapshotCount', 'snapshotMetadataMismatchCount', 'sourceRunNotMemorySourceCount',
            'sourceTimeMissingCount', 'sourceFromEvaluatedRunCount'
        ] LOOP
            IF v_evidence->'retrievals'->v_key IS DISTINCT FROM '0'::jsonb THEN
                RAISE EXCEPTION 'WF-07 frozen retrieval fails %', v_key;
            END IF;
        END LOOP;
    ELSE
        IF v_evidence->'treatment'->'memorySourceExperimentRunId' IS DISTINCT FROM 'null'::jsonb
           OR v_evidence->'treatment'->'recordedSnapshotCount' IS DISTINCT FROM '0'::jsonb
           OR v_evidence->'frozenSnapshot'->'actualCount' IS DISTINCT FROM '0'::jsonb THEN
            RAISE EXCEPTION 'WF-07 online treatment must not contain a frozen source or snapshot';
        END IF;
        FOREACH v_key IN ARRAY ARRAY[
            'sourceRunNotTreatmentCount', 'sourcePositionMissingCount',
            'sameOrFutureSourceCount', 'sameEventSourceCount'
        ] LOOP
            IF v_evidence->'retrievals'->v_key IS DISTINCT FROM '0'::jsonb THEN
                RAISE EXCEPTION 'WF-07 online causal retrieval fails %', v_key;
            END IF;
        END LOOP;
    END IF;

    -- Retain all original pairing, GT, event-row equality, immutability and
    -- idempotency checks; the locks above span this call as well.
    v_result := public.persist_paired_evaluation(p_payload, p_event_rows);

    -- Return the STORED name/metadata, including on an idempotent EXISTING rerun.
    -- A changed requested display name must not masquerade as persisted data.
    SELECT jsonb_build_object(
        'evaluationId', e.evaluation_id, 'evaluationName', e.evaluation_name,
        'createdAt', e.created_at, 'protocol', e.protocol,
        'metricAlgorithmVersion', e.metric_algorithm_version,
        'datasetFingerprint', e.dataset_fingerprint, 'inputFingerprint', e.input_fingerprint,
        'sourceRevision', e.source_revision, 'evaluatedEventCount', e.evaluated_event_count,
        'parameters', e.parameters, 'metrics', e.metrics,
        'pairedComparison', e.paired_comparison, 'strata', e.strata,
        'operational', e.operational, 'groundTruthSummary', e.ground_truth_summary
    ) INTO v_snapshot
    FROM public.experiment_evaluation e
    WHERE e.evaluation_id = (v_result->>'evaluationId')::bigint;

    SELECT COALESCE(jsonb_agg(to_jsonb(e) ORDER BY e.sequence_number), '[]'::jsonb)
    INTO v_event_rows
    FROM public.experiment_evaluation_event e
    WHERE e.evaluation_id = (v_result->>'evaluationId')::bigint;

    RETURN v_result || jsonb_build_object('snapshot', v_snapshot, 'eventRows', v_event_rows);
END;
$function$;

REVOKE ALL ON FUNCTION public.build_paired_evaluation_dataset_v3(
    bigint, bigint, integer, text
) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.persist_paired_evaluation_v2(jsonb, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.build_paired_evaluation_dataset_v3(
    bigint, bigint, integer, text
) TO waf_triage_agent;
GRANT EXECUTE ON FUNCTION public.persist_paired_evaluation_v2(jsonb, jsonb)
TO waf_triage_agent;

INSERT INTO public.schema_migration (version, description)
VALUES (
    14,
    'Allow WF-07 frozen evaluation from ONLINE_ADAPTIVE or POST_HOC_FEEDBACK memory sources'
)
ON CONFLICT (version) DO NOTHING;

COMMIT;
