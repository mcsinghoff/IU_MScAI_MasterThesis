\set ON_ERROR_STOP on

-- Run this file while connected to the waf_triage database as the Azure
-- PostgreSQL server administrator. It creates/configures the login only.
-- It intentionally does not set or contain a password.

BEGIN;

DO $role$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM pg_catalog.pg_roles
        WHERE rolname = 'thesis_ai_reader'
    ) THEN
        RAISE NOTICE 'Role thesis_ai_reader already exists; enforcing safe attributes.';
    ELSE
        CREATE ROLE thesis_ai_reader
            LOGIN
            NOSUPERUSER
            NOCREATEDB
            NOCREATEROLE
            NOINHERIT
            NOREPLICATION
            NOBYPASSRLS
            CONNECTION LIMIT 3;
    END IF;
END
$role$;

ALTER ROLE thesis_ai_reader
    LOGIN
    NOSUPERUSER
    NOCREATEDB
    NOCREATEROLE
    NOINHERIT
    NOREPLICATION
    NOBYPASSRLS
    CONNECTION LIMIT 3;

DO $membership$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM pg_catalog.pg_auth_members membership
        JOIN pg_catalog.pg_roles member_role
          ON member_role.oid = membership.member
        WHERE member_role.rolname = 'thesis_ai_reader'
    ) THEN
        RAISE EXCEPTION 'Role thesis_ai_reader already has role memberships. Revoke them before using the diagnostics bridge.';
    END IF;
END
$membership$;

ALTER ROLE thesis_ai_reader SET default_transaction_read_only = on;
ALTER ROLE thesis_ai_reader SET statement_timeout = '30s';
ALTER ROLE thesis_ai_reader SET lock_timeout = '5s';
ALTER ROLE thesis_ai_reader SET idle_in_transaction_session_timeout = '30s';
ALTER ROLE thesis_ai_reader SET search_path = pg_catalog, public;

REVOKE ALL PRIVILEGES ON DATABASE waf_triage FROM thesis_ai_reader;
GRANT CONNECT ON DATABASE waf_triage TO thesis_ai_reader;

REVOKE ALL PRIVILEGES ON SCHEMA public FROM thesis_ai_reader;
GRANT USAGE ON SCHEMA public TO thesis_ai_reader;
REVOKE CREATE ON SCHEMA public FROM thesis_ai_reader;

COMMIT;

\echo 'Role created/configured. Set its password interactively with: \password thesis_ai_reader'
\echo 'Then run 02-grant-select.sql as the table owner waf_triage_agent.'
