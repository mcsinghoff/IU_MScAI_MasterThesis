WITH input AS (
  SELECT
    $1::text AS analyst_key,
    $2::text AS validation_purpose,
    $3::boolean AS blinded,
    $4::text AS reviewed_filter,
    NULLIF($5::text, '') AS rule_prefix,
    NULLIF($6::text, '') AS application_key,
    NULLIF($7::text, '') AS ai_classification,
    $8::text AS sort_key,
    $9::integer AS page_size,
    $10::integer AS page_offset,
    $11::boolean AS ready,
    $12::bigint AS experiment_run_id
),
review_session AS (
  INSERT INTO review_queue_session (
    analyst_key,
    validation_purpose
  )
  SELECT
    i.analyst_key,
    i.validation_purpose
  FROM input i
  WHERE i.ready = true
  RETURNING
    review_session_token,
    expires_at
),
filtered AS (
  SELECT
    tr.triage_result_id,
    tr.experiment_run_id,
    er.run_name,
    tr.event_id,
    tr.created_at AS triage_created_at,
    tr.memory_enabled,
    CASE WHEN i.blinded THEN NULL ELSE tr.classification END AS ai_classification,
    CASE WHEN i.blinded THEN NULL ELSE tr.confidence END AS ai_confidence,
    CASE WHEN i.blinded THEN NULL ELSE tr.rationale END AS ai_rationale,
    CASE WHEN i.blinded THEN NULL ELSE tr.evidence END AS ai_evidence,
    CASE WHEN i.blinded THEN NULL ELSE tr.recommended_action END AS ai_recommended_action,
    CASE WHEN i.blinded THEN NULL ELSE tr.response_metadata END AS ai_response_metadata,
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
    av.analyst_validation_id,
    av.classification AS analyst_classification,
    av.comment AS analyst_comment,
    av.reusable_knowledge,
    av.validated_at
  FROM triage_result tr
  JOIN experiment_run er ON er.experiment_run_id = tr.experiment_run_id
  JOIN waf_event e ON e.event_id = tr.event_id
  CROSS JOIN input i
  LEFT JOIN analyst_validation av
    ON av.triage_result_id = tr.triage_result_id
   AND av.analyst_key = i.analyst_key
   AND av.validation_purpose = i.validation_purpose
  WHERE i.ready = true
    AND tr.attempt_number = 1
    AND (i.experiment_run_id IS NULL OR tr.experiment_run_id = i.experiment_run_id)
    AND (
      i.reviewed_filter = 'ALL'
      OR (i.reviewed_filter = 'PENDING' AND av.analyst_validation_id IS NULL)
      OR (i.reviewed_filter = 'REVIEWED' AND av.analyst_validation_id IS NOT NULL)
    )
    AND (i.rule_prefix IS NULL OR e.rule_id LIKE i.rule_prefix || '%')
    AND (i.application_key IS NULL OR e.application_key = i.application_key)
    AND (
      i.blinded = true
      OR i.ai_classification IS NULL
      OR tr.classification = i.ai_classification
    )
),
paged AS (
  SELECT f.*
  FROM filtered f
  CROSS JOIN input i
  ORDER BY
    CASE WHEN i.sort_key = 'CONFIDENCE_ASC' THEN f.ai_confidence END ASC NULLS LAST,
    CASE WHEN i.sort_key = 'CONFIDENCE_DESC' THEN f.ai_confidence END DESC NULLS LAST,
    CASE WHEN i.sort_key = 'RULE_ID' THEN f.rule_id END ASC NULLS LAST,
    CASE WHEN i.sort_key = 'APPLICATION' THEN f.application_key END ASC NULLS LAST,
    CASE WHEN i.sort_key = 'EVENT_TIME_DESC' THEN f.event_time END DESC NULLS LAST,
    CASE WHEN i.sort_key = 'EVENT_TIME_ASC' THEN f.event_time END ASC NULLS LAST,
    f.triage_result_id ASC
  LIMIT (SELECT page_size FROM input)
  OFFSET (SELECT page_offset FROM input)
)
SELECT
  (SELECT COUNT(*) FROM filtered) AS total_count,
  COALESCE(
    (SELECT jsonb_agg(to_jsonb(p)) FROM paged p),
    '[]'::jsonb
  ) AS queue_rows,
  (SELECT rs.review_session_token::text FROM review_session rs LIMIT 1) AS review_session_token,
  (SELECT rs.expires_at FROM review_session rs LIMIT 1) AS review_session_expires_at;
