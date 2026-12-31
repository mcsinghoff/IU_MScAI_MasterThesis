\set ON_ERROR_STOP on

-- Run this file while logged in as thesis_ai_reader.

SELECT
    current_database() AS database_name,
    current_user AS database_user,
    current_setting('transaction_read_only') AS transaction_read_only,
    current_setting('statement_timeout') AS statement_timeout,
    current_setting('lock_timeout') AS lock_timeout;

SELECT
    rolcanlogin,
    rolsuper,
    rolcreatedb,
    rolcreaterole,
    rolinherit,
    rolreplication,
    rolbypassrls,
    rolconnlimit
FROM pg_catalog.pg_roles
WHERE rolname = current_user;

SELECT COUNT(*) AS role_membership_count_should_be_zero
FROM pg_catalog.pg_auth_members membership
JOIN pg_catalog.pg_roles member_role
  ON member_role.oid = membership.member
WHERE member_role.rolname = current_user;

SELECT
    table_name,
    privilege_type
FROM information_schema.role_table_grants
WHERE grantee = current_user
  AND table_schema = 'public'
ORDER BY table_name, privilege_type;

SELECT
    has_schema_privilege(current_user, 'public', 'CREATE')
        AS can_create_in_public_should_be_false,
    has_table_privilege(current_user, 'public.schema_migration', 'SELECT')
        AS can_read_schema_migration,
    has_table_privilege(current_user, 'public.waf_event', 'SELECT')
        AS can_read_waf_event,
    has_table_privilege(current_user, 'public.triage_result', 'SELECT')
        AS can_read_triage_result,
    has_table_privilege(current_user, 'public.review_queue_session', 'SELECT')
        AS can_read_review_queue_session_should_be_false;

SELECT COUNT(*) AS effective_write_privilege_count_should_be_zero
FROM pg_catalog.pg_class c
JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public'
  AND c.relkind IN ('r', 'p', 'v', 'm', 'f')
  AND (
      has_table_privilege(current_user, c.oid, 'INSERT')
      OR has_table_privilege(current_user, c.oid, 'UPDATE')
      OR has_table_privilege(current_user, c.oid, 'DELETE')
      OR has_table_privilege(current_user, c.oid, 'TRUNCATE')
      OR has_table_privilege(current_user, c.oid, 'REFERENCES')
      OR has_table_privilege(current_user, c.oid, 'TRIGGER')
  );
