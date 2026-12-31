#!/usr/bin/env bash
set -euo pipefail

# Executes exactly one predefined SELECT-only diagnostic and writes a JSON artifact.
# No arbitrary SQL or query path is accepted.

diagnostic="${1:-}"
record_id="${2:-}"
diag_limit="${3:-25}"
output_dir="${4:-db-diagnostics}"

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
query_root="${repo_root}/infra/database/diagnostics"

case "${diagnostic}" in
  summary) query_file="${query_root}/summary.sql" ;;
  latest-events) query_file="${query_root}/latest-events.sql" ;;
  latest-triage) query_file="${query_root}/latest-triage.sql" ;;
  latest-validations) query_file="${query_root}/latest-validations.sql" ;;
  active-memories) query_file="${query_root}/active-memories.sql" ;;
  active-context) query_file="${query_root}/active-context.sql" ;;
  context-history) query_file="${query_root}/context-history.sql" ;;
  experiment-runs) query_file="${query_root}/experiment-runs.sql" ;;
  triage-provenance) query_file="${query_root}/triage-provenance.sql" ;;
  memory-provenance) query_file="${query_root}/memory-provenance.sql" ;;
  *)
    echo "Unsupported diagnostic '${diagnostic}'." >&2
    exit 2
    ;;
esac

if [[ ! "${diag_limit}" =~ ^[0-9]+$ ]] || (( diag_limit < 1 || diag_limit > 100 )); then
  echo "limit must be an integer from 1 to 100." >&2
  exit 2
fi

case "${diagnostic}" in
  triage-provenance|memory-provenance)
    if [[ ! "${record_id}" =~ ^[1-9][0-9]*$ ]]; then
      echo "record_id must be a positive integer for ${diagnostic}." >&2
      exit 2
    fi
    ;;
  *)
    if [[ -n "${record_id}" && ! "${record_id}" =~ ^[1-9][0-9]*$ ]]; then
      echo "record_id must be empty or a positive integer." >&2
      exit 2
    fi
    record_id="${record_id:-0}"
    ;;
esac

if [[ ! -f "${query_file}" ]]; then
  echo "Allowlisted query file is missing." >&2
  exit 3
fi
if ! command -v psql >/dev/null 2>&1; then
  echo "PostgreSQL client psql is required." >&2
  exit 3
fi
if ! command -v python3 >/dev/null 2>&1; then
  echo "python3 is required for JSON validation and metadata generation." >&2
  exit 3
fi

: "${PGHOST:?PGHOST is required}"
: "${PGPASSWORD:?PGPASSWORD is required}"
export PGPORT="${PGPORT:-5432}"
export PGDATABASE="${PGDATABASE:-waf_triage}"
export PGUSER="${PGUSER:-thesis_ai_reader}"
export PGSSLMODE="${PGSSLMODE:-require}"
export PGCONNECT_TIMEOUT="${PGCONNECT_TIMEOUT:-15}"

if [[ "${PGUSER}" != "thesis_ai_reader" ]]; then
  echo "The diagnostics bridge must connect as thesis_ai_reader." >&2
  exit 4
fi

# Enforce a second read-only boundary in addition to the role's ALTER ROLE setting.
export PGOPTIONS="-c default_transaction_read_only=on -c statement_timeout=30000 -c lock_timeout=5000"

umask 077
mkdir -p "${output_dir}"
result_tmp="${output_dir}/result.json.tmp"
result_file="${output_dir}/result.json"
metadata_file="${output_dir}/metadata.json"

# Verify effective privileges, role attributes, and memberships before each query.
# The bridge fails closed if the login can write, create persistent objects in
# public, inherit/switch to another role, bypass RLS, or read review-session tokens.
# The role name is deliberately a SQL literal: psql variable interpolation is not
# performed for SQL supplied through -c, which caused the original live failure.
guard_sql="$(cat <<'SQL'
SELECT CASE
  WHEN current_user = 'thesis_ai_reader'
   AND current_setting('transaction_read_only') = 'on'
   AND EXISTS (
     SELECT 1
     FROM pg_catalog.pg_roles role_state
     WHERE role_state.rolname = current_user
       AND NOT role_state.rolsuper
       AND NOT role_state.rolcreatedb
       AND NOT role_state.rolcreaterole
       AND NOT role_state.rolinherit
       AND NOT role_state.rolreplication
       AND NOT role_state.rolbypassrls
   )
   AND NOT EXISTS (
     SELECT 1
     FROM pg_catalog.pg_auth_members membership
     JOIN pg_catalog.pg_roles member_role
       ON member_role.oid = membership.member
     WHERE member_role.rolname = current_user
   )
   AND has_table_privilege(current_user, 'public.schema_migration', 'SELECT')
   AND NOT has_schema_privilege(current_user, 'public', 'CREATE')
   AND (
     to_regclass('public.review_queue_session') IS NULL
     OR NOT has_table_privilege(current_user, 'public.review_queue_session', 'SELECT')
   )
   AND NOT EXISTS (
     SELECT 1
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
       )
   )
  THEN 'OK'
  ELSE 'FAIL'
END;
SQL
)"

guard_result="$(psql -X -qAt -v ON_ERROR_STOP=1 -c "${guard_sql}")"
if [[ "${guard_result}" != "OK" ]]; then
  echo "Read-only database privilege guard failed. Refusing to execute diagnostics." >&2
  exit 4
fi

psql \
  -X \
  -qAt \
  -v ON_ERROR_STOP=1 \
  -v diag_limit="${diag_limit}" \
  -v record_id="${record_id}" \
  -f "${query_file}" \
  > "${result_tmp}"

python3 - "${result_tmp}" <<'PY'
import json
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
with path.open('r', encoding='utf-8') as handle:
    json.load(handle)
PY
mv "${result_tmp}" "${result_file}"

query_sha="$(python3 - "${query_file}" <<'PY'
import hashlib
import pathlib
import sys

print(hashlib.sha256(pathlib.Path(sys.argv[1]).read_bytes()).hexdigest())
PY
)"

DIAGNOSTIC="${diagnostic}" \
RECORD_ID="${record_id}" \
DIAG_LIMIT="${diag_limit}" \
QUERY_PATH="${query_file#${repo_root}/}" \
QUERY_SHA256="${query_sha}" \
python3 - "${metadata_file}" <<'PY'
import datetime
import json
import os
import pathlib
import sys

record_id = os.environ.get('RECORD_ID', '')
metadata = {
    'schemaVersion': 1,
    'diagnostic': os.environ['DIAGNOSTIC'],
    'recordId': int(record_id) if record_id and record_id != '0' else None,
    'limit': int(os.environ['DIAG_LIMIT']),
    'queryPath': os.environ['QUERY_PATH'],
    'querySha256': os.environ['QUERY_SHA256'],
    'generatedAt': datetime.datetime.now(datetime.timezone.utc).isoformat(),
}
pathlib.Path(sys.argv[1]).write_text(
    json.dumps(metadata, indent=2, sort_keys=True) + '\n',
    encoding='utf-8',
)
PY

cat > "${output_dir}/README.txt" <<'TXT'
This artifact was produced by the allowlisted read-only PostgreSQL diagnostics runner.
It may contain anonymized thesis research data. Do not publish it. Delete it when finished.

result.json   selected diagnostic result
metadata.json bounded inputs, generation time and query-file SHA-256
TXT

echo "Read-only diagnostic '${diagnostic}' completed; result was written to the private artifact directory."
