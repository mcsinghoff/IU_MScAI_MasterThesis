WITH existing AS (
  SELECT event_id, content_hash FROM waf_event
  WHERE source_type = $2 AND source_event_id = $1 AND $1 IS NOT NULL
  LIMIT 1
),
inserted AS (
  INSERT INTO waf_event (
    source_event_id, source_type, import_batch, event_time,
    application_key, listener_key, hostname, environment, waf_mode,
    rule_id, rule_group, message, action, request_method, request_uri,
    match_variable, match_value, client_id_pseudonym,
    content_hash, normalized_event, raw_event
  )
  SELECT $1,$2,$3,$4::timestamptz,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15,$16,$17,$18,$19,$20::jsonb,$21::jsonb
  WHERE NOT EXISTS (SELECT 1 FROM existing)
  RETURNING event_id, content_hash
)
SELECT
  CASE WHEN EXISTS (SELECT 1 FROM inserted) THEN 'inserted' ELSE 'skipped-existing' END AS status,
  COALESCE((SELECT event_id FROM inserted), (SELECT event_id FROM existing)) AS event_id,
  COALESCE((SELECT content_hash FROM inserted), (SELECT content_hash FROM existing)) AS content_hash;
