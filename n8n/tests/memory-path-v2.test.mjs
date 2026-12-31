import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, '../..');
const triageRuntime = path.join(root, 'n8n', 'workflows', '02-triage-one-event-path-v2.runtime.json');
const memoryRuntime = path.join(root, 'n8n', 'workflows', '04-create-validated-memory-path-v2.runtime.json');
const retrievalSqlPath = path.join(root, 'infra', 'database', 'queries', 'wf02', 'retrieve-validated-memories-path-v2.sql');
const retrievalMethodMigrationPath = path.join(root, 'infra', 'database', 'migrations', '012_path_v2_retrieval_methods.sql');
const apiHelperPath = path.join(root, 'tools', 'n8n-api-memory-retrieval-v2.ps1');

const generated = spawnSync(
  'pwsh',
  [
    '-NoProfile',
    '-NonInteractive',
    '-File',
    path.join(root, 'tools', 'prepare-memory-retrieval-path-v2.ps1'),
    '-TriageOutputPath',
    triageRuntime,
    '-MemoryOutputPath',
    memoryRuntime,
  ],
  {
    cwd: root,
    encoding: 'utf8',
    env: { ...process.env, NO_COLOR: '1', TERM: 'dumb' },
  },
);

assert.equal(
  generated.status,
  0,
  `PATH_V2 runtime generation failed.\nSTDOUT:\n${generated.stdout}\nSTDERR:\n${generated.stderr}`,
);

const triage = JSON.parse(fs.readFileSync(triageRuntime, 'utf8').replace(/^\uFEFF/, ''));
const memory = JSON.parse(fs.readFileSync(memoryRuntime, 'utf8').replace(/^\uFEFF/, ''));
const apiHelper = fs.readFileSync(apiHelperPath, 'utf8');
const standaloneRetrievalSql = fs.readFileSync(retrievalSqlPath, 'utf8')
  .replace(/\r\n/g, '\n')
  .replace(/\n+$/g, '');
const retrievalMethodMigration = fs.readFileSync(retrievalMethodMigrationPath, 'utf8')
  .replace(/\r\n/g, '\n');

assert.equal(triage.name, '02 - WAF Triage - Triage One Event');
assert.equal(memory.name, '04 - WAF Triage - Create Validated Memory');
assert.equal(Object.hasOwn(triage, 'active'), false);
assert.equal(Object.hasOwn(memory, 'active'), false);

// In a double-quoted PowerShell string, `$Path:` is parsed as a scoped-variable
// expression. Use `${Path}:` whenever a literal colon immediately follows Path.
assert.doesNotMatch(apiHelper, /\$Path:/);

const normalizeMemory = memory.nodes.find((node) => node.name === 'Normalize Validated Memory');
assert.ok(normalizeMemory, 'WF-04 Normalize Validated Memory node is missing');
const memoryCode = String(normalizeMemory.parameters.jsCode);
assert.match(memoryCode, /DETERMINISTIC_PATH_V2/);
assert.doesNotMatch(memoryCode, /DETERMINISTIC_EXACT_V1/);
assert.match(memoryCode, /sourceRequestUri/);
assert.match(memoryCode, /normalizeEndpointPath/);
assert.match(memoryCode, /path\.indexOf\('\?'\)/);
assert.match(memoryCode, /path\.indexOf\('#'\)/);
assert.match(memoryCode, /endpointPattern = normalizeEndpointPath\(sourceRequestUri\)/);
assert.match(memoryCode, /const structuredMemory = \{\s*sourceRequestUri,/);

const retrievalNodes = triage.nodes.filter(
  (node) =>
    node.type === 'n8n-nodes-base.postgres' &&
    String(node.parameters?.query ?? '').includes('online_eligible AS') &&
    String(node.parameters?.query ?? '').includes('ranked AS'),
);
assert.equal(retrievalNodes.length, 1, 'Expected exactly one WF-02 memory retrieval query');
const retrievalQuery = String(retrievalNodes[0].parameters.query)
  .replace(/\r\n/g, '\n')
  .replace(/\n+$/g, '');

assert.equal(
  retrievalQuery,
  standaloneRetrievalSql,
  'WF-02 PATH_V2 runtime SQL is not synchronized with the standalone SQL file',
);
assert.match(retrievalQuery, /AS request_path/);
assert.match(retrievalQuery, /memory\.endpoint_pattern = i\.request_path/);
assert.doesNotMatch(retrievalQuery, /memory\.endpoint_pattern = i\.request_uri/);
assert.match(retrievalQuery, /NORMALIZED_PATH_V2/);
assert.match(retrievalQuery, /STRUCTURED_PATH_V2/);
assert.match(retrievalQuery, /memory\.listener_key IS NULL OR memory\.listener_key = i\.listener_key/);
assert.match(retrievalQuery, /LIMIT 5/);

// PATH_V2 provenance labels must be accepted by the database constraint. Keep the
// legacy labels because historic EXACT_V1 data and optional vector retrieval remain valid.
assert.match(retrievalMethodMigration, /memory_retrieval_retrieval_method_check/);
for (const method of [
  'EXACT',
  'STRUCTURED',
  'VECTOR',
  'NORMALIZED_PATH_V2',
  'STRUCTURED_PATH_V2',
]) {
  assert.match(
    retrievalMethodMigration,
    new RegExp(`'${method}'`),
    `Migration 012 must allow retrieval method ${method}`,
  );
}
assert.match(retrievalMethodMigration, /VALUES\s*\(12,/);

// The normalization contract is intentionally deterministic and conservative:
// remove origin/query/fragment, preserve the path verbatim, and do not infer IDs.
function normalizePathV2(value) {
  if (!value) return null;
  let endpoint = String(value).trim();
  endpoint = endpoint.replace(/^[A-Za-z][A-Za-z0-9+.-]*:\/\/[^/]+/, '');
  const hashIndex = endpoint.indexOf('#');
  if (hashIndex >= 0) endpoint = endpoint.slice(0, hashIndex);
  const queryIndex = endpoint.indexOf('?');
  if (queryIndex >= 0) endpoint = endpoint.slice(0, queryIndex);
  endpoint = endpoint.trim();
  return endpoint || '/';
}

assert.equal(
  normalizePathV2('/demo/auth/callback?state=abc123&code=xyz'),
  '/demo/auth/callback',
);
assert.equal(
  normalizePathV2('/demo/auth/callback?state=different-value'),
  '/demo/auth/callback',
);
assert.equal(normalizePathV2('https://example.invalid/api/demo?x=1#fragment'), '/api/demo');
assert.equal(normalizePathV2('/users/123456/profile'), '/users/123456/profile');

console.log('WF-02/WF-04 deterministic PATH_V2 memory retrieval checks passed.');
