WITH input AS (
  SELECT
    $1::bigint AS triage_result_id,
    $2::text AS analyst_key,
    $3::text AS validation_purpose
),
review AS (
  SELECT
    tr.triage_result_id,
    tr.event_id,
    tr.attempt_number,
    tr.memory_enabled,
    tr.classification AS ai_classification,
    tr.confidence AS ai_confidence,
    tr.rationale AS ai_rationale,
    tr.evidence AS ai_evidence,
    tr.recommended_action AS ai_recommended_action,
    tr.model_name,
    tr.prompt_version,
    tr.response_metadata,
    tr.created_at AS triage_created_at,
    e.event_time,
    e.application_key,
    e.listener_key,
    e.hostname,
    e.environment,
    e.waf_mode,
    e.rule_id,
    e.rule_group,
    e.message,
    e.action,
    e.request_method,
    e.request_uri,
    e.match_variable,
    e.match_value,
    e.client_id_pseudonym
  FROM triage_result tr
  JOIN waf_event e ON e.event_id = tr.event_id
  JOIN input i ON i.triage_result_id = tr.triage_result_id
),
existing AS (
  SELECT av.analyst_validation_id
  FROM analyst_validation av
  JOIN input i ON av.triage_result_id = i.triage_result_id
              AND av.analyst_key = i.analyst_key
              AND av.validation_purpose = i.validation_purpose
  LIMIT 1
)
SELECT
  i.triage_result_id,
  i.analyst_key,
  i.validation_purpose,
  (SELECT COUNT(*) FROM review) AS review_found,
  (SELECT to_jsonb(r.*) FROM review r) AS review_row,
  (SELECT analyst_validation_id FROM existing) AS existing_validation_id
FROM input i;
