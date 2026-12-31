BEGIN;

CREATE TABLE IF NOT EXISTS public.experiment_evaluation (
    evaluation_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    evaluation_name text NOT NULL,
    baseline_experiment_run_id bigint NOT NULL
        REFERENCES public.experiment_run (experiment_run_id) ON DELETE RESTRICT,
    treatment_experiment_run_id bigint NOT NULL
        REFERENCES public.experiment_run (experiment_run_id) ON DELETE RESTRICT,
    protocol text NOT NULL
        CHECK (protocol IN ('TEMPORAL_HOLDOUT_FROZEN_MEMORY', 'ONLINE_PREQUENTIAL')),
    metric_algorithm_version text NOT NULL,
    ground_truth_policy text NOT NULL,
    minimum_ground_truth_votes integer NOT NULL CHECK (minimum_ground_truth_votes BETWEEN 1 AND 10),
    bootstrap_iterations integer NOT NULL CHECK (bootstrap_iterations BETWEEN 0 AND 5000),
    bootstrap_seed bigint NOT NULL,
    minimum_group_size integer NOT NULL CHECK (minimum_group_size BETWEEN 1 AND 10000),
    dataset_fingerprint text NOT NULL,
    input_fingerprint text NOT NULL UNIQUE,
    source_revision text,
    parameters jsonb NOT NULL DEFAULT '{}'::jsonb,
    metrics jsonb NOT NULL,
    paired_comparison jsonb NOT NULL,
    strata jsonb NOT NULL,
    operational jsonb NOT NULL,
    ground_truth_summary jsonb NOT NULL,
    evaluated_event_count integer NOT NULL CHECK (evaluated_event_count > 0),
    created_at timestamptz NOT NULL DEFAULT now(),
    CHECK (baseline_experiment_run_id <> treatment_experiment_run_id)
);

CREATE INDEX IF NOT EXISTS ix_experiment_evaluation_runs
    ON public.experiment_evaluation (
        baseline_experiment_run_id,
        treatment_experiment_run_id,
        created_at DESC
    );

CREATE TABLE IF NOT EXISTS public.experiment_evaluation_event (
    evaluation_id bigint NOT NULL
        REFERENCES public.experiment_evaluation (evaluation_id) ON DELETE RESTRICT,
    event_id bigint NOT NULL
        REFERENCES public.waf_event (event_id) ON DELETE RESTRICT,
    sequence_number integer NOT NULL CHECK (sequence_number > 0),
    event_time timestamptz NOT NULL,
    month_bucket date NOT NULL,
    application_key text,
    listener_key text,
    rule_id text,
    rule_group text,
    content_hash text,
    cluster_key text NOT NULL,
    ground_truth_label text NOT NULL
        CHECK (ground_truth_label IN ('TRUE_POSITIVE', 'FALSE_POSITIVE')),
    ground_truth_source text NOT NULL
        CHECK (ground_truth_source IN ('ADJUDICATION', 'CONSENSUS', 'SINGLE_EXPERT')),
    ground_truth_validation_ids jsonb NOT NULL DEFAULT '[]'::jsonb,
    ground_truth_votes jsonb NOT NULL DEFAULT '[]'::jsonb,
    ground_truth_vote_count integer NOT NULL DEFAULT 0 CHECK (ground_truth_vote_count >= 0),
    adjudication_count integer NOT NULL DEFAULT 0 CHECK (adjudication_count >= 0),
    baseline_triage_result_id bigint NOT NULL
        REFERENCES public.triage_result (triage_result_id) ON DELETE RESTRICT,
    baseline_prediction text NOT NULL
        CHECK (baseline_prediction IN ('TRUE_POSITIVE', 'FALSE_POSITIVE', 'NEEDS_MANUAL_REVIEW')),
    baseline_correct boolean NOT NULL,
    baseline_input_tokens integer,
    baseline_output_tokens integer,
    baseline_latency_ms integer,
    baseline_memory_ids jsonb NOT NULL DEFAULT '[]'::jsonb,
    treatment_triage_result_id bigint NOT NULL
        REFERENCES public.triage_result (triage_result_id) ON DELETE RESTRICT,
    treatment_prediction text NOT NULL
        CHECK (treatment_prediction IN ('TRUE_POSITIVE', 'FALSE_POSITIVE', 'NEEDS_MANUAL_REVIEW')),
    treatment_correct boolean NOT NULL,
    treatment_input_tokens integer,
    treatment_output_tokens integer,
    treatment_latency_ms integer,
    treatment_memory_ids jsonb NOT NULL DEFAULT '[]'::jsonb,
    treatment_memory_source_run_ids jsonb NOT NULL DEFAULT '[]'::jsonb,
    treatment_memory_minimum_source_event_time timestamptz,
    treatment_memory_maximum_source_event_time timestamptz,
    treatment_memory_source_time_missing_count integer NOT NULL DEFAULT 0
        CHECK (treatment_memory_source_time_missing_count >= 0),
    treatment_memory_source_from_evaluated_run_count integer NOT NULL DEFAULT 0
        CHECK (treatment_memory_source_from_evaluated_run_count >= 0),
    treatment_memory_exact_source_duplicate boolean NOT NULL DEFAULT false,
    PRIMARY KEY (evaluation_id, event_id),
    UNIQUE (evaluation_id, sequence_number)
);

CREATE INDEX IF NOT EXISTS ix_experiment_evaluation_event_grouping
    ON public.experiment_evaluation_event (
        evaluation_id,
        month_bucket,
        application_key,
        listener_key,
        rule_id
    );

CREATE INDEX IF NOT EXISTS ix_experiment_evaluation_event_cluster
    ON public.experiment_evaluation_event (evaluation_id, cluster_key);

CREATE OR REPLACE FUNCTION public.guard_experiment_evaluation_immutable()
RETURNS trigger
LANGUAGE plpgsql
AS $function$
BEGIN
    RAISE EXCEPTION 'WF-07 evaluation snapshots are immutable; create a new evaluation instead';
END;
$function$;

REVOKE ALL ON FUNCTION public.guard_experiment_evaluation_immutable() FROM PUBLIC;

DROP TRIGGER IF EXISTS trg_guard_experiment_evaluation_immutable
ON public.experiment_evaluation;
CREATE TRIGGER trg_guard_experiment_evaluation_immutable
BEFORE UPDATE OR DELETE
ON public.experiment_evaluation
FOR EACH ROW
EXECUTE FUNCTION public.guard_experiment_evaluation_immutable();

DROP TRIGGER IF EXISTS trg_guard_experiment_evaluation_event_immutable
ON public.experiment_evaluation_event;
CREATE TRIGGER trg_guard_experiment_evaluation_event_immutable
BEFORE UPDATE OR DELETE
ON public.experiment_evaluation_event
FOR EACH ROW
EXECUTE FUNCTION public.guard_experiment_evaluation_immutable();

CREATE OR REPLACE FUNCTION public.build_paired_evaluation_dataset(
    p_baseline_experiment_run_id bigint,
    p_treatment_experiment_run_id bigint,
    p_minimum_ground_truth_votes integer DEFAULT 1
)
RETURNS jsonb
LANGUAGE plpgsql
AS $function$
DECLARE
    v_baseline public.experiment_run%ROWTYPE;
    v_treatment public.experiment_run%ROWTYPE;
    v_result jsonb;
BEGIN
    IF p_baseline_experiment_run_id IS NULL OR p_baseline_experiment_run_id <= 0 THEN
        RAISE EXCEPTION 'baseline_experiment_run_id must be a positive integer';
    END IF;
    IF p_treatment_experiment_run_id IS NULL OR p_treatment_experiment_run_id <= 0 THEN
        RAISE EXCEPTION 'treatment_experiment_run_id must be a positive integer';
    END IF;
    IF p_baseline_experiment_run_id = p_treatment_experiment_run_id THEN
        RAISE EXCEPTION 'baseline and treatment experiment run IDs must differ';
    END IF;
    IF p_minimum_ground_truth_votes IS NULL
       OR p_minimum_ground_truth_votes < 1
       OR p_minimum_ground_truth_votes > 10 THEN
        RAISE EXCEPTION 'minimum_ground_truth_votes must be between 1 and 10';
    END IF;

    SELECT er.*
    INTO v_baseline
    FROM public.experiment_run er
    WHERE er.experiment_run_id = p_baseline_experiment_run_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'baseline experiment_run_id % was not found', p_baseline_experiment_run_id;
    END IF;

    SELECT er.*
    INTO v_treatment
    FROM public.experiment_run er
    WHERE er.experiment_run_id = p_treatment_experiment_run_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'treatment experiment_run_id % was not found', p_treatment_experiment_run_id;
    END IF;

    WITH
    baseline_definition AS (
        SELECT d.*
        FROM public.experiment_run_batch_definition d
        WHERE d.experiment_run_id = p_baseline_experiment_run_id
    ),
    treatment_definition AS (
        SELECT d.*
        FROM public.experiment_run_batch_definition d
        WHERE d.experiment_run_id = p_treatment_experiment_run_id
    ),
    baseline_cohort AS (
        SELECT ere.sequence_number, ere.event_id
        FROM public.experiment_run_event ere
        WHERE ere.experiment_run_id = p_baseline_experiment_run_id
    ),
    treatment_cohort AS (
        SELECT ere.sequence_number, ere.event_id
        FROM public.experiment_run_event ere
        WHERE ere.experiment_run_id = p_treatment_experiment_run_id
    ),
    paired_cohort AS (
        SELECT
            COALESCE(b.sequence_number, t.sequence_number) AS sequence_number,
            b.event_id AS baseline_event_id,
            t.event_id AS treatment_event_id,
            COALESCE(b.event_id, t.event_id) AS event_id,
            b.event_id IS NULL
              OR t.event_id IS NULL
              OR b.event_id IS DISTINCT FROM t.event_id AS cohort_mismatch
        FROM baseline_cohort b
        FULL OUTER JOIN treatment_cohort t
          ON t.sequence_number = b.sequence_number
    ),
    latest_labels AS (
        SELECT DISTINCT ON (
            av.event_id,
            av.analyst_key,
            av.validation_purpose
        )
            av.event_id,
            av.analyst_key,
            av.validation_purpose,
            av.classification,
            av.analyst_validation_id,
            av.validated_at
        FROM public.analyst_validation av
        WHERE av.validation_purpose IN ('GROUND_TRUTH', 'ADJUDICATION')
        ORDER BY
            av.event_id,
            av.analyst_key,
            av.validation_purpose,
            av.validated_at DESC,
            av.analyst_validation_id DESC
    ),
    label_rollup AS (
        SELECT
            pc.event_id,
            COUNT(ll.analyst_validation_id) FILTER (
                WHERE ll.validation_purpose = 'ADJUDICATION'
            )::integer AS adjudication_count,
            COUNT(DISTINCT ll.classification) FILTER (
                WHERE ll.validation_purpose = 'ADJUDICATION'
            )::integer AS adjudication_distinct_count,
            MIN(ll.classification) FILTER (
                WHERE ll.validation_purpose = 'ADJUDICATION'
            ) AS adjudication_label,
            COUNT(ll.analyst_validation_id) FILTER (
                WHERE ll.validation_purpose = 'GROUND_TRUTH'
            )::integer AS ground_truth_vote_count,
            COUNT(DISTINCT ll.classification) FILTER (
                WHERE ll.validation_purpose = 'GROUND_TRUTH'
            )::integer AS ground_truth_distinct_count,
            MIN(ll.classification) FILTER (
                WHERE ll.validation_purpose = 'GROUND_TRUTH'
            ) AS ground_truth_vote_label,
            COALESCE(
                jsonb_agg(
                    jsonb_build_object(
                        'analystValidationId', ll.analyst_validation_id,
                        'analystKey', ll.analyst_key,
                        'purpose', ll.validation_purpose,
                        'classification', ll.classification,
                        'validatedAt', ll.validated_at
                    )
                    ORDER BY ll.validation_purpose, ll.analyst_key
                ) FILTER (WHERE ll.analyst_validation_id IS NOT NULL),
                '[]'::jsonb
            ) AS votes,
            COALESCE(
                jsonb_agg(ll.analyst_validation_id ORDER BY ll.analyst_validation_id)
                    FILTER (WHERE ll.analyst_validation_id IS NOT NULL),
                '[]'::jsonb
            ) AS validation_ids
        FROM paired_cohort pc
        LEFT JOIN latest_labels ll ON ll.event_id = pc.event_id
        WHERE NOT pc.cohort_mismatch
        GROUP BY pc.event_id
    ),
    resolved_labels AS (
        SELECT
            lr.*,
            CASE
                WHEN lr.adjudication_count > 0
                 AND lr.adjudication_distinct_count = 1
                 AND lr.adjudication_label IN ('TRUE_POSITIVE', 'FALSE_POSITIVE')
                    THEN lr.adjudication_label
                WHEN lr.adjudication_count = 0
                 AND lr.ground_truth_vote_count >= p_minimum_ground_truth_votes
                 AND lr.ground_truth_distinct_count = 1
                 AND lr.ground_truth_vote_label IN ('TRUE_POSITIVE', 'FALSE_POSITIVE')
                    THEN lr.ground_truth_vote_label
                ELSE NULL
            END AS resolved_label,
            CASE
                WHEN lr.adjudication_count > 0
                 AND lr.adjudication_distinct_count = 1
                 AND lr.adjudication_label IN ('TRUE_POSITIVE', 'FALSE_POSITIVE')
                    THEN 'ADJUDICATION'
                WHEN lr.adjudication_count = 0
                 AND lr.ground_truth_vote_count = 1
                 AND lr.ground_truth_distinct_count = 1
                 AND lr.ground_truth_vote_label IN ('TRUE_POSITIVE', 'FALSE_POSITIVE')
                    THEN 'SINGLE_EXPERT'
                WHEN lr.adjudication_count = 0
                 AND lr.ground_truth_vote_count >= p_minimum_ground_truth_votes
                 AND lr.ground_truth_distinct_count = 1
                 AND lr.ground_truth_vote_label IN ('TRUE_POSITIVE', 'FALSE_POSITIVE')
                    THEN 'CONSENSUS'
                ELSE NULL
            END AS resolved_source
        FROM label_rollup lr
    ),
    baseline_results AS (
        SELECT tr.*
        FROM public.triage_result tr
        WHERE tr.experiment_run_id = p_baseline_experiment_run_id
          AND tr.attempt_number = 1
    ),
    treatment_results AS (
        SELECT tr.*
        FROM public.triage_result tr
        WHERE tr.experiment_run_id = p_treatment_experiment_run_id
          AND tr.attempt_number = 1
    ),
    baseline_memory AS (
        SELECT
            mr.triage_result_id,
            COUNT(*)::integer AS memory_count,
            jsonb_agg(mr.memory_id ORDER BY mr.retrieval_rank, mr.memory_id) AS memory_ids
        FROM public.memory_retrieval mr
        GROUP BY mr.triage_result_id
    ),
    treatment_memory AS (
        SELECT
            mr.triage_result_id,
            COUNT(*)::integer AS memory_count,
            jsonb_agg(mr.memory_id ORDER BY mr.retrieval_rank, mr.memory_id) AS memory_ids,
            COALESCE(
                jsonb_agg(
                    DISTINCT source_result.experiment_run_id
                    ORDER BY source_result.experiment_run_id
                ) FILTER (WHERE source_result.experiment_run_id IS NOT NULL),
                '[]'::jsonb
            ) AS source_experiment_run_ids,
            MIN(source_event.event_time) AS minimum_source_event_time,
            MAX(source_event.event_time) AS maximum_source_event_time,
            COUNT(*) FILTER (WHERE source_event.event_time IS NULL)::integer
                AS source_event_time_missing_count,
            COUNT(*) FILTER (
                WHERE source_result.experiment_run_id IN (
                    p_baseline_experiment_run_id,
                    p_treatment_experiment_run_id
                )
            )::integer AS source_from_evaluated_run_count,
            BOOL_OR(
                NULLIF(source_event.content_hash, '') IS NOT NULL
                AND source_event.content_hash = target_event.content_hash
            ) AS exact_source_duplicate
        FROM public.memory_retrieval mr
        JOIN public.triage_result target_result
          ON target_result.triage_result_id = mr.triage_result_id
        JOIN public.waf_event target_event
          ON target_event.event_id = target_result.event_id
        JOIN public.memory_item mi ON mi.memory_id = mr.memory_id
        JOIN public.analyst_validation av
          ON av.analyst_validation_id = mi.source_validation_id
        LEFT JOIN public.triage_result source_result
          ON source_result.triage_result_id = av.triage_result_id
        JOIN public.waf_event source_event ON source_event.event_id = av.event_id
        GROUP BY mr.triage_result_id
    ),
    evaluation_rows AS (
        SELECT
            pc.sequence_number,
            pc.event_id,
            pc.cohort_mismatch,
            we.event_time,
            date_trunc('month', we.event_time AT TIME ZONE 'UTC')::date AS month_bucket,
            we.application_key,
            we.listener_key,
            we.rule_id,
            we.rule_group,
            we.content_hash,
            COALESCE(NULLIF(we.content_hash, ''), 'event:' || we.event_id::text) AS cluster_key,
            rl.resolved_label AS ground_truth_label,
            rl.resolved_source AS ground_truth_source,
            COALESCE(rl.validation_ids, '[]'::jsonb) AS ground_truth_validation_ids,
            COALESCE(rl.votes, '[]'::jsonb) AS ground_truth_votes,
            COALESCE(rl.ground_truth_vote_count, 0) AS ground_truth_vote_count,
            COALESCE(rl.adjudication_count, 0) AS adjudication_count,
            br.triage_result_id AS baseline_triage_result_id,
            br.classification AS baseline_prediction,
            br.input_tokens AS baseline_input_tokens,
            br.output_tokens AS baseline_output_tokens,
            br.latency_ms AS baseline_latency_ms,
            COALESCE(bm.memory_count, 0) AS baseline_memory_count,
            COALESCE(bm.memory_ids, '[]'::jsonb) AS baseline_memory_ids,
            tr.triage_result_id AS treatment_triage_result_id,
            tr.classification AS treatment_prediction,
            tr.input_tokens AS treatment_input_tokens,
            tr.output_tokens AS treatment_output_tokens,
            tr.latency_ms AS treatment_latency_ms,
            COALESCE(tm.memory_count, 0) AS treatment_memory_count,
            COALESCE(tm.memory_ids, '[]'::jsonb) AS treatment_memory_ids,
            COALESCE(tm.source_experiment_run_ids, '[]'::jsonb) AS treatment_memory_source_run_ids,
            tm.minimum_source_event_time AS treatment_memory_minimum_source_event_time,
            tm.maximum_source_event_time AS treatment_memory_maximum_source_event_time,
            COALESCE(tm.source_event_time_missing_count, 0) AS treatment_memory_source_time_missing_count,
            COALESCE(tm.source_from_evaluated_run_count, 0) AS treatment_memory_source_from_evaluated_run_count,
            COALESCE(tm.exact_source_duplicate, false) AS treatment_memory_exact_source_duplicate
        FROM paired_cohort pc
        LEFT JOIN public.waf_event we ON we.event_id = pc.event_id
        LEFT JOIN resolved_labels rl ON rl.event_id = pc.event_id
        LEFT JOIN baseline_results br ON br.event_id = pc.baseline_event_id
        LEFT JOIN treatment_results tr ON tr.event_id = pc.treatment_event_id
        LEFT JOIN baseline_memory bm ON bm.triage_result_id = br.triage_result_id
        LEFT JOIN treatment_memory tm ON tm.triage_result_id = tr.triage_result_id
    ),
    bounds AS (
        SELECT
            MIN(event_time) AS evaluation_start,
            MAX(event_time) AS evaluation_end
        FROM evaluation_rows
    ),
    aggregate AS (
        SELECT
            COUNT(er.event_id)::integer AS cohort_size,
            COUNT(*) FILTER (WHERE er.event_id IS NOT NULL AND er.cohort_mismatch)::integer AS cohort_mismatch_count,
            COUNT(*) FILTER (WHERE er.event_id IS NOT NULL AND er.baseline_triage_result_id IS NULL)::integer AS missing_baseline_result_count,
            COUNT(*) FILTER (WHERE er.event_id IS NOT NULL AND er.treatment_triage_result_id IS NULL)::integer AS missing_treatment_result_count,
            COUNT(*) FILTER (WHERE er.event_id IS NOT NULL AND er.ground_truth_label IS NULL)::integer AS unresolved_ground_truth_count,
            COUNT(*) FILTER (WHERE er.ground_truth_source = 'ADJUDICATION')::integer AS adjudicated_count,
            COUNT(*) FILTER (WHERE er.ground_truth_source = 'CONSENSUS')::integer AS consensus_count,
            COUNT(*) FILTER (WHERE er.ground_truth_source = 'SINGLE_EXPERT')::integer AS single_expert_count,
            COALESCE(SUM(er.baseline_memory_count), 0)::integer AS baseline_memory_retrieval_count,
            COALESCE(SUM(er.treatment_memory_count), 0)::integer AS treatment_memory_retrieval_count,
            COUNT(*) FILTER (WHERE er.treatment_memory_count > 0)::integer AS treatment_memory_hit_event_count,
            b.evaluation_start,
            b.evaluation_end,
            COUNT(*) FILTER (
                WHERE er.treatment_memory_maximum_source_event_time IS NOT NULL
                  AND er.treatment_memory_maximum_source_event_time >= b.evaluation_start
            )::integer AS treatment_memory_source_not_before_test_count,
            COUNT(*) FILTER (
                WHERE er.treatment_memory_source_time_missing_count > 0
            )::integer AS treatment_memory_source_time_missing_event_count,
            COUNT(*) FILTER (
                WHERE er.treatment_memory_source_from_evaluated_run_count > 0
            )::integer AS treatment_memory_source_from_evaluated_run_event_count,
            COUNT(*) FILTER (
                WHERE er.treatment_memory_exact_source_duplicate
            )::integer AS treatment_memory_exact_source_duplicate_event_count
        FROM bounds b
        LEFT JOIN evaluation_rows er ON true
        GROUP BY b.evaluation_start, b.evaluation_end
    ),
    fingerprints AS (
        SELECT md5(COALESCE(string_agg(
            COALESCE(sequence_number::text, '') || ':' ||
            COALESCE(event_id::text, '') || ':' ||
            COALESCE(to_char(event_time AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US'), '') || ':' ||
            COALESCE(application_key, '') || ':' ||
            COALESCE(listener_key, '') || ':' ||
            COALESCE(rule_id, '') || ':' ||
            COALESCE(rule_group, '') || ':' ||
            COALESCE(content_hash, '') || ':' ||
            COALESCE(baseline_triage_result_id::text, '') || ':' ||
            COALESCE(baseline_prediction, '') || ':' ||
            COALESCE(treatment_triage_result_id::text, '') || ':' ||
            COALESCE(treatment_prediction, '') || ':' ||
            COALESCE(ground_truth_label, 'UNRESOLVED') || ':' ||
            COALESCE(ground_truth_validation_ids::text, '[]') || ':' ||
            COALESCE(treatment_memory_ids::text, '[]') || ':' ||
            COALESCE(treatment_memory_source_run_ids::text, '[]') || ':' ||
            COALESCE(to_char(treatment_memory_minimum_source_event_time AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US'), '') || ':' ||
            COALESCE(to_char(treatment_memory_maximum_source_event_time AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US'), '') || ':' ||
            treatment_memory_source_time_missing_count::text || ':' ||
            treatment_memory_source_from_evaluated_run_count::text || ':' ||
            treatment_memory_exact_source_duplicate::text,
            ',' ORDER BY sequence_number
        ), '')) AS dataset_fingerprint
        FROM evaluation_rows
    )
    SELECT jsonb_build_object(
        'schemaVersion', 1,
        'generatedAt', now(),
        'minimumGroundTruthVotes', p_minimum_ground_truth_votes,
        'baselineRun', jsonb_build_object(
            'experimentRunId', v_baseline.experiment_run_id,
            'runName', v_baseline.run_name,
            'memoryEnabled', v_baseline.memory_enabled,
            'status', v_baseline.status,
            'modelProvider', v_baseline.model_provider,
            'modelName', v_baseline.model_name,
            'modelVersion', v_baseline.model_version,
            'promptVersion', v_baseline.prompt_version,
            'configuration', v_baseline.configuration
        ),
        'treatmentRun', jsonb_build_object(
            'experimentRunId', v_treatment.experiment_run_id,
            'runName', v_treatment.run_name,
            'memoryEnabled', v_treatment.memory_enabled,
            'status', v_treatment.status,
            'modelProvider', v_treatment.model_provider,
            'modelName', v_treatment.model_name,
            'modelVersion', v_treatment.model_version,
            'promptVersion', v_treatment.prompt_version,
            'configuration', v_treatment.configuration
        ),
        'pairing', jsonb_build_object(
            'baselineDefinitionFound', EXISTS(SELECT 1 FROM baseline_definition),
            'treatmentDefinitionFound', EXISTS(SELECT 1 FROM treatment_definition),
            'treatmentClonedFromBaseline', COALESCE(
                (SELECT source_experiment_run_id = p_baseline_experiment_run_id
                 FROM treatment_definition),
                false
            ),
            'cohortFingerprintMatch', COALESCE(
                (SELECT bd.cohort_fingerprint = td.cohort_fingerprint
                 FROM baseline_definition bd CROSS JOIN treatment_definition td),
                false
            ),
            'contextFingerprintMatch', COALESCE(
                (SELECT bd.context_fingerprint = td.context_fingerprint
                 FROM baseline_definition bd CROSS JOIN treatment_definition td),
                false
            ),
            'conditionFingerprintMatch', COALESCE(
                (SELECT bd.condition_fingerprint = td.condition_fingerprint
                 FROM baseline_definition bd CROSS JOIN treatment_definition td),
                false
            ),
            'cohortFingerprint', (SELECT cohort_fingerprint FROM baseline_definition),
            'contextFingerprint', (SELECT context_fingerprint FROM baseline_definition),
            'conditionFingerprint', (SELECT condition_fingerprint FROM baseline_definition)
        ),
        'counts', jsonb_build_object(
            'cohortSize', aggregate.cohort_size,
            'cohortMismatchCount', aggregate.cohort_mismatch_count,
            'missingBaselineResultCount', aggregate.missing_baseline_result_count,
            'missingTreatmentResultCount', aggregate.missing_treatment_result_count,
            'unresolvedGroundTruthCount', aggregate.unresolved_ground_truth_count,
            'adjudicatedCount', aggregate.adjudicated_count,
            'consensusCount', aggregate.consensus_count,
            'singleExpertCount', aggregate.single_expert_count,
            'baselineMemoryRetrievalCount', aggregate.baseline_memory_retrieval_count,
            'treatmentMemoryRetrievalCount', aggregate.treatment_memory_retrieval_count,
            'treatmentMemoryHitEventCount', aggregate.treatment_memory_hit_event_count,
            'evaluationStart', aggregate.evaluation_start,
            'evaluationEnd', aggregate.evaluation_end,
            'treatmentMemorySourceNotBeforeTestCount', aggregate.treatment_memory_source_not_before_test_count,
            'treatmentMemorySourceTimeMissingEventCount', aggregate.treatment_memory_source_time_missing_event_count,
            'treatmentMemorySourceFromEvaluatedRunEventCount', aggregate.treatment_memory_source_from_evaluated_run_event_count,
            'treatmentMemoryExactSourceDuplicateEventCount', aggregate.treatment_memory_exact_source_duplicate_event_count
        ),
        'datasetFingerprint', fingerprints.dataset_fingerprint,
        'rows', COALESCE(
            (SELECT jsonb_agg(
                jsonb_build_object(
                    'sequenceNumber', er.sequence_number,
                    'eventId', er.event_id,
                    'cohortMismatch', er.cohort_mismatch,
                    'eventTime', er.event_time,
                    'monthBucket', er.month_bucket,
                    'applicationKey', er.application_key,
                    'listenerKey', er.listener_key,
                    'ruleId', er.rule_id,
                    'ruleGroup', er.rule_group,
                    'contentHash', er.content_hash,
                    'clusterKey', er.cluster_key,
                    'groundTruthLabel', er.ground_truth_label,
                    'groundTruthSource', er.ground_truth_source,
                    'groundTruthValidationIds', er.ground_truth_validation_ids,
                    'groundTruthVotes', er.ground_truth_votes,
                    'groundTruthVoteCount', er.ground_truth_vote_count,
                    'adjudicationCount', er.adjudication_count,
                    'baselineTriageResultId', er.baseline_triage_result_id,
                    'baselinePrediction', er.baseline_prediction,
                    'baselineInputTokens', er.baseline_input_tokens,
                    'baselineOutputTokens', er.baseline_output_tokens,
                    'baselineLatencyMs', er.baseline_latency_ms,
                    'baselineMemoryCount', er.baseline_memory_count,
                    'baselineMemoryIds', er.baseline_memory_ids,
                    'treatmentTriageResultId', er.treatment_triage_result_id,
                    'treatmentPrediction', er.treatment_prediction,
                    'treatmentInputTokens', er.treatment_input_tokens,
                    'treatmentOutputTokens', er.treatment_output_tokens,
                    'treatmentLatencyMs', er.treatment_latency_ms,
                    'treatmentMemoryCount', er.treatment_memory_count,
                    'treatmentMemoryIds', er.treatment_memory_ids,
                    'treatmentMemorySourceRunIds', er.treatment_memory_source_run_ids,
                    'treatmentMemoryMinimumSourceEventTime', er.treatment_memory_minimum_source_event_time,
                    'treatmentMemoryMaximumSourceEventTime', er.treatment_memory_maximum_source_event_time,
                    'treatmentMemorySourceTimeMissingCount', er.treatment_memory_source_time_missing_count,
                    'treatmentMemorySourceFromEvaluatedRunCount', er.treatment_memory_source_from_evaluated_run_count,
                    'treatmentMemoryExactSourceDuplicate', er.treatment_memory_exact_source_duplicate
                ) ORDER BY er.sequence_number
            ) FROM evaluation_rows er),
            '[]'::jsonb
        )
    )
    INTO v_result
    FROM aggregate
    CROSS JOIN fingerprints;

    RETURN v_result;
END;
$function$;

REVOKE ALL ON FUNCTION public.build_paired_evaluation_dataset(bigint, bigint, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.build_paired_evaluation_dataset(bigint, bigint, integer)
TO waf_triage_agent;

CREATE OR REPLACE FUNCTION public.persist_paired_evaluation(
    p_payload jsonb,
    p_event_rows jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
AS $function$
DECLARE
    v_input_fingerprint text;
    v_evaluation_id bigint;
    v_action text;
    v_expected_count integer;
    v_inserted_count integer;
    v_current_dataset jsonb;
    v_current_counts jsonb;
    v_current_pairing jsonb;
    v_expected_event_rows jsonb;
    v_protocol text;
BEGIN
    IF p_payload IS NULL OR jsonb_typeof(p_payload) <> 'object' THEN
        RAISE EXCEPTION 'evaluation payload must be a JSON object';
    END IF;
    IF p_event_rows IS NULL OR jsonb_typeof(p_event_rows) <> 'array' THEN
        RAISE EXCEPTION 'evaluation event rows must be a JSON array';
    END IF;

    v_expected_count := jsonb_array_length(p_event_rows);
    IF v_expected_count <= 0 THEN
        RAISE EXCEPTION 'evaluation event rows must not be empty';
    END IF;

    IF COALESCE((p_payload->>'evaluatedEventCount')::integer, 0) <> v_expected_count THEN
        RAISE EXCEPTION 'evaluation payload count does not match event rows';
    END IF;

    v_protocol := p_payload->>'protocol';
    IF v_protocol IS NULL OR v_protocol NOT IN ('TEMPORAL_HOLDOUT_FROZEN_MEMORY', 'ONLINE_PREQUENTIAL') THEN
        RAISE EXCEPTION 'unsupported evaluation protocol %', v_protocol;
    END IF;

    v_current_dataset := public.build_paired_evaluation_dataset(
        (p_payload->>'baselineExperimentRunId')::bigint,
        (p_payload->>'treatmentExperimentRunId')::bigint,
        (p_payload->>'minimumGroundTruthVotes')::integer
    );
    v_current_counts := v_current_dataset->'counts';
    v_current_pairing := v_current_dataset->'pairing';

    IF v_current_dataset->>'datasetFingerprint'
       IS DISTINCT FROM p_payload->>'datasetFingerprint' THEN
        RAISE EXCEPTION 'evaluation dataset changed between computation and persistence';
    END IF;
    IF v_current_dataset->'baselineRun'->>'status' <> 'COMPLETED'
       OR v_current_dataset->'treatmentRun'->>'status' <> 'COMPLETED' THEN
        RAISE EXCEPTION 'both experiment runs must be COMPLETED before evaluation persistence';
    END IF;
    IF COALESCE((v_current_dataset->'baselineRun'->>'memoryEnabled')::boolean, true)
       OR NOT COALESCE((v_current_dataset->'treatmentRun'->>'memoryEnabled')::boolean, false) THEN
        RAISE EXCEPTION 'evaluation requires a memory-disabled baseline and memory-enabled treatment';
    END IF;
    IF NOT COALESCE((v_current_pairing->>'baselineDefinitionFound')::boolean, false)
       OR NOT COALESCE((v_current_pairing->>'treatmentDefinitionFound')::boolean, false)
       OR NOT COALESCE((v_current_pairing->>'treatmentClonedFromBaseline')::boolean, false)
       OR NOT COALESCE((v_current_pairing->>'cohortFingerprintMatch')::boolean, false)
       OR NOT COALESCE((v_current_pairing->>'contextFingerprintMatch')::boolean, false)
       OR NOT COALESCE((v_current_pairing->>'conditionFingerprintMatch')::boolean, false) THEN
        RAISE EXCEPTION 'paired experiment provenance is incomplete or inconsistent';
    END IF;
    IF COALESCE((v_current_counts->>'cohortSize')::integer, 0) <> v_expected_count
       OR COALESCE((v_current_counts->>'cohortMismatchCount')::integer, 0) <> 0
       OR COALESCE((v_current_counts->>'missingBaselineResultCount')::integer, 0) <> 0
       OR COALESCE((v_current_counts->>'missingTreatmentResultCount')::integer, 0) <> 0
       OR COALESCE((v_current_counts->>'unresolvedGroundTruthCount')::integer, 0) <> 0
       OR COALESCE((v_current_counts->>'baselineMemoryRetrievalCount')::integer, 0) <> 0 THEN
        RAISE EXCEPTION 'paired experiment is not ready for final evaluation persistence';
    END IF;
    IF v_protocol = 'TEMPORAL_HOLDOUT_FROZEN_MEMORY' AND (
        COALESCE((v_current_counts->>'treatmentMemorySourceNotBeforeTestCount')::integer, 0) <> 0
        OR COALESCE((v_current_counts->>'treatmentMemorySourceTimeMissingEventCount')::integer, 0) <> 0
        OR COALESCE((v_current_counts->>'treatmentMemorySourceFromEvaluatedRunEventCount')::integer, 0) <> 0
    ) THEN
        RAISE EXCEPTION 'frozen-memory temporal holdout contains treatment memory leakage';
    END IF;

    SELECT COALESCE(
        jsonb_agg(
            jsonb_build_object(
                'event_id', row_json->'eventId',
                'sequence_number', row_json->'sequenceNumber',
                'event_time', row_json->'eventTime',
                'month_bucket', row_json->'monthBucket',
                'application_key', row_json->'applicationKey',
                'listener_key', row_json->'listenerKey',
                'rule_id', row_json->'ruleId',
                'rule_group', row_json->'ruleGroup',
                'content_hash', row_json->'contentHash',
                'cluster_key', row_json->'clusterKey',
                'ground_truth_label', row_json->'groundTruthLabel',
                'ground_truth_source', row_json->'groundTruthSource',
                'ground_truth_validation_ids', row_json->'groundTruthValidationIds',
                'ground_truth_votes', row_json->'groundTruthVotes',
                'ground_truth_vote_count', row_json->'groundTruthVoteCount',
                'adjudication_count', row_json->'adjudicationCount',
                'baseline_triage_result_id', row_json->'baselineTriageResultId',
                'baseline_prediction', row_json->'baselinePrediction',
                'baseline_correct', (row_json->>'baselinePrediction') = (row_json->>'groundTruthLabel'),
                'baseline_input_tokens', row_json->'baselineInputTokens',
                'baseline_output_tokens', row_json->'baselineOutputTokens',
                'baseline_latency_ms', row_json->'baselineLatencyMs',
                'baseline_memory_ids', row_json->'baselineMemoryIds',
                'treatment_triage_result_id', row_json->'treatmentTriageResultId',
                'treatment_prediction', row_json->'treatmentPrediction',
                'treatment_correct', (row_json->>'treatmentPrediction') = (row_json->>'groundTruthLabel'),
                'treatment_input_tokens', row_json->'treatmentInputTokens',
                'treatment_output_tokens', row_json->'treatmentOutputTokens',
                'treatment_latency_ms', row_json->'treatmentLatencyMs',
                'treatment_memory_ids', row_json->'treatmentMemoryIds',
                'treatment_memory_source_run_ids', row_json->'treatmentMemorySourceRunIds',
                'treatment_memory_minimum_source_event_time', row_json->'treatmentMemoryMinimumSourceEventTime',
                'treatment_memory_maximum_source_event_time', row_json->'treatmentMemoryMaximumSourceEventTime',
                'treatment_memory_source_time_missing_count', row_json->'treatmentMemorySourceTimeMissingCount',
                'treatment_memory_source_from_evaluated_run_count', row_json->'treatmentMemorySourceFromEvaluatedRunCount',
                'treatment_memory_exact_source_duplicate', row_json->'treatmentMemoryExactSourceDuplicate'
            )
            ORDER BY (row_json->>'sequenceNumber')::integer
        ),
        '[]'::jsonb
    )
    INTO v_expected_event_rows
    FROM jsonb_array_elements(v_current_dataset->'rows') row_json;

    IF v_expected_event_rows IS DISTINCT FROM p_event_rows THEN
        RAISE EXCEPTION 'evaluation event rows do not match the current paired dataset';
    END IF;

    v_input_fingerprint := md5(jsonb_build_object(
        'datasetFingerprint', p_payload->>'datasetFingerprint',
        'baselineExperimentRunId', p_payload->>'baselineExperimentRunId',
        'treatmentExperimentRunId', p_payload->>'treatmentExperimentRunId',
        'protocol', p_payload->>'protocol',
        'metricAlgorithmVersion', p_payload->>'metricAlgorithmVersion',
        'minimumGroundTruthVotes', p_payload->>'minimumGroundTruthVotes',
        'bootstrapIterations', p_payload->>'bootstrapIterations',
        'bootstrapSeed', p_payload->>'bootstrapSeed',
        'minimumGroupSize', p_payload->>'minimumGroupSize',
        'sourceRevision', COALESCE(p_payload->>'sourceRevision', ''),
        'parameters', COALESCE(p_payload->'parameters', '{}'::jsonb),
        'metrics', p_payload->'metrics',
        'pairedComparison', p_payload->'pairedComparison',
        'strata', p_payload->'strata',
        'operational', p_payload->'operational',
        'groundTruthSummary', p_payload->'groundTruthSummary',
        'eventRows', p_event_rows
    )::text);

    PERFORM pg_advisory_xact_lock(hashtextextended('wf07:' || v_input_fingerprint, 0));

    SELECT ee.evaluation_id
    INTO v_evaluation_id
    FROM public.experiment_evaluation ee
    WHERE ee.input_fingerprint = v_input_fingerprint;

    IF FOUND THEN
        v_action := 'EXISTING';
    ELSE
        INSERT INTO public.experiment_evaluation (
            evaluation_name,
            baseline_experiment_run_id,
            treatment_experiment_run_id,
            protocol,
            metric_algorithm_version,
            ground_truth_policy,
            minimum_ground_truth_votes,
            bootstrap_iterations,
            bootstrap_seed,
            minimum_group_size,
            dataset_fingerprint,
            input_fingerprint,
            source_revision,
            parameters,
            metrics,
            paired_comparison,
            strata,
            operational,
            ground_truth_summary,
            evaluated_event_count
        )
        VALUES (
            btrim(p_payload->>'evaluationName'),
            (p_payload->>'baselineExperimentRunId')::bigint,
            (p_payload->>'treatmentExperimentRunId')::bigint,
            p_payload->>'protocol',
            p_payload->>'metricAlgorithmVersion',
            p_payload->>'groundTruthPolicy',
            (p_payload->>'minimumGroundTruthVotes')::integer,
            (p_payload->>'bootstrapIterations')::integer,
            (p_payload->>'bootstrapSeed')::bigint,
            (p_payload->>'minimumGroupSize')::integer,
            p_payload->>'datasetFingerprint',
            v_input_fingerprint,
            NULLIF(btrim(COALESCE(p_payload->>'sourceRevision', '')), ''),
            COALESCE(p_payload->'parameters', '{}'::jsonb),
            p_payload->'metrics',
            p_payload->'pairedComparison',
            p_payload->'strata',
            p_payload->'operational',
            p_payload->'groundTruthSummary',
            v_expected_count
        )
        RETURNING evaluation_id INTO v_evaluation_id;

        INSERT INTO public.experiment_evaluation_event (
            evaluation_id,
            event_id,
            sequence_number,
            event_time,
            month_bucket,
            application_key,
            listener_key,
            rule_id,
            rule_group,
            content_hash,
            cluster_key,
            ground_truth_label,
            ground_truth_source,
            ground_truth_validation_ids,
            ground_truth_votes,
            ground_truth_vote_count,
            adjudication_count,
            baseline_triage_result_id,
            baseline_prediction,
            baseline_correct,
            baseline_input_tokens,
            baseline_output_tokens,
            baseline_latency_ms,
            baseline_memory_ids,
            treatment_triage_result_id,
            treatment_prediction,
            treatment_correct,
            treatment_input_tokens,
            treatment_output_tokens,
            treatment_latency_ms,
            treatment_memory_ids,
            treatment_memory_source_run_ids,
            treatment_memory_minimum_source_event_time,
            treatment_memory_maximum_source_event_time,
            treatment_memory_source_time_missing_count,
            treatment_memory_source_from_evaluated_run_count,
            treatment_memory_exact_source_duplicate
        )
        SELECT
            v_evaluation_id,
            row_data.event_id,
            row_data.sequence_number,
            row_data.event_time,
            row_data.month_bucket,
            row_data.application_key,
            row_data.listener_key,
            row_data.rule_id,
            row_data.rule_group,
            row_data.content_hash,
            row_data.cluster_key,
            row_data.ground_truth_label,
            row_data.ground_truth_source,
            COALESCE(row_data.ground_truth_validation_ids, '[]'::jsonb),
            COALESCE(row_data.ground_truth_votes, '[]'::jsonb),
            COALESCE(row_data.ground_truth_vote_count, 0),
            COALESCE(row_data.adjudication_count, 0),
            row_data.baseline_triage_result_id,
            row_data.baseline_prediction,
            row_data.baseline_correct,
            row_data.baseline_input_tokens,
            row_data.baseline_output_tokens,
            row_data.baseline_latency_ms,
            COALESCE(row_data.baseline_memory_ids, '[]'::jsonb),
            row_data.treatment_triage_result_id,
            row_data.treatment_prediction,
            row_data.treatment_correct,
            row_data.treatment_input_tokens,
            row_data.treatment_output_tokens,
            row_data.treatment_latency_ms,
            COALESCE(row_data.treatment_memory_ids, '[]'::jsonb),
            COALESCE(row_data.treatment_memory_source_run_ids, '[]'::jsonb),
            row_data.treatment_memory_minimum_source_event_time,
            row_data.treatment_memory_maximum_source_event_time,
            COALESCE(row_data.treatment_memory_source_time_missing_count, 0),
            COALESCE(row_data.treatment_memory_source_from_evaluated_run_count, 0),
            COALESCE(row_data.treatment_memory_exact_source_duplicate, false)
        FROM jsonb_to_recordset(p_event_rows) AS row_data (
            event_id bigint,
            sequence_number integer,
            event_time timestamptz,
            month_bucket date,
            application_key text,
            listener_key text,
            rule_id text,
            rule_group text,
            content_hash text,
            cluster_key text,
            ground_truth_label text,
            ground_truth_source text,
            ground_truth_validation_ids jsonb,
            ground_truth_votes jsonb,
            ground_truth_vote_count integer,
            adjudication_count integer,
            baseline_triage_result_id bigint,
            baseline_prediction text,
            baseline_correct boolean,
            baseline_input_tokens integer,
            baseline_output_tokens integer,
            baseline_latency_ms integer,
            baseline_memory_ids jsonb,
            treatment_triage_result_id bigint,
            treatment_prediction text,
            treatment_correct boolean,
            treatment_input_tokens integer,
            treatment_output_tokens integer,
            treatment_latency_ms integer,
            treatment_memory_ids jsonb,
            treatment_memory_source_run_ids jsonb,
            treatment_memory_minimum_source_event_time timestamptz,
            treatment_memory_maximum_source_event_time timestamptz,
            treatment_memory_source_time_missing_count integer,
            treatment_memory_source_from_evaluated_run_count integer,
            treatment_memory_exact_source_duplicate boolean
        );

        GET DIAGNOSTICS v_inserted_count = ROW_COUNT;
        IF v_inserted_count <> v_expected_count THEN
            RAISE EXCEPTION
                'evaluation event insert count % does not match expected %',
                v_inserted_count,
                v_expected_count;
        END IF;

        v_action := 'CREATED';
    END IF;

    RETURN jsonb_build_object(
        'evaluationId', v_evaluation_id,
        'evaluationAction', v_action,
        'inputFingerprint', v_input_fingerprint,
        'evaluatedEventCount', v_expected_count,
        'createdAt', (
            SELECT created_at
            FROM public.experiment_evaluation
            WHERE evaluation_id = v_evaluation_id
        )
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.persist_paired_evaluation(jsonb, jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.persist_paired_evaluation(jsonb, jsonb)
TO waf_triage_agent;

DO $grant_reader$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'thesis_ai_reader') THEN
        EXECUTE 'GRANT SELECT ON public.experiment_evaluation TO thesis_ai_reader';
        EXECUTE 'GRANT SELECT ON public.experiment_evaluation_event TO thesis_ai_reader';
    END IF;
END;
$grant_reader$;

INSERT INTO public.schema_migration (version, description)
VALUES (6, 'Add reproducible paired WF-07 evaluation snapshots and event-level metrics')
ON CONFLICT (version) DO NOTHING;

COMMIT;
