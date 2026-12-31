\set ON_ERROR_STOP on
-- Read-only verification of the evidence index against the research database.
-- Does not import labels, execute an LLM, recreate an evaluation, or alter reviews.
BEGIN TRANSACTION READ ONLY;
SET LOCAL TIME ZONE 'UTC';

-- E02: frozen RQ1 configuration. Parameters include immutable run snapshots.
SELECT evaluation_id, evaluation_name, created_at, protocol,
       metric_algorithm_version, bootstrap_iterations, bootstrap_seed,
       dataset_fingerprint, input_fingerprint, source_revision, parameters
FROM public.experiment_evaluation
WHERE evaluation_id IN (2, 3)
ORDER BY evaluation_id;

-- E03: historical schema phase through the final RQ2 batch (later migrations excluded).
SELECT version, description, applied_at
FROM public.schema_migration
WHERE version BETWEEN 1 AND 17
ORDER BY version;

-- E04: frozen batch identity and timestamps.
SELECT rq2_exclusion_batch_id, batch_name, evaluation_ids, excluded_event_ids,
       source_revision, batch_runner_revision, rule_set_version, expected_item_count,
       cohort_fingerprint, created_at, started_at, completed_at
FROM public.rq2_exclusion_batch
WHERE batch_name = 'RQ2-FINAL-JULY-AUGUST-2026';

-- E04: development outputs that predate creation of the final batch.
WITH final_batch AS (
    SELECT * FROM public.rq2_exclusion_batch
    WHERE batch_name = 'RQ2-FINAL-JULY-AUGUST-2026'
), excluded AS (
    SELECT b.created_at AS batch_created_at,
           unnest(b.excluded_event_ids) AS event_id
    FROM final_batch b
)
SELECT e.event_id, e.event_time, e.application_key, e.rule_id, e.rule_group,
       count(r.exclusion_recommendation_id) AS prior_output_count,
       min(r.created_at) AS first_development_output_at,
       max(r.created_at) AS last_development_output_at
FROM excluded x
JOIN public.waf_event e ON e.event_id = x.event_id
LEFT JOIN public.exclusion_recommendation r
  ON r.event_id = x.event_id AND r.created_at < x.batch_created_at
GROUP BY e.event_id, e.event_time, e.application_key, e.rule_id, e.rule_group
ORDER BY e.event_id;

-- E04: parent reference-benign population and final member count.
SELECT count(*) AS parent_reference_benign_count
FROM public.experiment_evaluation_event
WHERE evaluation_id IN (2, 3) AND ground_truth_label = 'FALSE_POSITIVE';

SELECT b.batch_name, cardinality(b.excluded_event_ids) AS excluded_count,
       b.expected_item_count, count(i.event_id) AS actual_batch_members
FROM public.rq2_exclusion_batch b
LEFT JOIN public.rq2_exclusion_batch_item i
  ON i.rq2_exclusion_batch_id = b.rq2_exclusion_batch_id
WHERE b.batch_name = 'RQ2-FINAL-JULY-AUGUST-2026'
GROUP BY b.batch_name, b.excluded_event_ids, b.expected_item_count;

-- Reference provenance selected by the historical snapshots, not newly resolved votes.
SELECT e.evaluation_id, e.ground_truth_source,
       v.vote->>'analystKey' AS recorded_analyst_or_import_key,
       v.vote->>'purpose' AS recorded_purpose,
       count(DISTINCT e.event_id) AS events
FROM public.experiment_evaluation_event e
CROSS JOIN LATERAL jsonb_array_elements(e.ground_truth_votes) AS v(vote)
WHERE e.evaluation_id IN (2, 3)
GROUP BY e.evaluation_id, e.ground_truth_source,
         v.vote->>'analystKey', v.vote->>'purpose'
ORDER BY e.evaluation_id, e.ground_truth_source, recorded_analyst_or_import_key;

-- E06: selected immutable predictions and the memory IDs recorded with the evaluation.
SELECT e.evaluation_id, e.event_id, e.application_key, e.rule_id,
       e.ground_truth_label, e.ground_truth_validation_ids, e.ground_truth_votes,
       e.baseline_prediction, e.treatment_prediction,
       b.rationale AS baseline_rationale, t.rationale AS treatment_rationale,
       e.treatment_memory_ids,
       coalesce(mem.items, '[]'::jsonb) AS retrieved_memory
FROM public.experiment_evaluation_event e
JOIN public.triage_result b ON b.triage_result_id = e.baseline_triage_result_id
JOIN public.triage_result t ON t.triage_result_id = e.treatment_triage_result_id
LEFT JOIN LATERAL (
    SELECT jsonb_agg(jsonb_build_object(
        'memory_id', m.memory_id, 'memory_fact', m.fact,
        'application_key', m.application_key, 'rule_id', m.rule_id,
        'retrieval_rank', mr.retrieval_rank, 'retrieval_method', mr.retrieval_method
    ) ORDER BY mr.retrieval_rank, m.memory_id) AS items
    FROM jsonb_array_elements_text(e.treatment_memory_ids) AS frozen(memory_id)
    JOIN public.memory_item m ON m.memory_id = frozen.memory_id::bigint
    LEFT JOIN public.memory_retrieval mr
      ON mr.memory_id = m.memory_id AND mr.triage_result_id = e.treatment_triage_result_id
) mem ON true
WHERE e.evaluation_id = 2 AND e.event_id IN (207, 317, 212)
ORDER BY CASE e.event_id WHEN 207 THEN 1 WHEN 317 THEN 2 ELSE 3 END;

ROLLBACK;
