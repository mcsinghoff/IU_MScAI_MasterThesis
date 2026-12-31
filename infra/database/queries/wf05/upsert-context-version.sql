WITH input AS (
  SELECT $1::jsonb AS documents
),
manifest_lock AS (
  SELECT pg_advisory_xact_lock(
    hashtextextended('wf05-static-context-manifest', 0)
  ) AS lock_token
),
documents AS (
  SELECT
    d.scope_type,
    d.scope_key,
    d.source_path,
    NULLIF(d.source_commit, '') AS source_commit,
    d.content_hash,
    d.content_markdown,
    d.runtime_context
  FROM input i
  CROSS JOIN manifest_lock ml
  CROSS JOIN LATERAL jsonb_to_recordset(i.documents) AS d(
    scope_type text,
    scope_key text,
    source_path text,
    source_commit text,
    content_hash text,
    content_markdown text,
    runtime_context jsonb
  )
),
state AS (
  SELECT
    d.*,
    active_context.context_version_id AS active_context_version_id,
    active_context.version AS active_version,
    active_context.content_hash AS active_content_hash,
    COALESCE((
      SELECT MAX(cv.version)
      FROM context_version cv
      WHERE cv.scope_type = d.scope_type
        AND cv.scope_key = d.scope_key
    ), 0) AS latest_version
  FROM documents d
  LEFT JOIN LATERAL (
    SELECT
      cv.context_version_id,
      cv.version,
      cv.content_hash
    FROM context_version cv
    WHERE cv.scope_type = d.scope_type
      AND cv.scope_key = d.scope_key
      AND cv.is_active = true
    ORDER BY cv.version DESC, cv.context_version_id DESC
    LIMIT 1
  ) AS active_context ON true
),
retired_changed AS (
  UPDATE context_version cv
  SET is_active = false
  FROM state s
  WHERE s.active_context_version_id IS NOT NULL
    AND s.active_content_hash IS DISTINCT FROM s.content_hash
    AND cv.context_version_id = s.active_context_version_id
  RETURNING cv.context_version_id
),
retired_missing AS (
  UPDATE context_version cv
  SET is_active = false
  FROM manifest_lock ml
  WHERE cv.is_active = true
    AND cv.scope_type IN ('ORGANIZATION', 'APPLICATION', 'LISTENER')
    AND NOT EXISTS (
      SELECT 1
      FROM documents d
      WHERE d.scope_type = cv.scope_type
        AND d.scope_key = cv.scope_key
    )
  RETURNING
    cv.context_version_id,
    cv.scope_type,
    cv.scope_key,
    cv.version,
    cv.source_path,
    cv.source_commit,
    cv.content_hash,
    cv.runtime_context,
    cv.is_active,
    cv.created_at
),
barrier AS (
  SELECT
    (SELECT COUNT(*) FROM retired_changed) AS retired_changed_count,
    (SELECT COUNT(*) FROM retired_missing) AS retired_missing_count
),
inserted AS (
  INSERT INTO context_version (
    scope_type,
    scope_key,
    version,
    source_path,
    source_commit,
    content_hash,
    content_markdown,
    runtime_context,
    is_active
  )
  SELECT
    s.scope_type,
    s.scope_key,
    s.latest_version + 1,
    s.source_path,
    s.source_commit,
    s.content_hash,
    s.content_markdown,
    s.runtime_context,
    true
  FROM state s
  CROSS JOIN barrier b
  WHERE s.active_context_version_id IS NULL
     OR s.active_content_hash IS DISTINCT FROM s.content_hash
  RETURNING
    context_version_id,
    scope_type,
    scope_key,
    version,
    source_path,
    source_commit,
    content_hash,
    runtime_context,
    is_active,
    created_at
),
resolved_present AS (
  SELECT
    i.context_version_id,
    i.scope_type,
    i.scope_key,
    i.version,
    i.source_path,
    i.source_commit,
    i.content_hash,
    i.runtime_context,
    i.is_active,
    i.created_at,
    CASE
      WHEN i.version = 1 THEN 'CREATED'
      ELSE 'VERSION_CREATED'
    END AS context_action
  FROM inserted i

  UNION ALL

  SELECT
    cv.context_version_id,
    cv.scope_type,
    cv.scope_key,
    cv.version,
    cv.source_path,
    cv.source_commit,
    cv.content_hash,
    cv.runtime_context,
    cv.is_active,
    cv.created_at,
    'UNCHANGED' AS context_action
  FROM state s
  JOIN context_version cv
    ON cv.context_version_id = s.active_context_version_id
  WHERE s.active_content_hash = s.content_hash
),
resolved AS (
  SELECT *
  FROM resolved_present

  UNION ALL

  SELECT
    rm.context_version_id,
    rm.scope_type,
    rm.scope_key,
    rm.version,
    rm.source_path,
    rm.source_commit,
    rm.content_hash,
    rm.runtime_context,
    rm.is_active,
    rm.created_at,
    'DEACTIVATED_MISSING' AS context_action
  FROM retired_missing rm
)
SELECT
  context_version_id,
  scope_type,
  scope_key,
  version,
  source_path,
  source_commit,
  content_hash,
  runtime_context,
  is_active,
  created_at,
  context_action
FROM resolved
ORDER BY
  CASE context_action
    WHEN 'CREATED' THEN 1
    WHEN 'VERSION_CREATED' THEN 2
    WHEN 'UNCHANGED' THEN 3
    WHEN 'DEACTIVATED_MISSING' THEN 4
    ELSE 5
  END,
  scope_type,
  scope_key;