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
cleared AS (
  UPDATE analyst_validation av
  SET
    -- Detach the active review from the triage result instead of deleting it. This
    -- frees the partial unique key so a later corrected review can be inserted while
    -- retaining the original event/classification/comment as historical evidence.
    triage_result_id = NULL,
    reusable_knowledge = false,
    comment = concat_ws(
      E'\n',
      NULLIF(av.comment, ''),
      format(
        '[SYSTEM_AUDIT] Validation cleared from triage_result_id=%s at %s.',
        av.triage_result_id,
        to_char(clock_timestamp() AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')
      )
    )
  FROM input i
  CROSS JOIN session_touch st
  WHERE i.submission_kind = 'CLEAR_VALIDATION'
    AND av.triage_result_id = i.triage_result_id
    AND av.analyst_key = i.analyst_key
    AND av.validation_purpose = i.validation_purpose
  RETURNING
    av.analyst_validation_id,
    av.event_id,
    av.analyst_key,
    av.validation_purpose,
    av.classification,
    av.comment,
    av.reusable_knowledge,
    av.validated_at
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
  WHERE i.submission_kind <> 'CLEAR_VALIDATION'
  ON CONFLICT (triage_result_id, analyst_key, validation_purpose)
    WHERE triage_result_id IS NOT NULL
  DO UPDATE SET
    classification = EXCLUDED.classification,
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
),
resolved AS (
  SELECT
    u.analyst_validation_id,
    u.event_id,
    u.triage_result_id,
    u.analyst_key,
    u.validation_purpose,
    u.classification,
    u.comment,
    u.reusable_knowledge,
    u.validated_at,
    false AS cleared_now
  FROM upserted u

  UNION ALL

  SELECT
    c.analyst_validation_id,
    c.event_id,
    NULL::bigint AS triage_result_id,
    c.analyst_key,
    c.validation_purpose,
    c.classification,
    c.comment,
    c.reusable_knowledge,
    c.validated_at,
    true AS cleared_now
  FROM cleared c
)
SELECT
  EXISTS (SELECT 1 FROM session_touch) AS session_valid,
  r.analyst_validation_id,
  r.event_id,
  r.triage_result_id,
  r.analyst_key,
  r.validation_purpose,
  r.classification,
  r.comment,
  r.reusable_knowledge,
  r.validated_at,
  r.cleared_now,
  CASE
    WHEN r.cleared_now THEN false
    ELSE NOT EXISTS (SELECT 1 FROM existing)
  END AS inserted_now
FROM (SELECT 1) anchor
LEFT JOIN LATERAL (
  SELECT *
  FROM resolved
  LIMIT 1
) r ON true;
