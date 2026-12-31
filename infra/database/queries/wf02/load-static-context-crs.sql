WITH input AS (
  SELECT
    $1::bigint AS experiment_run_id,
    $2::text AS application_key,
    $3::text AS listener_key,
    $4::text AS rule_id
),
snapshot_mode AS (
  SELECT EXISTS (
    SELECT 1
    FROM public.experiment_run_context erc
    JOIN input i ON i.experiment_run_id = erc.experiment_run_id
  ) AS use_snapshot
),
org_ctx AS (
  SELECT cv.context_version_id, cv.content_markdown, cv.runtime_context
  FROM public.experiment_run_context erc
  JOIN public.context_version cv ON cv.context_version_id = erc.context_version_id
  JOIN input i ON i.experiment_run_id = erc.experiment_run_id
  WHERE erc.usage_role = 'ORGANIZATION'

  UNION ALL

  SELECT cv.context_version_id, cv.content_markdown, cv.runtime_context
  FROM public.context_version cv
  CROSS JOIN snapshot_mode sm
  WHERE NOT sm.use_snapshot
    AND cv.scope_type = 'ORGANIZATION'
    AND cv.is_active = true
),
app_ctx AS (
  SELECT cv.context_version_id, cv.content_markdown, cv.runtime_context
  FROM public.experiment_run_context erc
  JOIN public.context_version cv ON cv.context_version_id = erc.context_version_id
  JOIN input i
    ON i.experiment_run_id = erc.experiment_run_id
   AND i.application_key IS NOT NULL
   AND erc.scope_key = i.application_key
  WHERE erc.usage_role = 'APPLICATION'
  LIMIT 1
),
active_app_ctx AS (
  SELECT cv.context_version_id, cv.content_markdown, cv.runtime_context
  FROM public.context_version cv
  JOIN input i ON i.application_key IS NOT NULL AND cv.scope_key = i.application_key
  CROSS JOIN snapshot_mode sm
  WHERE NOT sm.use_snapshot
    AND cv.scope_type = 'APPLICATION'
    AND cv.is_active = true
  LIMIT 1
),
lst_ctx AS (
  SELECT cv.context_version_id, cv.content_markdown, cv.runtime_context
  FROM public.experiment_run_context erc
  JOIN public.context_version cv ON cv.context_version_id = erc.context_version_id
  JOIN input i
    ON i.experiment_run_id = erc.experiment_run_id
   AND i.listener_key IS NOT NULL
   AND erc.scope_key = i.listener_key
  WHERE erc.usage_role = 'LISTENER'
  LIMIT 1
),
active_lst_ctx AS (
  SELECT cv.context_version_id, cv.content_markdown, cv.runtime_context
  FROM public.context_version cv
  JOIN input i ON i.listener_key IS NOT NULL AND cv.scope_key = i.listener_key
  CROSS JOIN snapshot_mode sm
  WHERE NOT sm.use_snapshot
    AND cv.scope_type = 'LISTENER'
    AND cv.is_active = true
  LIMIT 1
),
resolved_app_ctx AS (
  SELECT * FROM app_ctx
  UNION ALL
  SELECT * FROM active_app_ctx
),
resolved_lst_ctx AS (
  SELECT * FROM lst_ctx
  UNION ALL
  SELECT * FROM active_lst_ctx
),
crs AS (
  SELECT
    cr.rule_id,
    cr.rule_name,
    cr.rule_family,
    cr.attack_category,
    cr.paranoia_level,
    cr.source_version,
    cr.metadata
  FROM public.crs_rule cr
  JOIN input i ON i.rule_id IS NOT NULL AND cr.rule_id = i.rule_id
  LIMIT 1
)
SELECT
  (SELECT COUNT(*) FROM org_ctx) AS organization_context_count,
  (SELECT to_jsonb(o.*) FROM org_ctx o LIMIT 1) AS organization_context,
  (SELECT to_jsonb(a.*) FROM resolved_app_ctx a LIMIT 1) AS application_context,
  (SELECT to_jsonb(l.*) FROM resolved_lst_ctx l LIMIT 1) AS listener_context,
  (SELECT to_jsonb(c.*) FROM crs c) AS crs_rule,
  (SELECT use_snapshot FROM snapshot_mode) AS experiment_context_snapshot_used
FROM input;
