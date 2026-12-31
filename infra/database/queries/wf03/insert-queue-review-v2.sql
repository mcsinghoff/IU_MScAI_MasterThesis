WITH input AS (
  SELECT
    $1::bigint AS triage_result_id,
    $2::text AS analyst_key,
    $3::text AS validation_purpose,
    $4::text AS classification,
    $5::text AS comment,
    $6::boolean AS reusable_knowledge,
    $7::uuid AS review_session_token,
    $8::text AS submission_kind
),
session_touch AS (
  UPDATE review_queue_session s
  SET last_used_at = now()
  FROM input i
  WHERE s.review_session_token = i.review_session_token
    AND s.analyst_key = i.analyst_key
    AND s.validation_purpose = i.validation_purpose
    AND s.expires_at > now()
  RETURNING s.review_session_token
),
source_result AS (
  SELECT tr.triage_result_id, tr.event_id
  FROM triage_result tr
  JOIN input i ON i.triage_result_id = tr.triage_result_id
  CROSS JOIN session_touch st
  WHERE tr.attempt_number = 1
),
existing AS (
  SELECT av.analyst_validation_id
  FROM analyst_validation av
  CROSS JOIN input i
  CROSS JOIN session_touch st
  WHERE av.triage_result_id = i.triage_result_id
    AND av.analyst_key = i.analyst_key
    AND av.validation_purpose = i.validation_purpose
),
upserted AS (
  INSERT INTO analyst_validation (
    event_id,
    triage_result_id,
    analyst_key,
    validation_purpose,
    classification,
    comment,
    reusable_knowledge
  )
  SELECT
    sr.event_id,
    sr.triage_result_id,
    i.analyst_key,
    i.validation_purpose,
    i.classification,
    NULLIF(i.comment, ''),
    i.reusable_knowledge
  FROM source_result sr
  CROSS JOIN input i
  ON CONFLICT (triage_result_id, analyst_key, validation_purpose)
    WHERE triage_result_id IS NOT NULL
  DO UPDATE SET
    classification = CASE
      WHEN (SELECT submission_kind FROM input) = 'SAVE_VALIDATION'
        THEN analyst_validation.classification
      ELSE EXCLUDED.classification
    END,
    comment = CASE
      WHEN (SELECT submission_kind FROM input) = 'QUICK_DECISION'
        THEN analyst_validation.comment
      ELSE EXCLUDED.comment
    END,
    reusable_knowledge = CASE
      WHEN (SELECT submission_kind FROM input) = 'QUICK_DECISION'
        THEN analyst_validation.reusable_knowledge
      ELSE EXCLUDED.reusable_knowledge
    END,
    validated_at = now()
  RETURNING
    analyst_validation_id,
    event_id,
    triage_result_id,
    analyst_key,
    validation_purpose,
    classification,
    comment,
    reusable_knowledge,
    validated_at
)
SELECT
  EXISTS (SELECT 1 FROM session_touch) AS session_valid,
  u.analyst_validation_id,
  u.event_id,
  u.triage_result_id,
  u.analyst_key,
  u.validation_purpose,
  u.classification,
  u.comment,
  u.reusable_knowledge,
  u.validated_at,
  NOT EXISTS (SELECT 1 FROM existing) AS inserted_now
FROM (SELECT 1) anchor
LEFT JOIN LATERAL (
  SELECT *
  FROM upserted
  LIMIT 1
) u ON true;