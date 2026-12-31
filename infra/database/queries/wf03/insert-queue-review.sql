WITH input AS (
  SELECT
    $1::bigint AS triage_result_id,
    $2::text AS analyst_key,
    $3::text AS validation_purpose,
    $4::text AS classification,
    $5::text AS comment,
    $6::boolean AS reusable_knowledge
),
source_result AS (
  SELECT tr.triage_result_id, tr.event_id
  FROM triage_result tr
  JOIN input i ON i.triage_result_id = tr.triage_result_id
  WHERE tr.attempt_number = 1
),
inserted AS (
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
  DO NOTHING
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
    ins.analyst_validation_id,
    ins.event_id,
    ins.triage_result_id,
    ins.analyst_key,
    ins.validation_purpose,
    ins.classification,
    ins.comment,
    ins.reusable_knowledge,
    ins.validated_at,
    true AS inserted_now
  FROM inserted ins

  UNION ALL

  SELECT
    av.analyst_validation_id,
    av.event_id,
    av.triage_result_id,
    av.analyst_key,
    av.validation_purpose,
    av.classification,
    av.comment,
    av.reusable_knowledge,
    av.validated_at,
    false AS inserted_now
  FROM analyst_validation av
  CROSS JOIN input i
  WHERE av.triage_result_id = i.triage_result_id
    AND av.analyst_key = i.analyst_key
    AND av.validation_purpose = i.validation_purpose
    AND NOT EXISTS (SELECT 1 FROM inserted)
)
SELECT *
FROM resolved
LIMIT 1;
