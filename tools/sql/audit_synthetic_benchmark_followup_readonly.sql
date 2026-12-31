\set ON_ERROR_STOP on
\pset pager off
\echo ============================================================
\echo SYNTHETIC BENCHMARK -- TARGETED PROVENANCE AUDIT V2
\echo ============================================================
\echo Read-only: June feedback multiplicity, memory creation, and
\echo June-signature recurrence in July/August paired outcomes.
\echo No analyst keys, raw payloads, or comments are printed.

BEGIN TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY;

\echo
\echo [01] June event coverage and feedback multiplicity
WITH june AS (
    SELECT event_id FROM public.experiment_run_event WHERE experiment_run_id = 1
), feedback_by_event AS (
    SELECT j.event_id,
           COUNT(av.analyst_validation_id) AS feedback_rows,
           COUNT(DISTINCT av.classification) AS distinct_classifications,
           COUNT(DISTINCT av.analyst_key) AS distinct_analyst_keys,
           COUNT(*) FILTER (WHERE av.reusable_knowledge IS TRUE) AS reusable_rows
    FROM june j
    LEFT JOIN public.analyst_validation av
      ON av.event_id = j.event_id AND av.validation_purpose = 'FEEDBACK'
    GROUP BY j.event_id
)
SELECT COUNT(*) AS june_events,
       SUM(feedback_rows) AS feedback_rows,
       COUNT(*) FILTER (WHERE feedback_rows = 0) AS events_without_feedback,
       COUNT(*) FILTER (WHERE feedback_rows > 1) AS events_with_multiple_feedback,
       SUM(GREATEST(feedback_rows - 1, 0)) AS feedback_rows_beyond_first_per_event,
       COUNT(*) FILTER (WHERE distinct_classifications > 1) AS events_with_conflicting_feedback_labels,
       COUNT(*) FILTER (WHERE distinct_analyst_keys > 1) AS events_with_multiple_analyst_keys,
       SUM(reusable_rows) AS reusable_feedback_rows
FROM feedback_by_event;

\echo
\echo [02] Event IDs requiring June feedback review (no request data)
WITH june AS (
    SELECT event_id FROM public.experiment_run_event WHERE experiment_run_id = 1
), feedback_by_event AS (
    SELECT j.event_id,
           COUNT(av.analyst_validation_id) AS feedback_rows,
           COUNT(DISTINCT av.classification) AS distinct_classifications,
           STRING_AGG(DISTINCT av.classification, ' | ' ORDER BY av.classification) AS classifications,
           COUNT(DISTINCT av.analyst_key) AS distinct_analyst_keys,
           COUNT(DISTINCT av.triage_result_id) AS referenced_triage_results,
           COUNT(*) FILTER (WHERE av.reusable_knowledge IS TRUE) AS reusable_rows,
           MIN(av.validated_at) AS first_feedback_recorded_at,
           MAX(av.validated_at) AS last_feedback_recorded_at
    FROM june j
    LEFT JOIN public.analyst_validation av
      ON av.event_id = j.event_id AND av.validation_purpose = 'FEEDBACK'
    GROUP BY j.event_id
)
SELECT event_id, feedback_rows, distinct_classifications, classifications,
       distinct_analyst_keys, referenced_triage_results, reusable_rows,
       first_feedback_recorded_at, last_feedback_recorded_at
FROM feedback_by_event
WHERE feedback_rows <> 1 OR distinct_classifications <> 1
ORDER BY feedback_rows DESC, event_id
LIMIT 100;

\echo
\echo [03] Masked June feedback source keys (hash prefix only)
SELECT LEFT(md5(av.analyst_key), 12) AS analyst_key_hash_prefix,
       av.classification,
       COUNT(*) AS feedback_rows,
       COUNT(DISTINCT av.event_id) AS events,
       COUNT(*) FILTER (WHERE av.reusable_knowledge) AS reusable_rows,
       MIN(av.validated_at) AS first_recorded_at,
       MAX(av.validated_at) AS last_recorded_at
FROM public.experiment_run_event ere
JOIN public.analyst_validation av
  ON av.event_id = ere.event_id AND av.validation_purpose = 'FEEDBACK'
WHERE ere.experiment_run_id = 1
GROUP BY 1, av.classification
ORDER BY analyst_key_hash_prefix, av.classification;

\echo
\echo [04] Lifecycle of June reusable feedback and associated memory items
WITH june_feedback AS (
    SELECT av.analyst_validation_id, av.reusable_knowledge
    FROM public.experiment_run_event ere
    JOIN public.analyst_validation av
      ON av.event_id = ere.event_id AND av.validation_purpose = 'FEEDBACK'
    WHERE ere.experiment_run_id = 1
), memory_per_feedback AS (
    SELECT mi.source_validation_id,
           COUNT(*) AS memory_total,
           COUNT(*) FILTER (WHERE mi.status = 'VALIDATED') AS memory_validated,
           COUNT(*) FILTER (WHERE EXISTS (
               SELECT 1 FROM public.memory_retrieval mr
               JOIN public.triage_result tr
                 ON tr.triage_result_id = mr.triage_result_id
               WHERE mr.memory_id = mi.memory_id
                 AND tr.experiment_run_id IN (3, 5)
                 AND tr.attempt_number = 1
           )) AS memory_retrieved
    FROM public.memory_item mi
    GROUP BY mi.source_validation_id
)
SELECT COUNT(*) AS june_feedback_records,
       COUNT(*) FILTER (WHERE jf.reusable_knowledge) AS reusable_feedback_records,
       COUNT(*) FILTER (WHERE jf.reusable_knowledge AND COALESCE(m.memory_total, 0) = 0)
         AS reusable_feedback_without_memory,
       COUNT(*) FILTER (WHERE NOT jf.reusable_knowledge AND COALESCE(m.memory_total, 0) > 0)
         AS nonreusable_feedback_with_memory,
       COALESCE(SUM(m.memory_total), 0) AS memory_items_from_june_feedback,
       COALESCE(SUM(m.memory_validated), 0) AS currently_validated_memory_items,
       COALESCE(SUM(m.memory_retrieved), 0) AS memory_items_retrieved_in_evaluations
FROM june_feedback jf
LEFT JOIN memory_per_feedback m
  ON m.source_validation_id = jf.analyst_validation_id;

\echo
\echo [05] Feedback/memory creation chronology vs. first treatment inference
WITH first_treatment AS (
    SELECT MIN(created_at) AS first_treatment_inference_at
    FROM public.triage_result
    WHERE experiment_run_id IN (3, 5) AND attempt_number = 1
), used_memory AS (
    SELECT DISTINCT mi.memory_id, mi.created_at AS memory_created_at,
           av.validated_at AS feedback_recorded_at,
           ev.event_time AS source_event_time
    FROM public.memory_retrieval mr
    JOIN public.triage_result tr ON tr.triage_result_id = mr.triage_result_id
    JOIN public.memory_item mi ON mi.memory_id = mr.memory_id
    JOIN public.analyst_validation av
      ON av.analyst_validation_id = mi.source_validation_id
    JOIN public.waf_event ev ON ev.event_id = av.event_id
    WHERE tr.experiment_run_id IN (3, 5) AND tr.attempt_number = 1
)
SELECT COUNT(*) AS distinct_used_memories,
       MIN(u.source_event_time) AS earliest_source_event,
       MAX(u.source_event_time) AS latest_source_event,
       MIN(u.feedback_recorded_at) AS earliest_feedback_recorded,
       MAX(u.feedback_recorded_at) AS latest_feedback_recorded,
       MIN(u.memory_created_at) AS earliest_memory_created,
       MAX(u.memory_created_at) AS latest_memory_created,
       MIN(t.first_treatment_inference_at) AS first_treatment_inference,
       COUNT(*) FILTER (WHERE u.feedback_recorded_at > u.memory_created_at)
         AS feedback_recorded_after_memory_creation,
       COUNT(*) FILTER (WHERE u.memory_created_at >= t.first_treatment_inference_at)
         AS memories_not_created_before_first_treatment_inference
FROM used_memory u
CROSS JOIN first_treatment t;

\echo
\echo [06] Recurring June signatures vs. held-out paired outcomes
\echo Signature = (rule_id, application_key, URI path, match_variable).
\echo Seen-in-June is not equivalent to an exact duplicate or a known label.
WITH june_signatures AS (
    SELECT DISTINCT ev.rule_id, ev.application_key,
           split_part(COALESCE(ev.request_uri, ''), '?', 1) AS request_path,
           ev.match_variable
    FROM public.experiment_run_event ere
    JOIN public.waf_event ev ON ev.event_id = ere.event_id
    WHERE ere.experiment_run_id = 1
), heldout AS (
    SELECT ere.experiment_run_id AS baseline_run_id,
           ere.event_id, ev.rule_id, ev.application_key,
           split_part(COALESCE(ev.request_uri, ''), '?', 1) AS request_path,
           ev.match_variable,
           CASE ere.experiment_run_id WHEN 2 THEN 3 WHEN 4 THEN 5 END AS treatment_run_id
    FROM public.experiment_run_event ere
    JOIN public.waf_event ev ON ev.event_id = ere.event_id
    WHERE ere.experiment_run_id IN (2, 4)
), paired AS (
    SELECT h.event_id, gt.classification AS truth,
           b.classification AS baseline_prediction,
           t.classification AS treatment_prediction,
           EXISTS (
             SELECT 1 FROM june_signatures j
             WHERE j.rule_id IS NOT DISTINCT FROM h.rule_id
               AND j.application_key IS NOT DISTINCT FROM h.application_key
               AND j.request_path IS NOT DISTINCT FROM h.request_path
               AND j.match_variable IS NOT DISTINCT FROM h.match_variable
           ) AS signature_seen_in_june,
           EXISTS (
             SELECT 1 FROM public.memory_retrieval mr
             WHERE mr.triage_result_id = t.triage_result_id
           ) AS treatment_memory_hit
    FROM heldout h
    JOIN public.triage_result b
      ON b.event_id = h.event_id
     AND b.experiment_run_id = h.baseline_run_id
     AND b.attempt_number = 1
    JOIN public.triage_result t
      ON t.event_id = h.event_id
     AND t.experiment_run_id = h.treatment_run_id
     AND t.attempt_number = 1
    JOIN public.analyst_validation gt
      ON gt.event_id = h.event_id
     AND gt.validation_purpose = 'GROUND_TRUTH'
     AND gt.analyst_key = 'synthetic-generator-oracle-v1'
)
SELECT CASE WHEN signature_seen_in_june THEN 'SEEN_JUNE_SIGNATURE'
            ELSE 'UNSEEN_JUNE_SIGNATURE' END AS signature_group,
       treatment_memory_hit,
       COUNT(*) AS events,
       COUNT(*) FILTER (WHERE truth = 'TRUE_POSITIVE') AS synthetic_tp_events,
       COUNT(*) FILTER (WHERE truth = 'FALSE_POSITIVE') AS synthetic_fp_events,
       COUNT(*) FILTER (WHERE baseline_prediction = truth) AS baseline_correct,
       COUNT(*) FILTER (WHERE treatment_prediction = truth) AS treatment_correct,
       COUNT(*) FILTER (WHERE baseline_prediction <> truth
                          AND treatment_prediction = truth) AS treatment_only_correct,
       COUNT(*) FILTER (WHERE baseline_prediction = truth
                          AND treatment_prediction <> truth) AS baseline_only_correct,
       COUNT(*) FILTER (WHERE baseline_prediction = 'NEEDS_MANUAL_REVIEW') AS baseline_abstentions,
       COUNT(*) FILTER (WHERE treatment_prediction = 'NEEDS_MANUAL_REVIEW') AS treatment_abstentions
FROM paired
GROUP BY signature_seen_in_june, treatment_memory_hit
ORDER BY signature_group, treatment_memory_hit;

\echo
\echo [07] Completeness check for oracle labels and paired observations
WITH heldout AS (
    SELECT ere.event_id, ere.experiment_run_id AS base_run,
           CASE ere.experiment_run_id WHEN 2 THEN 3 WHEN 4 THEN 5 END AS treat_run
    FROM public.experiment_run_event ere
    WHERE ere.experiment_run_id IN (2, 4)
), evaluation_keys AS (
    SELECT h.event_id,
           (SELECT COUNT(*) FROM public.analyst_validation av
            WHERE av.event_id = h.event_id
              AND av.validation_purpose = 'GROUND_TRUTH'
              AND av.analyst_key = 'synthetic-generator-oracle-v1') AS oracle_votes,
           (SELECT COUNT(*) FROM public.triage_result b
            WHERE b.event_id = h.event_id AND b.experiment_run_id = h.base_run
              AND b.attempt_number = 1) AS baseline_attempts,
           (SELECT COUNT(*) FROM public.triage_result t
            WHERE t.event_id = h.event_id AND t.experiment_run_id = h.treat_run
              AND t.attempt_number = 1) AS treatment_attempts
    FROM heldout h
)
SELECT COUNT(*) AS heldout_memberships,
       COUNT(DISTINCT event_id) AS unique_event_ids,
       COUNT(*) FILTER (WHERE oracle_votes <> 1) AS nonunique_or_missing_oracle_labels,
       COUNT(*) FILTER (WHERE baseline_attempts <> 1) AS nonunique_or_missing_baseline_attempts,
       COUNT(*) FILTER (WHERE treatment_attempts <> 1) AS nonunique_or_missing_treatment_attempts
FROM evaluation_keys;

COMMIT;
\echo READ-ONLY FOLLOW-UP AUDIT COMPLETE. No database records were changed.
