\set ON_ERROR_STOP on

-- Run this file while connected to waf_triage as waf_triage_agent, which owns
-- the thesis tables. The explicit allowlist intentionally excludes
-- review_queue_session because that table contains short-lived session tokens.

BEGIN;

REVOKE ALL PRIVILEGES ON ALL TABLES IN SCHEMA public FROM thesis_ai_reader;

GRANT SELECT ON
    public.schema_migration,
    public.context_version,
    public.crs_rule,
    public.experiment_run,
    public.waf_event,
    public.triage_result,
    public.triage_context_usage,
    public.analyst_validation,
    public.memory_item,
    public.memory_retrieval
TO thesis_ai_reader;

COMMIT;

\echo 'Explicit SELECT allowlist granted to thesis_ai_reader.'
\echo 'review_queue_session was deliberately not granted.'
