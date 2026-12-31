import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, '../..');

function read(relativePath) {
  return fs.readFileSync(path.join(root, relativePath), 'utf8')
    .replace(/\r\n/g, '\n')
    .trimEnd();
}

function stripAnsi(value) {
  return String(value ?? '').replace(/\x1B\[[0-?]*[ -/]*[@-~]/g, '');
}

function runPowerShell(argumentsList) {
  return spawnSync(
    'pwsh',
    ['-NoProfile', '-NonInteractive', ...argumentsList],
    {
      cwd: root,
      encoding: 'utf8',
      env: {
        ...process.env,
        NO_COLOR: '1',
        TERM: 'dumb',
      },
    },
  );
}

const workflow = JSON.parse(read('n8n/workflows/04-create-validated-memory.json'));
const loadSql = read('infra/database/queries/wf04/load-memory-candidate.sql');
const upsertSql = read('infra/database/queries/wf04/upsert-validated-memory.sql');

assert.equal(workflow.name, '04 - WAF Triage - Create Validated Memory');
assert.equal(Object.hasOwn(workflow, 'active'), false, 'Repository workflow must not contain active.');
assert.equal(workflow.nodes.length, 6);

const byName = new Map(workflow.nodes.map((node) => [node.name, node]));
const trigger = byName.get('When Executed by Another Workflow');
const validate = byName.get('Validate Memory Request');
const load = byName.get('Load Memory Candidate');
const normalize = byName.get('Normalize Validated Memory');
const persist = byName.get('Create or Supersede Validated Memory');
const result = byName.get('Build Memory Result');

for (const node of [trigger, validate, load, normalize, persist, result]) assert.ok(node);

assert.equal(trigger.type, 'n8n-nodes-base.executeWorkflowTrigger');
assert.deepEqual(trigger.parameters.workflowInputs.values, [{ name: 'analystValidationId', type: 'number' }]);
assert.equal(validate.type, 'n8n-nodes-base.code');
assert.equal(load.type, 'n8n-nodes-base.postgres');
assert.equal(normalize.type, 'n8n-nodes-base.code');
assert.equal(persist.type, 'n8n-nodes-base.postgres');
assert.equal(result.type, 'n8n-nodes-base.code');

const modelNodes = workflow.nodes.filter((node) => /openai|anthropic|langchain/i.test(String(node.type)));
assert.equal(modelNodes.length, 0, 'WF-04 V1 must remain LLM-free.');

const postgresNodes = workflow.nodes.filter((node) => node.type === 'n8n-nodes-base.postgres');
assert.equal(postgresNodes.length, 2);
for (const node of postgresNodes) {
  assert.equal(node.parameters.operation, 'executeQuery');
  assert.equal(node.credentials.postgres.id, '__POSTGRES_CREDENTIAL_ID__');
  assert.equal(node.credentials.postgres.name, 'Postgres - WAF Triage');
}

assert.equal(String(load.parameters.query).replace(/\r\n/g, '\n').trimEnd(), loadSql);
assert.equal(String(persist.parameters.query).replace(/\r\n/g, '\n').trimEnd(), upsertSql);
assert.match(String(load.parameters.options.queryReplacement), /analystValidationId/);
assert.match(String(persist.parameters.options.queryReplacement), /structuredMemoryJson/);

assert.match(loadSql, /reusable_knowledge/);
assert.match(loadSql, /validation_purpose/);
assert.match(loadSql, /triage_event_id/);
assert.match(loadSql, /tr\.attempt_number/);
assert.match(upsertSql, /pg_advisory_xact_lock/);
assert.match(upsertSql, /status = 'SUPERSEDED'/);
assert.match(upsertSql, /'EXISTING' AS memory_action/);
assert.match(upsertSql, /source_validation_id/);
assert.match(upsertSql, /latest_memory/);
assert.match(upsertSql, /COALESCE\(s\.latest_version, 0\) \+ 1/);
assert.match(upsertSql, /COALESCE\(s\.current_memory_id, s\.latest_memory_id\)/);

function executeCode(node, json) {
  const fn = new Function('$input', node.parameters.jsCode);
  return fn({ first() { return { json }; } });
}

const validated = executeCode(validate, { analystValidationId: 42 });
assert.equal(validated[0].json.analystValidationId, 42);
assert.throws(() => executeCode(validate, { analystValidationId: 0 }), /positive integer/);
assert.throws(() => executeCode(validate, { analystValidationId: 1.5 }), /positive integer/);

const syntheticCandidate = {
  requested_validation_id: 42,
  analyst_validation_id: 42,
  event_id: 1001,
  triage_result_id: 77,
  validation_purpose: 'FEEDBACK',
  analyst_classification: 'FALSE_POSITIVE',
  comment: 'Example documents may contain SQL syntax and programming code.',
  reusable_knowledge: true,
  application_key: 'preview-app',
  listener_key: 'preview-listener',
  rule_id: '942450',
  rule_family: 'SQLI',
  request_uri: '/api/demo/render?mode=sample',
  match_variable: 'ARGS:examples.0.text',
  initial_classification: 'TRUE_POSITIVE',
  attempt_number: 1,
  experiment_run_id: 3,
  triage_event_id: 1001,
  validation_found: true,
  event_found: true,
  triage_found: true,
};

const normalized = executeCode(normalize, syntheticCandidate)[0].json;
assert.equal(normalized.sourceValidationId, 42);
assert.equal(normalized.applicationKey, 'preview-app');
assert.equal(normalized.listenerKey, 'preview-listener');
assert.equal(normalized.ruleId, '942450');
assert.equal(normalized.ruleFamily, 'SQLI');
assert.equal(normalized.endpointPattern, '/api/demo/render?mode=sample');
assert.equal(normalized.matchVariablePattern, 'ARGS:examples.0.text');
assert.equal(normalized.fact, syntheticCandidate.comment);
assert.equal(normalized.structuredMemory.normalization, 'DETERMINISTIC_EXACT_V1');
assert.equal(normalized.structuredMemory.sourceAttemptNumber, 1);
assert.equal(normalized.structuredMemory.analystClassification, 'FALSE_POSITIVE');
assert.equal(normalized.structuredMemory.initialClassification, 'TRUE_POSITIVE');
assert.equal(JSON.parse(normalized.structuredMemoryJson).sourceValidationId, 42);

assert.throws(
  () => executeCode(normalize, { ...syntheticCandidate, validation_purpose: 'GROUND_TRUTH' }),
  /FEEDBACK/,
);
assert.throws(
  () => executeCode(normalize, { ...syntheticCandidate, reusable_knowledge: false }),
  /reusable_knowledge/,
);
assert.throws(
  () => executeCode(normalize, { ...syntheticCandidate, comment: '   ' }),
  /non-empty analyst comment/,
);
assert.throws(
  () => executeCode(normalize, { ...syntheticCandidate, triage_event_id: 1002 }),
  /same event/,
);
assert.throws(
  () => executeCode(normalize, { ...syntheticCandidate, attempt_number: 2 }),
  /attempt_number=1/,
);
assert.throws(
  () => executeCode(normalize, { ...syntheticCandidate, application_key: null, listener_key: null }),
  /application or listener scope/,
);
assert.throws(
  () => executeCode(normalize, { ...syntheticCandidate, rule_id: null, rule_family: null }),
  /rule ID or rule-family scope/,
);
assert.throws(
  () => executeCode(normalize, { ...syntheticCandidate, analyst_classification: 'UNKNOWN' }),
  /source classification is invalid/,
);
assert.throws(
  () => executeCode(normalize, { ...syntheticCandidate, application_key: 'bad\nscope' }),
  /applicationKey is invalid/,
);

const built = executeCode(result, {
  memory_id: '9',
  memory_action: 'CREATED',
  status: 'VALIDATED',
  version: 1,
  source_validation_id: '42',
  supersedes_memory_id: null,
  application_key: 'preview-app',
  listener_key: 'preview-listener',
  rule_id: '942450',
  rule_family: 'SQLI',
  endpoint_pattern: '/api/demo/render?mode=sample',
  match_variable_pattern: 'ARGS:examples.0.text',
  fact: syntheticCandidate.comment,
  structured_memory: normalized.structuredMemory,
  created_at: '2026-09-01T20:00:00Z',
})[0].json;
assert.equal(built.memoryId, 9);
assert.equal(built.memoryAction, 'CREATED');
assert.equal(built.status, 'VALIDATED');
assert.equal(built.sourceValidationId, 42);
assert.equal(built.supersedesMemoryId, null);

assert.throws(
  () => executeCode(result, { ...built, memory_id: 0, memory_action: 'CREATED', source_validation_id: 42, structured_memory: {} }),
  /memory_item row/,
);
assert.throws(
  () => executeCode(result, {
    memory_id: 9,
    memory_action: 'INVALID',
    status: 'VALIDATED',
    version: 1,
    source_validation_id: 42,
    fact: 'fact',
    structured_memory: {},
  }),
  /memory action is invalid/,
);
assert.throws(
  () => executeCode(result, {
    memory_id: 9,
    memory_action: 'EXISTING',
    status: 'REVOKED',
    version: 1,
    source_validation_id: 42,
    fact: 'fact',
    structured_memory: {},
  }),
  /not VALIDATED/,
);
assert.throws(
  () => executeCode(result, {
    memory_id: 9,
    memory_action: 'EXISTING',
    status: 'VALIDATED',
    version: 1,
    source_validation_id: 42,
    fact: 'fact',
    structured_memory: '{broken',
  }),
  /not valid JSON/,
);

const sqlSyncRun = runPowerShell([
  '-File',
  path.join(root, 'infra', 'database', 'queries', 'verify-sync.ps1'),
]);
assert.equal(
  sqlSyncRun.status,
  0,
  `WF-04 SQL synchronization failed.\nSTDOUT:\n${stripAnsi(sqlSyncRun.stdout)}\nSTDERR:\n${stripAnsi(sqlSyncRun.stderr)}`,
);

const validationRun = runPowerShell([
  '-File',
  path.join(root, 'tools', 'n8n-api.ps1'),
  '-Action',
  'ValidateMemory',
]);
assert.equal(
  validationRun.status,
  0,
  `WF-04 PowerShell validation failed.\nSTDOUT:\n${stripAnsi(validationRun.stdout)}\nSTDERR:\n${stripAnsi(validationRun.stderr)}`,
);
const validationOutput = stripAnsi(validationRun.stdout);
assert.match(validationOutput, /Validated\s*:\s*True/i);
assert.match(validationOutput, /deterministic V1/i);

console.log('WF-04 validated-memory workflow checks passed.');
