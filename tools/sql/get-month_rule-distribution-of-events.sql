WITH development_events AS (
    SELECT DISTINCT event_id
    FROM public.exclusion_recommendation
),
rq2 AS (
    SELECT
        eev.event_id,
        eev.month_bucket,
        eev.rule_id,
        eev.rule_group,
        eev.treatment_triage_result_id
    FROM public.experiment_evaluation_event eev
    WHERE eev.evaluation_id IN (2,3)
      AND eev.ground_truth_label = 'FALSE_POSITIVE'
      AND NOT EXISTS (
          SELECT 1
          FROM development_events d
          WHERE d.event_id = eev.event_id
      )
)
SELECT
    month_bucket,
    rule_id,
    rule_group,
    COUNT(*) AS events
FROM rq2
GROUP BY
    month_bucket,
    rule_id,
    rule_group
ORDER BY
    month_bucket,
    events DESC,
    rule_id;