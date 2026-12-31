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
SELECT * FROM inserted;
