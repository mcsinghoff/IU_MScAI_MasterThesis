SELECT
  current_database() AS database_name,
  current_user AS database_user,
  current_setting('server_version') AS postgres_version,
  COALESCE((SELECT MAX(version) FROM schema_migration), 0) AS schema_version,
  to_regclass('public.waf_event') IS NOT NULL AS waf_event_table_exists,
  to_regclass('public.triage_result') IS NOT NULL AS triage_result_table_exists,
  to_regclass('public.analyst_validation') IS NOT NULL AS analyst_validation_table_exists,
  to_regclass('public.memory_item') IS NOT NULL AS memory_item_table_exists,
  to_regclass('public.experiment_run') IS NOT NULL AS experiment_run_table_exists,
  NOW() AS checked_at;
