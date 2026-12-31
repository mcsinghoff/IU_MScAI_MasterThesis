-- RQ2 snapshot-3 read-only reproducibility checks.
-- Run with: psql -X -v ON_ERROR_STOP=1 -h "$server" -U waf_triage_agent -d waf_triage -f verify-snapshot-3.sql
-- Does NOT call wf08_persist_evaluation(), mutate records, or export raw request payloads.
BEGIN TRANSACTION READ ONLY;

-- 1. Immutable snapshot identity and aggregate values.
SELECT
    e.exclusion_recommendation_evaluation_id AS snapshot_id,
    e.evaluation_name,
    e.algorithm_version,
    e.minimum_reviewer_count,
    e.source_revision,
    e.input_fingerprint,
    e.created_at,
    e.summary->>'generatedCount' AS generated_count,
    e.summary->>'recommendationCount' AS recommendation_count,
    e.summary->>'nonGenerationCount' AS non_generation_count,
    e.summary->>'deterministicTechnicalPassCount' AS deterministic_pass_count,
    e.summary->>'primaryDenominator' AS primary_denominator,
    e.summary->>'primarySuccessCount' AS primary_success_count,
    e.summary->>'primarySuccessProportion' AS primary_success_proportion,
    e.summary->>'primarySuccessWilson95Lower' AS wilson95_lower,
    e.summary->>'primarySuccessWilson95Upper' AS wilson95_upper,
    e.summary->>'overbroadCount' AS overbroad_count,
    e.summary->>'securityReducingCount' AS security_reducing_count,
    e.summary->>'nonGenerationDenominator' AS non_generation_denominator,
    e.summary->>'appropriateNonGenerationCount' AS appropriate_non_generation_count
FROM public.exclusion_recommendation_evaluation e
WHERE e.exclusion_recommendation_evaluation_id = 3;

-- 2. Compare the frozen WF-09 batch and the source-revision-filtered attempt-1 population.
WITH cohort AS (
    SELECT i.exclusion_recommendation_id
    FROM public.rq2_exclusion_batch b
    JOIN public.rq2_exclusion_batch_item i
      ON i.rq2_exclusion_batch_id = b.rq2_exclusion_batch_id
    WHERE b.batch_name = 'RQ2-FINAL-JULY-AUGUST-2026'
      AND b.status = 'COMPLETED'
      AND i.status = 'COMPLETED'
), revision_population AS (
    SELECT er.exclusion_recommendation_id
    FROM public.exclusion_recommendation er
    WHERE er.attempt_number = 1
      AND er.source_revision =
        'sha256:99774c862dd3ee993a8689964f0068aed509bf1c64f51a6d849f463ea162b43e'
)
SELECT
    (SELECT COUNT(*) FROM cohort) AS frozen_batch_count,
    (SELECT COUNT(*) FROM revision_population) AS source_revision_count,
    (SELECT COUNT(*) FROM cohort c
      WHERE NOT EXISTS (SELECT 1 FROM revision_population rp
                        WHERE rp.exclusion_recommendation_id = c.exclusion_recommendation_id))
      AS batch_items_missing_from_revision,
    (SELECT COUNT(*) FROM revision_population rp
      WHERE NOT EXISTS (SELECT 1 FROM cohort c
                        WHERE c.exclusion_recommendation_id = rp.exclusion_recommendation_id))
      AS revision_items_not_in_batch;

-- 3. Snapshot case/review coverage, disposition and eligibility.
WITH cases AS (
    SELECT c.case_row
    FROM public.exclusion_recommendation_evaluation e
    CROSS JOIN LATERAL jsonb_array_elements(e.summary->'rows') AS c(case_row)
    WHERE e.exclusion_recommendation_evaluation_id = 3
), measures AS (
    SELECT
        case_row->>'status' AS recommendation_status,
        case_row->>'technicalStatus' AS technical_status,
        jsonb_array_length(case_row->'reviews') AS reviewer_count
    FROM cases
)
SELECT
    COUNT(*) AS snapshot_cases,
    COUNT(*) FILTER (WHERE reviewer_count >= 1) AS reviewed_cases,
    COUNT(*) FILTER (WHERE reviewer_count <> 1) AS not_exactly_one_reviewer,
    COUNT(*) FILTER (WHERE recommendation_status = 'RECOMMEND_EXCLUSION') AS proposals,
    COUNT(*) FILTER (WHERE recommendation_status = 'RECOMMEND_EXCLUSION'
                      AND technical_status = 'PASS') AS technical_pass_proposals,
    COUNT(*) FILTER (WHERE recommendation_status = 'NO_EXCLUSION_RECOMMENDED') AS no_exclusion,
    COUNT(*) FILTER (WHERE recommendation_status = 'INSUFFICIENT_EVIDENCE') AS insufficient_evidence
FROM measures;

-- 4. Distribution of review dispositions.
WITH assessments AS (
    SELECT
        c.case_row->>'status' AS recommendation_status,
        r.review->>'overall_disposition' AS overall_disposition
    FROM public.exclusion_recommendation_evaluation e
    CROSS JOIN LATERAL jsonb_array_elements(e.summary->'rows') AS c(case_row)
    CROSS JOIN LATERAL jsonb_array_elements(c.case_row->'reviews') AS r(review)
    WHERE e.exclusion_recommendation_evaluation_id = 3
)
SELECT recommendation_status, overall_disposition, COUNT(*) AS cases
FROM assessments
GROUP BY recommendation_status, overall_disposition
ORDER BY recommendation_status, overall_disposition;

-- 5. Rejected recommendation: one row per case, flag overlap and missing reasons.
WITH rejected AS (
    SELECT
        c.case_row->>'recommendationId' AS recommendation_id,
        (r.review->>'technical_correctness' = 'FAIL')::int AS technical_fail,
        (r.review->>'resolves_false_positive' = 'FAIL')::int AS resolution_fail,
        (r.review->>'narrowness' = 'FAIL')::int AS narrowness_fail,
        (r.review->>'security_preserving' = 'FAIL')::int AS security_fail,
        (r.review->>'evidence_support' = 'FAIL')::int AS evidence_fail
    FROM public.exclusion_recommendation_evaluation e
    CROSS JOIN LATERAL jsonb_array_elements(e.summary->'rows') AS c(case_row)
    CROSS JOIN LATERAL jsonb_array_elements(c.case_row->'reviews') AS r(review)
    WHERE e.exclusion_recommendation_evaluation_id = 3
      AND c.case_row->>'status' = 'RECOMMEND_EXCLUSION'
      AND r.review->>'overall_disposition' LIKE 'REJECT_%'
), counts AS (
    SELECT *,
        technical_fail + resolution_fail + narrowness_fail + security_fail + evidence_fail AS failure_flags
    FROM rejected
)
SELECT
    COUNT(*) AS rejected_cases,
    COALESCE(SUM(technical_fail), 0) AS technical_errors,
    COALESCE(SUM(resolution_fail), 0) AS does_not_resolve,
    COALESCE(SUM(narrowness_fail), 0) AS overbroad,
    COALESCE(SUM(security_fail), 0) AS security_reducing,
    COALESCE(SUM(evidence_fail), 0) AS evidence_insufficient,
    COUNT(*) FILTER (WHERE failure_flags = 0) AS rejected_with_no_failure_flag,
    COUNT(*) FILTER (WHERE failure_flags = 1) AS rejected_with_exactly_one_flag,
    COUNT(*) FILTER (WHERE failure_flags > 1) AS rejected_with_multiple_flags
FROM counts;

-- 6. Recalculate primary numerator using the prescribed exact criteria.
WITH evaluated_cases AS (
    SELECT
        c.case_row->>'status' AS status,
        c.case_row->>'technicalStatus' AS technical_status,
        jsonb_array_length(c.case_row->'reviews') AS reviewer_count,
        NOT EXISTS (
            SELECT 1
            FROM jsonb_array_elements(c.case_row->'reviews') AS r(review)
            WHERE r.review->>'technical_correctness' IS DISTINCT FROM 'PASS'
               OR r.review->>'resolves_false_positive' IS DISTINCT FROM 'PASS'
               OR r.review->>'narrowness' IS DISTINCT FROM 'PASS'
               OR r.review->>'security_preserving' IS DISTINCT FROM 'PASS'
               OR r.review->>'evidence_support' IS DISTINCT FROM 'PASS'
               OR r.review->>'overall_disposition' NOT IN
                    ('ACCEPT_UNCHANGED','ACCEPT_MINOR_MODIFICATION')
        ) AS all_criteria_pass
    FROM public.exclusion_recommendation_evaluation e
    CROSS JOIN LATERAL jsonb_array_elements(e.summary->'rows') AS c(case_row)
    WHERE e.exclusion_recommendation_evaluation_id = 3
)
SELECT
    COUNT(*) FILTER (WHERE status = 'RECOMMEND_EXCLUSION' AND reviewer_count >= 1)
      AS recomputed_denominator,
    COUNT(*) FILTER (WHERE status = 'RECOMMEND_EXCLUSION' AND reviewer_count >= 1
                       AND technical_status = 'PASS' AND all_criteria_pass)
      AS recomputed_success_count
FROM evaluated_cases;

COMMIT;
