WITH requested AS (
  SELECT $1::bigint AS analyst_validation_id
)
SELECT
  r.analyst_validation_id AS requested_validation_id,
  av.analyst_validation_id,
  av.event_id,
  av.triage_result_id,
  av.analyst_key,
  av.validation_purpose,
  av.classification AS analyst_classification,
  av.comment,
  av.reusable_knowledge,
  av.validated_at,
  we.application_key,
  we.listener_key,
  we.rule_id,
  cr.rule_family,
  we.request_uri,
  we.match_variable,
  tr.classification AS initial_classification,
  tr.attempt_number,
  tr.experiment_run_id,
  tr.event_id AS triage_event_id,
  (av.analyst_validation_id IS NOT NULL) AS validation_found,
  (we.event_id IS NOT NULL) AS event_found,
  (tr.triage_result_id IS NOT NULL) AS triage_found
FROM requested r
LEFT JOIN analyst_validation av
  ON av.analyst_validation_id = r.analyst_validation_id
LEFT JOIN waf_event we
  ON we.event_id = av.event_id
LEFT JOIN triage_result tr
  ON tr.triage_result_id = av.triage_result_id
LEFT JOIN crs_rule cr
  ON cr.rule_id = we.rule_id;
