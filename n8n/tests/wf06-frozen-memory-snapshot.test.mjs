import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
const read = (relative) => fs.readFileSync(path.join(root, relative), 'utf8').replace(/\r\n/g, '\n').trimEnd();
const workflow = JSON.parse(read('n8n/workflows/06-experiment-batch.json'));
const migration = read('infra/database/migrations/007_frozen_memory_snapshot.sql');
const memorySql = read('infra/database/queries/wf02/retrieve-validated-memories.sql');
const canonicalWf02 = JSON.parse(read('n8n/workflows/02-triage-one-event.json'));
const apiHelper = read('tools/n8n-api-experiment-batch.ps1');

const byName = (name) => {
  const matches = workflow.nodes.filter((node) => node.name === name);
  assert.equal(matches.length, 1, `Expected exactly one ${name} node`);
  return matches[0];
};

const executeCode = (node, json) => {
  const fn = new Function('$input', node.parameters.jsCode);
  return fn({ first: () => ({ json }), all: () => [{ json }] });
};

assert.match(migration, /memory_protocol IN \('NONE', 'ONLINE_ADAPTIVE', 'FROZEN_PRIOR_PERIOD'\)/);
assert.match(migration, /CREATE TABLE IF NOT EXISTS public\.experiment_run_memory_snapshot/);
assert.match(migration, /memory source period must end before the held-out baseline cohort begins/i);
assert.match(migration, /FROZEN_PRIOR_PERIOD must clone the completed memory-disabled baseline cohort/i);
assert.match(migration, /event\.event_time >= p_event_from/);
assert.match(migration, /event\.event_time < p_event_until/);
assert.match(migration, /WHEN v_protocol = 'ONLINE_ADAPTIVE' THEN 1/);
assert.match(migration, /VALUES \(7, 'Add WF-06 frozen prior-period memory snapshots and temporal cohort selection'\)/);

assert.match(memorySql, /experiment_run_memory_snapshot/);
assert.match(memorySql, /p\.memory_protocol = 'FROZEN_PRIOR_PERIOD'/);
assert.match(memorySql, /p\.memory_protocol = 'ONLINE_ADAPTIVE'/);
assert.match(memorySql, /source_position\.sequence_number < current_position\.sequence_number/);
const frozenSection = memorySql.split('frozen_eligible AS (')[1].split('),\neligible AS (')[0];
assert.doesNotMatch(frozenSection, /memory\.status = 'VALIDATED'/);

const prepare = byName('Prepare Experiment Batch');
assert.match(prepare.parameters.query, /prepare_experiment_batch_v2/);
assert.match(prepare.parameters.options.queryReplacement, /memorySourceExperimentRunId/);
assert.match(prepare.parameters.options.queryReplacement, /applicationKeysJson/);
assert.match(prepare.parameters.options.queryReplacement, /listenerKeysJson/);

const triggerInputs = byName('When Executed by Another Workflow').parameters.workflowInputs.values.map(({ name, type }) => ({ name, type }));
assert.deepEqual(triggerInputs, [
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
]);

const normalize = byName('Normalize Batch Request');
let result = executeCode(normalize, {
  experimentRunId: 100,
  memoryProtocol: 'FROZEN_PRIOR_PERIOD',
  sourceExperimentRunId: 90,
  memorySourceExperimentRunId: 80,
  maxEvents: 100,
})[0].json;
assert.equal(result.memoryProtocol, 'FROZEN_PRIOR_PERIOD');
assert.equal(result.sourceExperimentRunId, 90);
assert.equal(result.memorySourceExperimentRunId, 80);
assert.equal(result.maxEvents, 100);

result = executeCode(normalize, {
  experimentRunId: 101,
  memoryProtocol: 'NONE',
  eventFrom: '2026-05-01T00:00:00Z',
  eventUntil: '2026-07-01T00:00:00Z',
  applicationKeys: 'APP-B, APP-A, APP-B',
  listenerKeys: '["LISTENER-B", "LISTENER-A"]',
  maxEvents: 50,
})[0].json;
assert.equal(result.eventFrom, '2026-05-01T00:00:00.000Z');
assert.equal(result.eventUntil, '2026-07-01T00:00:00.000Z');
assert.deepEqual(result.applicationKeys, ['APP-A', 'APP-B']);
assert.deepEqual(result.listenerKeys, ['LISTENER-A', 'LISTENER-B']);
assert.equal(result.applicationKeysJson, '["APP-A","APP-B"]');

assert.throws(() => executeCode(normalize, {
  experimentRunId: 1,
  memoryProtocol: 'NONE',
  memorySourceExperimentRunId: 2,
}), /valid only for FROZEN_PRIOR_PERIOD/);
assert.throws(() => executeCode(normalize, {
  experimentRunId: 1,
  eventIds: '1,2',
  eventFrom: '2026-05-01T00:00:00Z',
  eventUntil: '2026-06-01T00:00:00Z',
}), /exactly one cohort source/);
assert.throws(() => executeCode(normalize, {
  experimentRunId: 1,
  applicationKeys: 'APP-A',
}), /filters require eventFrom\/eventUntil/);

const evaluate = byName('Evaluate Batch Preparation');
const frozenPrepared = executeCode(evaluate, {
  batch: {
    experimentRunId: 101,
    memoryEnabled: true,
    memoryProtocol: 'FROZEN_PRIOR_PERIOD',
    memorySnapshotCount: 4,
    cohortSize: 2500,
    contextCount: 3,
    conditionFingerprint: 'abc',
    completedCount: 0,
    pendingCount: 2500,
    batchState: 'READY',
    leaseAcquired: true,
    leaseToken: '00000000-0000-4000-8000-000000000001',
  },
})[0].json;
assert.equal(frozenPrepared.memorySnapshotCount, 4);
assert.throws(() => executeCode(evaluate, {
  batch: {
    experimentRunId: 102,
    memoryEnabled: true,
    memoryProtocol: 'FROZEN_PRIOR_PERIOD',
    memorySnapshotCount: 0,
    cohortSize: 2,
    contextCount: 3,
    conditionFingerprint: 'abc',
    completedCount: 0,
    pendingCount: 2,
    batchState: 'READY',
    leaseAcquired: false,
  },
}), /returned no memory snapshot/);

assert.equal(canonicalWf02.nodes.find((node) => node.name === 'WF-06 Subworkflow Trigger').type, 'n8n-nodes-base.executeWorkflowTrigger');
assert.match(canonicalWf02.nodes.find((node) => node.name === 'Retrieve Validated Memories').parameters.query, /experiment_run_memory_snapshot/);
assert.match(apiHelper, /007_frozen_memory_snapshot\.sql/);
assert.match(apiHelper, /FrozenPriorPeriodBatchSize/);
assert.match(apiHelper, /MemoryProtocols/);

// WF06_FORM_USABILITY_REGRESSION
const manualFormFields = byName('Manual Batch Form').parameters.formFields.values;
const manualField = (name) => manualFormFields.find((field) => field.fieldName === name);
const formHelpHtml = manualFormFields
  .filter((field) => field.fieldType === 'html')
  .map((field) => String(field.html || ''))
  .join('\n');
assert.equal(manualField('eventFrom').placeholder, 'e.g. 2026-05-01T00:00:00Z');
assert.equal(manualField('eventUntil').placeholder, 'e.g. 2026-07-01T00:00:00Z');
assert.match(formHelpHtml, /Application identifier stored on WAF events, e\.g\. APP-002\./);
assert.match(formHelpHtml, /WAF listener identifier, e\.g\. HttpsListener-APP-002-PROD\./);
assert.match(formHelpHtml, /validated Month-1 memories are frozen for this treatment/);
assert.ok(manualFormFields.filter((field) => field.fieldType === 'html').every((field) => /<small>/.test(field.html)), 'WF-06 helper text must render in a smaller font.');
for (const name of ['applicationKeys', 'listenerKeys', 'memorySourceExperimentRunId']) {
  assert.ok(String(manualField(name).fieldLabel || '').length > 0, `${name} must keep a non-empty n8n fieldLabel`);
}

result = executeCode(normalize, {
  experimentRunId: 103,
  memoryProtocol: 'NONE',
  eventIds: '1',
  sourceExperimentRunId: 0,
  memorySourceExperimentRunId: 0,
  maxEvents: 1,
})[0].json;
assert.equal(result.sourceExperimentRunId, null);
assert.equal(result.memorySourceExperimentRunId, null);

console.log('WF-06 frozen prior-period memory snapshot and temporal cohort checks passed.');
