import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, '../..');

function read(relativePath) {
  return fs.readFileSync(path.join(root, relativePath), 'utf8')
    .replace(/\r\n/g, '\n')
    .trimEnd();
}

function sha256(value) {
  return crypto.createHash('sha256').update(value).digest('hex');
}

function stripAnsi(value) {
  return String(value ?? '').replace(/\x1B\[[0-?]*[ -/]*[@-~]/g, '');
}

function runPowerShell(args) {
  return spawnSync('pwsh', ['-NoProfile', '-NonInteractive', ...args], {
    cwd: root,
    encoding: 'utf8',
    env: {
      ...process.env,
      NO_COLOR: '1',
      TERM: 'dumb',
    },
  });
}

function byName(workflow, name) {
  const matches = workflow.nodes.filter((node) => node.name === name);
  assert.equal(matches.length, 1, `Expected exactly one node named ${name}`);
  return matches[0];
}

function executeCode(node, json) {
  const fn = new Function('$input', node.parameters.jsCode);
  return fn({
    first() {
      return { json };
    },
    all() {
      return [{ json }];
    },
  });
}

function escapeRegExp(value) {
  return value.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

const workflow = JSON.parse(read('n8n/workflows/06-experiment-batch.json'));
const migration = read('infra/database/migrations/005_experiment_batch_runner.sql');
const migrationV7 = read('infra/database/migrations/007_frozen_memory_snapshot.sql');
const frozenContextSql = read('infra/database/queries/wf02/load-static-context-crs.sql');
const cohortMemorySql = read('infra/database/queries/wf02/retrieve-validated-memories.sql');
const canonicalWf02Path = 'n8n/workflows/02-triage-one-event.json';
const canonicalWf02 = read(canonicalWf02Path);

assert.equal(workflow.name, '06 - WAF Triage - Experiment Batch');
assert.equal(Object.hasOwn(workflow, 'active'), false, 'Repository WF-06 must not contain active.');
assert.equal(workflow.nodes.length, 17);
assert.equal(byName(workflow, 'Finalize Experiment Batch').executeOnce, true, 'WF-06 finalization must execute once even when Loop Over Cohort Events returns multiple processed items.');

const expectedNodes = new Map([
  ['Manual Batch Form', 'n8n-nodes-base.formTrigger'],
  ['When Executed by Another Workflow', 'n8n-nodes-base.executeWorkflowTrigger'],
  ['Normalize Batch Request', 'n8n-nodes-base.code'],
  ['Prepare Experiment Batch', 'n8n-nodes-base.postgres'],
  ['Evaluate Batch Preparation', 'n8n-nodes-base.code'],
  ['Lease Acquired?', 'n8n-nodes-base.if'],
  ['Build Busy or Terminal Result', 'n8n-nodes-base.code'],
  ['Memory Synchronization Needed?', 'n8n-nodes-base.if'],
  ['Execute WF-04 Memory Synchronization', 'n8n-nodes-base.executeWorkflow'],
  ['Reload Experiment Batch State', 'n8n-nodes-base.postgres'],
  ['Evaluate Reloaded State', 'n8n-nodes-base.code'],
  ['Ready to Dispatch?', 'n8n-nodes-base.if'],
  ['Claim Deterministic Cohort Events', 'n8n-nodes-base.postgres'],
  ['Loop Over Cohort Events', 'n8n-nodes-base.splitInBatches'],
  ['Execute WF-02 Triage', 'n8n-nodes-base.executeWorkflow'],
  ['Finalize Experiment Batch', 'n8n-nodes-base.postgres'],
  ['Build Experiment Batch Result', 'n8n-nodes-base.code'],
]);

for (const [name, type] of expectedNodes) {
  assert.equal(byName(workflow, name).type, type, `${name} has an unexpected node type`);
}

const modelNodes = workflow.nodes.filter((node) => /openai|anthropic|langchain/i.test(String(node.type)));
assert.equal(modelNodes.length, 0, 'WF-06 must remain LLM-free.');

const postgresNodes = workflow.nodes.filter((node) => node.type === 'n8n-nodes-base.postgres');
assert.equal(postgresNodes.length, 4);
for (const node of postgresNodes) {
  assert.equal(node.parameters.operation, 'executeQuery');
  assert.equal(node.credentials.postgres.id, '__POSTGRES_CREDENTIAL_ID__');
  assert.equal(node.credentials.postgres.name, 'Postgres - WAF Triage');
}

assert.match(byName(workflow, 'Prepare Experiment Batch').parameters.query, /prepare_experiment_batch/);
assert.match(byName(workflow, 'Reload Experiment Batch State').parameters.query, /get_experiment_batch_state/);
assert.match(byName(workflow, 'Claim Deterministic Cohort Events').parameters.query, /claim_experiment_batch_events/);
assert.match(byName(workflow, 'Finalize Experiment Batch').parameters.query, /finish_experiment_batch/);

const loop = byName(workflow, 'Loop Over Cohort Events');
assert.equal(loop.parameters.batchSize, 1, 'WF-06 must execute WF-02 sequentially.');
const loopConnections = workflow.connections['Loop Over Cohort Events'].main;
assert.equal(loopConnections.length, 2);
assert.equal(loopConnections[0][0].node, 'Finalize Experiment Batch');
assert.equal(loopConnections[1][0].node, 'Execute WF-02 Triage');
assert.equal(workflow.connections['Execute WF-02 Triage'].main[0][0].node, 'Loop Over Cohort Events');

const wf02Call = byName(workflow, 'Execute WF-02 Triage');
const wf04Call = byName(workflow, 'Execute WF-04 Memory Synchronization');
assert.equal(wf02Call.parameters.workflowId.value, '__WF02_WORKFLOW_ID__');
assert.equal(wf04Call.parameters.workflowId.value, '__WF04_WORKFLOW_ID__');
assert.equal(wf02Call.parameters.options.waitForSubWorkflow, true);
assert.equal(wf04Call.parameters.options.waitForSubWorkflow, true);
assert.deepEqual(Object.keys(wf02Call.parameters.workflowInputs.value).sort(), ['event_id', 'experiment_run_id']);
assert.deepEqual(Object.keys(wf04Call.parameters.workflowInputs.value), ['analystValidationId']);

const trigger = byName(workflow, 'When Executed by Another Workflow');
assert.deepEqual(
  trigger.parameters.workflowInputs.values.map(({ name, type }) => ({ name, type })),
  [
    { name: 'experimentRunId', type: 'number' },
    { name: 'memoryProtocol', type: 'string' },
    { name: 'eventIds', type: 'string' },
    { name: 'eventFrom', type: 'string' },
    { name: 'eventUntil', type: 'string' },
    { name: 'applicationKeys', type: 'string' },
    { name: 'listenerKeys', type: 'string' },
    { name: 'sourceExperimentRunId', type: 'number' },
    { name: 'memorySourceExperimentRunId', type: 'number' },
    { name: 'maxEvents', type: 'number' },
  ],
);

const normalize = byName(workflow, 'Normalize Batch Request');
let normalized = executeCode(normalize, {
  experimentRunId: 42,
  eventIds: '[3, 1, 2]',
  maxEvents: 25,
})[0].json;
assert.equal(normalized.experimentRunId, 42);
assert.deepEqual(normalized.eventIds, [3, 1, 2]);
assert.equal(normalized.eventIdsJson, '[3,1,2]');
assert.equal(normalized.sourceExperimentRunId, null);
assert.equal(normalized.memoryProtocol, null);
assert.equal(normalized.maxEvents, 25);

normalized = executeCode(normalize, {
  experimentRunId: '42',
  eventIds: '3, 1; 2',
  maxEvents: '10',
})[0].json;
assert.deepEqual(normalized.eventIds, [3, 1, 2]);
assert.equal(normalized.maxEvents, 10);

normalized = executeCode(normalize, {
  experimentRunId: 43,
  eventIds: '',
  sourceExperimentRunId: 42,
  maxEvents: 100,
})[0].json;
assert.equal(normalized.sourceExperimentRunId, 42);
assert.deepEqual(normalized.eventIds, []);

assert.throws(
  () => executeCode(normalize, { experimentRunId: 1, eventIds: '1,1', maxEvents: 1 }),
  /duplicates/,
);
assert.throws(
  () => executeCode(normalize, {
    experimentRunId: 1,
    eventIds: '[1]',
    sourceExperimentRunId: 2,
    maxEvents: 1,
  }),
  /exactly one cohort source/,
);
assert.throws(
  () => executeCode(normalize, { experimentRunId: 1, eventIds: '', maxEvents: 101 }),
  /not greater than 100/,
);
assert.throws(
  () => executeCode(normalize, { experimentRunId: 0, eventIds: '', maxEvents: 1 }),
  /positive integer/,
);

const evaluatePreparation = byName(workflow, 'Evaluate Batch Preparation');
const prepared = executeCode(evaluatePreparation, {
  batch: {
    experimentRunId: 42,
    memoryEnabled: true,
    memoryProtocol: 'ONLINE_ADAPTIVE',
    memorySnapshotCount: 0,
    cohortSize: 3,
    contextCount: 3,
    conditionFingerprint: '0123456789abcdef0123456789abcdef',
    completedCount: 1,
    pendingCount: 2,
    batchState: 'AWAITING_FEEDBACK',
    leaseAcquired: true,
    leaseToken: '00000000-0000-4000-8000-000000000001',
  },
})[0].json;
assert.equal(prepared.batchState, 'AWAITING_FEEDBACK');
assert.throws(
  () => executeCode(evaluatePreparation, { batch: { experimentRunId: 1 } }),
  /missing memoryEnabled/,
);

for (const required of [
  'CREATE TABLE IF NOT EXISTS public.experiment_run_event',
  'CREATE TABLE IF NOT EXISTS public.experiment_run_context',
  'CREATE TABLE IF NOT EXISTS public.experiment_run_batch_definition',
  'CREATE TABLE IF NOT EXISTS public.experiment_run_batch_lease',
  'guard_experiment_run_member_mutation',
  'guard_experiment_run_definition_update',
  'guard_frozen_waf_event_mutation',
  'guard_frozen_context_version_mutation',
  'get_experiment_batch_state',
  'prepare_experiment_batch',
  'claim_experiment_batch_events',
  'finish_experiment_batch',
  "'AWAITING_FEEDBACK'",
  "'AWAITING_DECISION'",
  "'SYNC_MEMORY'",
  "'BUSY'",
  'source_experiment_run_id',
  'MD5_ORDERED_SEQUENCE_EVENT_IDS_V1',
  'MD5_ORDERED_CONTEXT_VERSION_IDS_V1',
  'MD5_CANONICAL_JSONB_NON_MEMORY_CONDITION_V1',
  'identical non-memory model, prompt, and configuration fields',
]) {
  assert.match(migration, new RegExp(escapeRegExp(required), 'i'));
}
assert.match(migration, /CASE WHEN v_run\.memory_enabled THEN 1 ELSE p_max_events END/);
assert.match(migration, /FULL OUTER JOIN supplied/);
assert.match(migration, /source_context\.context_version_id/);
assert.match(migration, /v_context_fingerprint IS DISTINCT FROM v_source_definition\.context_fingerprint/);
assert.match(migration, /GRANT SELECT ON public\.experiment_run_context TO thesis_ai_reader/);
assert.doesNotMatch(migration, /GRANT SELECT ON public\.experiment_run_batch_lease TO thesis_ai_reader/);


for (const required of [
  'CREATE TABLE IF NOT EXISTS public.experiment_run_memory_definition',
  'CREATE TABLE IF NOT EXISTS public.experiment_run_memory_snapshot',
  'CREATE TABLE IF NOT EXISTS public.experiment_run_cohort_selection',
  'FROZEN_PRIOR_PERIOD',
  'prepare_experiment_batch_v2',
  'memory source period must end before the held-out baseline cohort begins',
  'MD5_ORDERED_MEMORY_ID_VERSION_VALIDATION_V1',
  "VALUES (7, 'Add WF-06 frozen prior-period memory snapshots and temporal cohort selection')",
]) {
  assert.match(migrationV7, new RegExp(escapeRegExp(required), 'i'));
}
assert.match(migrationV7, /WHEN v_protocol = 'ONLINE_ADAPTIVE' THEN 1/);
assert.match(migrationV7, /event\.event_time >= p_event_from/);
assert.match(migrationV7, /event\.event_time < p_event_until/);
assert.match(migrationV7, /GRANT SELECT ON public\.experiment_run_memory_snapshot TO thesis_ai_reader/);

assert.match(frozenContextSql, /FROM public\.experiment_run_context/);
assert.match(frozenContextSql, /snapshot_mode/);
assert.match(frozenContextSql, /NOT sm\.use_snapshot[\s\S]*cv\.is_active\s*=\s*true/i);
assert.match(frozenContextSql, /erc\.usage_role = 'ORGANIZATION'/);
assert.match(frozenContextSql, /erc\.usage_role = 'APPLICATION'/);
assert.match(frozenContextSql, /erc\.usage_role = 'LISTENER'/);
assert.match(cohortMemorySql, /source_position\.sequence_number < current_position\.sequence_number/);
assert.match(cohortMemorySql, /current_position\.sequence_number IS NULL[\s\S]*source_event\.event_time < i\.current_event_time/);
assert.match(cohortMemorySql, /experiment_run_memory_snapshot/);
assert.match(cohortMemorySql, /FROZEN_PRIOR_PERIOD/);
assert.doesNotMatch(cohortMemorySql, /source_result\.experiment_run_id\s*<>/);

const canonical = JSON.parse(canonicalWf02);
assert.equal(canonical.name, '02 - WAF Triage - Triage One Event');
assert.equal(Object.hasOwn(canonical, 'active'), false);
assert.equal(canonical.nodes.filter((node) => node.name === 'WF-06 Subworkflow Trigger').length, 1);
assert.deepEqual(
  byName(canonical, 'WF-06 Subworkflow Trigger').parameters.workflowInputs.values,
  [
    { name: 'event_id', type: 'number' },
    { name: 'experiment_run_id', type: 'number' },
  ],
);
assert.equal(canonical.connections['WF-06 Subworkflow Trigger'].main[0][0].node, 'Validate Form Input');
assert.equal(
  String(byName(canonical, 'Load Static Context + CRS Metadata').parameters.query)
    .replace(/\r\n/g, '\n')
    .trimEnd(),
  frozenContextSql,
);
assert.match(byName(canonical, 'Load Static Context + CRS Metadata').parameters.query, /snapshot_mode/);
assert.match(byName(canonical, 'Load Static Context + CRS Metadata').parameters.query, /NOT sm\.use_snapshot/);
assert.equal(
  String(byName(canonical, 'Retrieve Validated Memories').parameters.query)
    .replace(/\r\n/g, '\n')
    .trimEnd(),
  cohortMemorySql,
);
assert.match(byName(canonical, 'Retrieve Validated Memories').parameters.query, /FROZEN_PRIOR_PERIOD/);

const wf02Execute = byName(workflow, 'Execute WF-02 Triage');
assert.equal(wf02Execute.parameters.workflowInputs.value.event_id, '={{ Number($json.event_id) }}');
assert.equal(wf02Execute.parameters.workflowInputs.value.experiment_run_id, '={{ Number($json.experiment_run_id) }}');
assert.equal(wf02Execute.parameters.workflowInputs.convertFieldsToString, false);

const validationRun = runPowerShell([
  '-File',
  path.join(root, 'tools', 'n8n-api-experiment-batch.ps1'),
  '-Action',
  'ValidateExperimentBatch',
]);
assert.equal(
  validationRun.status,
  0,
  `WF-06 validation helper failed.\nSTDOUT:\n${stripAnsi(validationRun.stdout)}\nSTDERR:\n${stripAnsi(validationRun.stderr)}`,
);
const validationOutput = `${stripAnsi(validationRun.stdout)}\n${stripAnsi(validationRun.stderr)}`;
assert.match(validationOutput, /Validated\s*:\s*True/i);
assert.match(validationOutput, /Wf02WorkflowPath\s*:/i);
assert.match(validationOutput, /FrozenContext\s*:/i);
assert.match(validationOutput, /ConditionControl\s*:/i);
assert.match(validationOutput, /Immutable, ordered, cloneable, fingerprinted/i);

console.log('WF-06 experiment-batch workflow, canonical WF-02 integration, and orchestration checks passed.');
