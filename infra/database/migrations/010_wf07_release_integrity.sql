BEGIN;

-- Additive release migration. Do not change migration 006/009 or historical
-- snapshots. The new WF-07 uses these entry points; older artifacts keep theirs.
DO $prerequisites$
BEGIN
    IF EXISTS (
        SELECT 1 FROM generate_series(1, 9) AS required(version)
        WHERE NOT EXISTS (SELECT 1 FROM public.schema_migration m WHERE m.version = required.version)
    ) THEN
        RAISE EXCEPTION 'WF-07 migration 010 requires migrations 001 through 009';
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
BEGIN
    IF p_evaluation_protocol IS NULL OR p_evaluation_protocol NOT IN (
        'TEMPORAL_HOLDOUT_FROZEN_MEMORY', 'ONLINE_PREQUENTIAL'
    ) THEN
        RAISE EXCEPTION 'WF-07 requires an explicit supported evaluation protocol';
    END IF;
    v_dataset := public.build_paired_evaluation_dataset_v2(
        p_baseline_experiment_run_id, p_treatment_experiment_run_id,
        p_minimum_ground_truth_votes, p_evaluation_protocol
    );
    SELECT
        COUNT(*) FILTER (WHERE r.experiment_run_id = p_baseline_experiment_run_id),
        COUNT(*) FILTER (WHERE r.experiment_run_id = p_treatment_experiment_run_id)
    INTO v_extra_baseline, v_extra_treatment
    FROM public.triage_result r
    WHERE r.attempt_number = 1
      AND r.experiment_run_id IN (p_baseline_experiment_run_id, p_treatment_experiment_run_id)
      AND NOT EXISTS (
          SELECT 1 FROM public.experiment_run_event cohort
          WHERE cohort.experiment_run_id = r.experiment_run_id AND cohort.event_id = r.event_id
      );
    RETURN v_dataset || jsonb_build_object(
        'schemaVersion', 3,
        'counts', (v_dataset->'counts') || jsonb_build_object(
            'baselineExtraAttempt1ResultCount', v_extra_baseline,
            'treatmentExtraAttempt1ResultCount', v_extra_treatment
        )
    );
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
    IF v_evidence->>'algorithmVersion' IS DISTINCT FROM 'WF07_PROTOCOL_PROVENANCE_V1'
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
           OR v_evidence->'memorySourceRun'->'memoryEnabled' IS DISTINCT FROM 'true'::jsonb
           OR v_evidence->'memorySourceRun'->>'memoryProtocol' IS DISTINCT FROM 'ONLINE_ADAPTIVE'
           OR v_evidence->'memorySourceRun'->'recordedMaxEventTimeMatches' IS DISTINCT FROM 'true'::jsonb
           OR COALESCE((v_evidence->'treatment'->>'recordedSnapshotCount')::integer, 0) <= 0
           OR v_evidence->'frozenSnapshot'->'fingerprintMatchesDefinition' IS DISTINCT FROM 'true'::jsonb THEN
            RAISE EXCEPTION 'WF-07 frozen memory source or snapshot is invalid';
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

REVOKE ALL ON FUNCTION public.build_paired_evaluation_dataset_v3(bigint, bigint, integer, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.persist_paired_evaluation_v2(jsonb, jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.build_paired_evaluation_dataset_v3(bigint, bigint, integer, text) TO waf_triage_agent;
GRANT EXECUTE ON FUNCTION public.persist_paired_evaluation_v2(jsonb, jsonb) TO waf_triage_agent;

INSERT INTO public.schema_migration (version, description)
VALUES (10, 'Harden WF-07 release persistence, cohort completeness and immutable export readback')
ON CONFLICT (version) DO NOTHING;

COMMIT;
