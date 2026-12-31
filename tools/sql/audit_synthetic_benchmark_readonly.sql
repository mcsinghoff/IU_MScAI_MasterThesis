\set ON_ERROR_STOP on
\pset pager off
\echo ============================================================
\echo SYNTHETIC WAF BENCHMARK -- READ-ONLY PROVENANCE AUDIT V1
\echo ============================================================
\echo Cohort assumptions: June adaptation=run 1, July baseline=2,
\echo July treatment=3, August baseline=4, August treatment=5.
\echo Report aggregate numbers only. No raw requests or credentials.

BEGIN TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY;

\echo
\echo [01] Experiment run configuration and cohort counts
WITH expected_runs AS (
    SELECT unnest(ARRAY[1,2,3,4,5])::bigint AS run_id
)
SELECT
    x.run_id,
    er.run_name,
    er.status,
    er.memory_enabled,
    er.model_provider,
    er.model_name,
    er.model_version,
    er.prompt_version,
    COUNT(ere.event_id) AS cohort_events,
    COUNT(DISTINCT ev.content_hash) FILTER (
        WHERE ev.content_hash IS NOT NULL
    ) AS distinct_content_hashes,
    MIN(ev.event_time) AS first_event_utc,
    MAX(ev.event_time) AS last_event_utc
FROM expected_runs x
LEFT JOIN public.experiment_run er ON er.experiment_run_id = x.run_id
LEFT JOIN public.experiment_run_event ere ON ere.experiment_run_id = x.run_id
LEFT JOIN public.waf_event ev ON ev.event_id = ere.event_id
GROUP BY x.run_id, er.run_name, er.status, er.memory_enabled,
         er.model_provider, er.model_name, er.model_version, er.prompt_version
ORDER BY x.run_id;

\echo
\echo [02] Distinct original benchmark records (runs 1, 2, 4 only)
WITH original AS (
    SELECT ere.experiment_run_id AS source_run,
           ere.event_id, ev.event_time, ev.content_hash,
           ev.rule_id, ev.rule_group, ev.application_key,
           ev.listener_key, ev.request_uri, ev.match_variable,
           ev.match_value, ev.action
    FROM public.experiment_run_event ere
    JOIN public.waf_event ev ON ev.event_id = ere.event_id
    WHERE ere.experiment_run_id IN (1,2,4)
)
SELECT
    COUNT(*) AS cohort_memberships,
    COUNT(DISTINCT event_id) AS unique_event_ids,
    COUNT(DISTINCT content_hash) AS unique_nonnull_content_hashes,
    COUNT(*) FILTER (WHERE content_hash IS NULL OR btrim(content_hash) = '') AS blank_content_hashes,
    COUNT(*) FILTER (WHERE event_time IS NULL) AS missing_timestamps,
    COUNT(*) FILTER (WHERE rule_id IS NULL OR rule_id !~ '^[0-9]{6}$') AS malformed_rule_ids,
    COUNT(*) FILTER (WHERE request_uri IS NULL OR btrim(request_uri) = '') AS empty_request_uris,
    COUNT(*) FILTER (WHERE match_variable IS NULL OR btrim(match_variable) = '') AS empty_match_variables,
    COUNT(*) FILTER (WHERE match_value IS NULL OR btrim(match_value) = '') AS empty_match_values,
    COUNT(DISTINCT rule_id) AS distinct_rules,
    COUNT(DISTINCT application_key) AS distinct_applications,
    COUNT(DISTINCT listener_key) AS distinct_listeners
FROM original;

\echo
\echo [03] Time split and original event labels per month
WITH original AS (
    SELECT ere.experiment_run_id AS source_run,
           ere.event_id, ev.event_time, ev.rule_id, ev.action,
           ev.application_key
    FROM public.experiment_run_event ere
    JOIN public.waf_event ev ON ev.event_id = ere.event_id
    WHERE ere.experiment_run_id IN (1,2,4)
)
SELECT source_run,
       date_trunc('month', event_time AT TIME ZONE 'UTC')::date AS month_utc,
       COUNT(*) AS events,
       COUNT(DISTINCT rule_id) AS rules,
       COUNT(DISTINCT application_key) AS applications,
       COUNT(*) FILTER (WHERE action = 'Blocked') AS action_blocked,
       COUNT(*) FILTER (WHERE action = 'Matched') AS action_matched
FROM original
GROUP BY source_run, month_utc
ORDER BY source_run, month_utc;

\echo
\echo [04] Ground-truth/feedback provenance, with analyst keys masked
WITH original AS (
    SELECT ere.experiment_run_id AS source_run, ere.event_id
    FROM public.experiment_run_event ere
    WHERE ere.experiment_run_id IN (1,2,4)
)
SELECT
    c.source_run,
    av.validation_purpose,
    CASE WHEN av.analyst_key = 'synthetic-generator-oracle-v1'
         THEN 'SYNTHETIC_GENERATOR_ORACLE'
         ELSE 'OTHER_ANALYST_KEY_NOT_VERIFIED_AS_HUMAN'
    END AS source_category,
    av.classification,
    COUNT(*) AS validation_rows,
    COUNT(DISTINCT av.event_id) AS distinct_events,
    COUNT(*) FILTER (WHERE av.reusable_knowledge) AS reusable_feedback_rows
FROM original c
JOIN public.analyst_validation av ON av.event_id = c.event_id
GROUP BY c.source_run, av.validation_purpose, source_category, av.classification
ORDER BY c.source_run, av.validation_purpose, source_category, av.classification;

\echo
\echo [05] Held-out reference-label provenance (not human-verified by this query)
WITH heldout AS (
    SELECT DISTINCT ere.event_id
    FROM public.experiment_run_event ere
    WHERE ere.experiment_run_id IN (2,4)
)
SELECT
    COUNT(*) AS heldout_event_count,
    COUNT(*) FILTER (WHERE EXISTS (
        SELECT 1 FROM public.analyst_validation av
        WHERE av.event_id = h.event_id AND av.validation_purpose = 'GROUND_TRUTH'
          AND av.analyst_key = 'synthetic-generator-oracle-v1'
    )) AS with_generator_oracle_ground_truth,
    COUNT(*) FILTER (WHERE EXISTS (
        SELECT 1 FROM public.analyst_validation av
        WHERE av.event_id = h.event_id AND av.validation_purpose = 'GROUND_TRUTH'
          AND av.analyst_key <> 'synthetic-generator-oracle-v1'
    )) AS with_nonoracle_ground_truth,
    COUNT(*) FILTER (WHERE EXISTS (
        SELECT 1 FROM public.analyst_validation av
        WHERE av.event_id = h.event_id AND av.validation_purpose = 'ADJUDICATION'
    )) AS with_adjudication,
    COUNT(*) FILTER (WHERE NOT EXISTS (
        SELECT 1 FROM public.analyst_validation av
        WHERE av.event_id = h.event_id AND av.validation_purpose IN ('GROUND_TRUTH','ADJUDICATION')
    )) AS without_any_ground_truth
FROM heldout h;

\echo
\echo [06] Exact duplicates and repeated signatures ACROSS the three original cohorts
WITH original AS (
    SELECT ere.experiment_run_id AS source_run,
           ev.event_id, ev.content_hash, ev.rule_id,
           ev.application_key, split_part(COALESCE(ev.request_uri,''), '?', 1) AS request_path,
           ev.match_variable
    FROM public.experiment_run_event ere
    JOIN public.waf_event ev ON ev.event_id = ere.event_id
    WHERE ere.experiment_run_id IN (1,2,4)
), hash_groups AS (
    SELECT content_hash, COUNT(*) AS copies,
           COUNT(DISTINCT source_run) AS source_cohorts
    FROM original
    WHERE content_hash IS NOT NULL AND content_hash <> ''
    GROUP BY content_hash
), scenario_groups AS (
    SELECT rule_id, application_key, request_path, match_variable,
           COUNT(*) AS copies, COUNT(DISTINCT source_run) AS source_cohorts
    FROM original
    GROUP BY rule_id, application_key, request_path, match_variable
)
SELECT
    (SELECT COUNT(*) FROM hash_groups WHERE copies > 1) AS duplicate_hash_groups,
    (SELECT COALESCE(SUM(copies - 1),0) FROM hash_groups WHERE copies > 1) AS extra_duplicate_hash_rows,
    (SELECT COUNT(*) FROM hash_groups WHERE source_cohorts > 1) AS cross_cohort_exact_hash_groups,
    (SELECT COUNT(*) FROM scenario_groups WHERE copies > 1) AS repeated_rule_app_path_variable_groups,
    (SELECT COUNT(*) FROM scenario_groups WHERE source_cohorts > 1) AS cross_cohort_repeated_scenario_groups;

\echo
\echo [07] Rules and scenario distribution (no request payloads printed)
WITH original AS (
    SELECT ere.experiment_run_id AS source_run,
           ev.rule_id, ev.application_key, ev.action
    FROM public.experiment_run_event ere
    JOIN public.waf_event ev ON ev.event_id = ere.event_id
    WHERE ere.experiment_run_id IN (1,2,4)
)
SELECT source_run, rule_id, COUNT(*) AS events,
       COUNT(DISTINCT application_key) AS applications,
       COUNT(*) FILTER (WHERE action = 'Blocked') AS blocked_actions,
       COUNT(*) FILTER (WHERE action = 'Matched') AS matched_actions
FROM original
GROUP BY source_run, rule_id
ORDER BY source_run, events DESC, rule_id;

\echo
\echo [08] Frozen memory SOURCE provenance for memory actually retrieved during held-out evaluations
WITH used_memory AS (
    SELECT DISTINCT mr.memory_id
    FROM public.memory_retrieval mr
    JOIN public.triage_result tr ON tr.triage_result_id = mr.triage_result_id
    WHERE tr.experiment_run_id IN (3,5)
      AND tr.attempt_number = 1
), sources AS (
    SELECT mi.memory_id, mi.status,
           av.validation_purpose, av.reusable_knowledge,
           av.analyst_key, av.event_id AS source_event_id,
           e.event_time AS source_event_time,
           EXISTS (
             SELECT 1 FROM public.experiment_run_event ere
             WHERE ere.experiment_run_id = 1 AND ere.event_id = av.event_id
           ) AS source_in_june_cohort
    FROM used_memory used
    JOIN public.memory_item mi ON mi.memory_id = used.memory_id
    JOIN public.analyst_validation av ON av.analyst_validation_id = mi.source_validation_id
    JOIN public.waf_event e ON e.event_id = av.event_id
)
SELECT
    COUNT(*) AS distinct_retrieved_memories,
    COUNT(*) FILTER (WHERE status <> 'VALIDATED') AS not_currently_validated,
    COUNT(*) FILTER (WHERE validation_purpose <> 'FEEDBACK') AS not_sourced_from_feedback,
    COUNT(*) FILTER (WHERE NOT reusable_knowledge) AS not_marked_reusable,
    COUNT(*) FILTER (WHERE NOT source_in_june_cohort) AS source_outside_june_cohort,
    COUNT(*) FILTER (WHERE source_event_time IS NULL OR source_event_time >= '2026-07-01T00:00:00Z') AS missing_or_late_source_event_time,
    COUNT(*) FILTER (WHERE analyst_key = 'synthetic-generator-oracle-v1') AS source_from_generator_oracle,
    MIN(source_event_time) AS earliest_source_event_utc,
    MAX(source_event_time) AS latest_source_event_utc
FROM sources;

\echo
\echo [09] First-attempt pairing and memory usage per evaluation run
WITH run_cohort AS (
    SELECT ere.experiment_run_id, ere.event_id
    FROM public.experiment_run_event ere
    WHERE ere.experiment_run_id IN (2,3,4,5)
)
SELECT
    rc.experiment_run_id,
    er.memory_enabled,
    COUNT(*) AS cohort_events,
    COUNT(tr.triage_result_id) AS attempt1_results,
    COUNT(*) FILTER (WHERE tr.triage_result_id IS NULL) AS missing_attempt1_results,
    COUNT(*) FILTER (WHERE EXISTS (
      SELECT 1 FROM public.memory_retrieval mr
      WHERE mr.triage_result_id = tr.triage_result_id
    )) AS events_with_retrieved_memory
FROM run_cohort rc
JOIN public.experiment_run er ON er.experiment_run_id = rc.experiment_run_id
LEFT JOIN public.triage_result tr
    ON tr.experiment_run_id = rc.experiment_run_id
   AND tr.event_id = rc.event_id AND tr.attempt_number = 1
GROUP BY rc.experiment_run_id, er.memory_enabled
ORDER BY rc.experiment_run_id;

COMMIT;
\echo READ-ONLY AUDIT COMPLETE. No database rows were changed.
