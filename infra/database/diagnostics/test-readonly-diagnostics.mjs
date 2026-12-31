import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, '../../..');

function read(relativePath) {
  return fs.readFileSync(path.join(root, relativePath), 'utf8').replace(/\r\n/g, '\n');
}

function escapeRegExp(value) {
  return value.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

const actions = [
  'summary',
  'latest-events',
  'latest-triage',
  'latest-validations',
  'active-memories',
  'active-context',
  'context-history',
  'experiment-runs',
  'triage-provenance',
  'memory-provenance',
];

const runner = read('tools/run-db-diagnostics.sh');
const createRole = read('infra/database/security/readonly-diagnostics/01-create-login-role.sql');
const grantRole = read('infra/database/security/readonly-diagnostics/02-grant-select.sql');

assert.match(runner, /default_transaction_read_only=on/);
assert.match(runner, /Read-only database privilege guard failed/);
assert.match(runner, /The diagnostics bridge must connect as thesis_ai_reader/);
assert.match(runner, /current_user\s*=\s*'thesis_ai_reader'/);
assert.doesNotMatch(runner, /:'expected_user'/);
assert.doesNotMatch(runner, /-v\s+expected_user=/);
assert.match(runner, /review_queue_session/);
assert.match(runner, /has_table_privilege/);
assert.match(runner, /pg_auth_members/);
assert.match(runner, /rolbypassrls/);
assert.match(runner, /rolinherit/);
assert.match(runner, /Unsupported diagnostic/);
assert.match(runner, /-f "\$\{query_file\}"/);
assert.doesNotMatch(runner, /\beval\b|\bbash\s+-c\b/);

for (const action of actions) {
  const escapedAction = escapeRegExp(action);
  assert.match(runner, new RegExp(`\\b${escapedAction}\\)`));

  const queryPath = `infra/database/diagnostics/${action}.sql`;
  assert.equal(fs.existsSync(path.join(root, queryPath)), true, `${queryPath} is missing`);
  const sql = read(queryPath);
  assert.match(sql, /jsonb_pretty\s*\(/i, `${queryPath} must return one JSON document`);
  assert.doesNotMatch(sql, /review_queue_session/i, `${queryPath} must not access review_queue_session`);

  const scrubbed = sql
    .replace(/--[^\n]*/g, ' ')
    .replace(/\/\*[\s\S]*?\*\//g, ' ')
    .replace(/'(?:''|[^'])*'/g, "''");
  assert.doesNotMatch(
    scrubbed,
    /\b(INSERT|UPDATE|DELETE|TRUNCATE|ALTER|DROP|CREATE|GRANT|REVOKE|COPY|CALL|DO|MERGE)\b/i,
    `${queryPath} contains a write-capable SQL statement`,
  );
}

const grantMatch = grantRole.match(/GRANT\s+SELECT\s+ON([\s\S]*?)TO\s+thesis_ai_reader\s*;/i);
assert.ok(grantMatch, 'Explicit SELECT grant block is missing.');
const grantedTables = grantMatch[1];
for (const table of [
  'schema_migration',
  'context_version',
  'crs_rule',
  'experiment_run',
  'waf_event',
  'triage_result',
  'triage_context_usage',
  'analyst_validation',
  'memory_item',
  'memory_retrieval',
]) {
  assert.match(grantedTables, new RegExp(`public\\.${table}\\b`));
}
assert.doesNotMatch(grantedTables, /review_queue_session/);
assert.doesNotMatch(grantRole, /GRANT\s+(INSERT|UPDATE|DELETE|TRUNCATE|ALL)/i);
assert.doesNotMatch(createRole, /PASSWORD\s+['\"]/i);
assert.match(createRole, /default_transaction_read_only\s*=\s*on/i);
assert.match(createRole, /NOSUPERUSER/);
assert.match(createRole, /NOCREATEDB/);
assert.match(createRole, /NOCREATEROLE/);
assert.match(createRole, /NOINHERIT/);
assert.match(createRole, /NOREPLICATION/);
assert.match(createRole, /NOBYPASSRLS/);
assert.match(createRole, /pg_auth_members/);

console.log('Read-only PostgreSQL diagnostics bridge checks passed.');
