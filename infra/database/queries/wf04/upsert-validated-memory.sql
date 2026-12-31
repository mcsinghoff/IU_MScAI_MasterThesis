WITH input AS (
  SELECT
    $1::bigint AS source_validation_id,
    NULLIF($2::text, '') AS application_key,
    NULLIF($3::text, '') AS listener_key,
    NULLIF($4::text, '') AS rule_id,
    NULLIF($5::text, '') AS rule_family,
    NULLIF($6::text, '') AS endpoint_pattern,
    NULLIF($7::text, '') AS match_variable_pattern,
    $8::text AS fact,
    $9::jsonb AS structured_memory
),
locked AS (
  SELECT
    i.*,
    pg_advisory_xact_lock(
      hashtextextended('wf04-memory:' || i.source_validation_id::text, 0)
    ) AS lock_token
  FROM input i
),
state AS (
  SELECT
    l.*,
    latest_memory.memory_id AS latest_memory_id,
    latest_memory.version AS latest_version,
    current_memory.memory_id AS current_memory_id,
    current_memory.version AS current_version,
    current_memory.application_key AS current_application_key,
    current_memory.listener_key AS current_listener_key,
    current_memory.rule_id AS current_rule_id,
    current_memory.rule_family AS current_rule_family,
    current_memory.endpoint_pattern AS current_endpoint_pattern,
    current_memory.match_variable_pattern AS current_match_variable_pattern,
    current_memory.fact AS current_fact,
    current_memory.structured_memory AS current_structured_memory,
    (
      current_memory.memory_id IS NOT NULL
      AND current_memory.application_key IS NOT DISTINCT FROM l.application_key
      AND current_memory.listener_key IS NOT DISTINCT FROM l.listener_key
      AND current_memory.rule_id IS NOT DISTINCT FROM l.rule_id
      AND current_memory.rule_family IS NOT DISTINCT FROM l.rule_family
      AND current_memory.endpoint_pattern IS NOT DISTINCT FROM l.endpoint_pattern
      AND current_memory.match_variable_pattern IS NOT DISTINCT FROM l.match_variable_pattern
      AND current_memory.fact = l.fact
      AND current_memory.structured_memory = l.structured_memory
    ) AS is_same
  FROM locked l
  LEFT JOIN LATERAL (
    SELECT
      mi.memory_id,
      mi.version
    FROM memory_item mi
    WHERE mi.source_validation_id = l.source_validation_id
    ORDER BY mi.version DESC, mi.memory_id DESC
    LIMIT 1
  ) AS latest_memory ON true
  LEFT JOIN LATERAL (
    SELECT
      mi.memory_id,
      mi.version,
      mi.application_key,
      mi.listener_key,
      mi.rule_id,
      mi.rule_family,
      mi.endpoint_pattern,
      mi.match_variable_pattern,
      mi.fact,
      mi.structured_memory
    FROM memory_item mi
    WHERE mi.source_validation_id = l.source_validation_id
      AND mi.status = 'VALIDATED'
    ORDER BY mi.version DESC, mi.memory_id DESC
    LIMIT 1
  ) AS current_memory ON true
),
retired AS (
  UPDATE memory_item mi
  SET
    status = 'SUPERSEDED',
    retired_at = now()
  FROM state s
  WHERE s.current_memory_id IS NOT NULL
    AND NOT s.is_same
    AND mi.memory_id = s.current_memory_id
  RETURNING mi.memory_id
),
inserted AS (
  INSERT INTO memory_item (
    application_key,
    listener_key,
    rule_id,
    rule_family,
    endpoint_pattern,
    match_variable_pattern,
    fact,
    structured_memory,
    status,
    version,
    source_validation_id,
    supersedes_memory_id
  )
  SELECT
    s.application_key,
    s.listener_key,
    s.rule_id,
    s.rule_family,
    s.endpoint_pattern,
    s.match_variable_pattern,
    s.fact,
    s.structured_memory,
    'VALIDATED',
    COALESCE(s.latest_version, 0) + 1,
    s.source_validation_id,
    COALESCE(s.current_memory_id, s.latest_memory_id)
  FROM state s
  LEFT JOIN retired r
    ON r.memory_id = s.current_memory_id
  WHERE s.current_memory_id IS NULL
     OR NOT s.is_same
  RETURNING
    memory_id,
    application_key,
    listener_key,
    rule_id,
    rule_family,
    endpoint_pattern,
    match_variable_pattern,
    fact,
    structured_memory,
    status,
    version,
    source_validation_id,
    supersedes_memory_id,
    created_at,
    retired_at
),
resolved AS (
  SELECT
    i.*,
    CASE
      WHEN i.supersedes_memory_id IS NULL THEN 'CREATED'
      ELSE 'SUPERSEDED_AND_CREATED'
    END AS memory_action
  FROM inserted i

  UNION ALL

  SELECT
    mi.memory_id,
    mi.application_key,
    mi.listener_key,
    mi.rule_id,
    mi.rule_family,
    mi.endpoint_pattern,
    mi.match_variable_pattern,
    mi.fact,
    mi.structured_memory,
    mi.status,
    mi.version,
    mi.source_validation_id,
    mi.supersedes_memory_id,
    mi.created_at,
    mi.retired_at,
    'EXISTING' AS memory_action
  FROM state s
  JOIN memory_item mi
    ON mi.memory_id = s.current_memory_id
  WHERE s.is_same
)
SELECT
  memory_id,
  application_key,
  listener_key,
  rule_id,
  rule_family,
  endpoint_pattern,
  match_variable_pattern,
  fact,
  structured_memory,
  status,
  version,
  source_validation_id,
  supersedes_memory_id,
  created_at,
  retired_at,
  memory_action
FROM resolved;
