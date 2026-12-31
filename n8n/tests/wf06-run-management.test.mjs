import assert from 'node:assert/strict';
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

function byName(workflow, name) {
  const matches = workflow.nodes.filter((node) => node.name === name);
  assert.equal(matches.length, 1, `Expected exactly one node named ${name}`);
  return matches[0];
}

function executeCode(node, json, lookups = {}) {
  const fn = new Function('$input', '$', node.parameters.jsCode);
  return fn(
    {
      first() { return { json }; },
      all() { return [{ json }]; },
    },
    (name) => ({
      first() {
        if (!(name in lookups)) throw new Error(`Missing lookup for ${name}`);
        return { json: lookups[name] };
      },
    }),
  );
}

const workflow = JSON.parse(read('n8n/workflows/06-experiment-run-manager.json'));
const migration = read('infra/database/migrations/011_wf06_run_management.sql');

assert.equal(workflow.name, '06 - WAF Triage - Experiment Run Manager');
assert.equal(Object.hasOwn(workflow, 'active'), false, 'Repository run manager must not contain active.');
assert.equal(workflow.nodes.length, 7);

const expected = new Map([
  ['Experiment Run Form', 'n8n-nodes-base.formTrigger'],
  ['When Executed by Another Workflow', 'n8n-nodes-base.executeWorkflowTrigger'],
  ['Normalize Run Request', 'n8n-nodes-base.code'],
  ['Resolve or Create Experiment Run', 'n8n-nodes-base.postgres'],
  ['Build WF-06 Request', 'n8n-nodes-base.code'],
  ['Execute WF-06 Experiment Batch', 'n8n-nodes-base.executeWorkflow'],
  ['Build Run Management Result', 'n8n-nodes-base.code'],
]);
for (const [name, type] of expected) assert.equal(byName(workflow, name).type, type);

const modelNodes = workflow.nodes.filter((node) => /openai|anthropic|langchain/i.test(String(node.type)));
assert.equal(modelNodes.length, 0, 'Run manager must remain LLM-free.');

const postgres = byName(workflow, 'Resolve or Create Experiment Run');
assert.match(postgres.parameters.query, /resolve_experiment_run_v1/);
assert.equal(postgres.credentials.postgres.id, '__POSTGRES_CREDENTIAL_ID__');

const wf06Call = byName(workflow, 'Execute WF-06 Experiment Batch');
assert.equal(wf06Call.parameters.workflowId.value, '__WF06_WORKFLOW_ID__');
assert.equal(wf06Call.parameters.options.waitForSubWorkflow, true);
assert.deepEqual(
  Object.keys(wf06Call.parameters.workflowInputs.value).sort(),
  [
    'applicationKeys', 'eventFrom', 'eventIds', 'eventUntil', 'experimentRunId',
    'listenerKeys', 'maxEvents', 'memoryProtocol', 'memorySourceExperimentRunId',
    'sourceExperimentRunId',
  ].sort(),
);

const normalize = byName(workflow, 'Normalize Run Request');
let normalized = executeCode(normalize, {
  action: 'CREATE_BASELINE',
  runName: 'smoke-baseline',
  modelName: 'gpt-test',
  reasoningEffort: 'medium',
  textVerbosity: 'medium',
  eventIds: '1,2,3',
  maxEvents: 25,
})[0].json;
assert.equal(normalized.action, 'CREATE_BASELINE');
assert.equal(normalized.runRequest.modelName, 'gpt-test');
assert.equal(normalized.eventIds, '1,2,3');
assert.equal(normalized.maxEvents, 25);

normalized = executeCode(normalize, {
  action: 'CREATE_ONLINE_ADAPTIVE',
  runName: 'smoke-online',
  sourceExperimentRunId: 7,
  maxEvents: 25,
})[0].json;
assert.equal(normalized.sourceExperimentRunId, 7);
assert.equal(normalized.modelName, '');

normalized = executeCode(normalize, {
  action: 'CREATE_FROZEN_TREATMENT',
  runName: 'smoke-frozen',
  sourceExperimentRunId: 7,
  memorySourceExperimentRunId: 8,
  maxEvents: 100,
})[0].json;
assert.equal(normalized.memorySourceExperimentRunId, 8);

normalized = executeCode(normalize, {
  action: 'RESUME',
  experimentRunId: 9,
  maxEvents: 25,
})[0].json;
assert.equal(normalized.experimentRunId, 9);

assert.throws(
  () => executeCode(normalize, { action: 'CREATE_BASELINE', runName: 'x', eventIds: '1', maxEvents: 25 }),
  /requires modelName/,
);
assert.throws(
  () => executeCode(normalize, {
    action: 'CREATE_ONLINE_ADAPTIVE', runName: 'x', sourceExperimentRunId: 7, eventIds: '1', maxEvents: 25,
  }),
  /exactly one cohort source/,
);
assert.throws(
  () => executeCode(normalize, { action: 'RESUME', experimentRunId: 9, eventIds: '1', maxEvents: 25 }),
  /RESUME accepts only/,
);

const build = byName(workflow, 'Build WF-06 Request');
const baselineNormalized = executeCode(normalize, {
  action: 'CREATE_BASELINE',
  runName: 'baseline-build',
  modelName: 'gpt-test',
  eventIds: '1,2',
  maxEvents: 25,
})[0].json;
let built = executeCode(
  build,
  { run: { experimentRunId: 101, runName: 'baseline-build', created: true } },
  { 'Normalize Run Request': baselineNormalized },
)[0].json;
assert.equal(built.wf06Request.experimentRunId, 101);
assert.equal(built.wf06Request.memoryProtocol, 'NONE');
assert.equal(built.wf06Request.eventIds, '1,2');
assert.equal(built.wf06Request.sourceExperimentRunId, 0);

const onlineNormalized = executeCode(normalize, {
  action: 'CREATE_ONLINE_ADAPTIVE',
  runName: 'online-build',
  sourceExperimentRunId: 101,
  maxEvents: 25,
})[0].json;
built = executeCode(
  build,
  { run: { experimentRunId: 102, runName: 'online-build', created: true } },
  { 'Normalize Run Request': onlineNormalized },
)[0].json;
assert.equal(built.wf06Request.memoryProtocol, 'ONLINE_ADAPTIVE');
assert.equal(built.wf06Request.sourceExperimentRunId, 101);
assert.equal(built.wf06Request.eventIds, '');

const frozenNormalized = executeCode(normalize, {
  action: 'CREATE_FROZEN_TREATMENT',
  runName: 'frozen-build',
  sourceExperimentRunId: 101,
  memorySourceExperimentRunId: 55,
  maxEvents: 100,
})[0].json;
built = executeCode(
  build,
  { run: { experimentRunId: 103, runName: 'frozen-build', created: true } },
  { 'Normalize Run Request': frozenNormalized },
)[0].json;
assert.equal(built.wf06Request.memoryProtocol, 'FROZEN_PRIOR_PERIOD');
assert.equal(built.wf06Request.sourceExperimentRunId, 101);
assert.equal(built.wf06Request.memorySourceExperimentRunId, 55);

const resumeNormalized = executeCode(normalize, {
  action: 'RESUME', experimentRunId: 103, maxEvents: 25,
})[0].json;
built = executeCode(
  build,
  { run: { experimentRunId: 103, runName: 'frozen-build', created: false } },
  { 'Normalize Run Request': resumeNormalized },
)[0].json;
assert.equal(built.wf06Request.memoryProtocol, 'AUTO');
assert.equal(built.wf06Request.sourceExperimentRunId, 0);

for (const required of [
  'CREATE TABLE IF NOT EXISTS public.experiment_run_request',
  'resolve_experiment_run_v1',
  'CREATE_BASELINE',
  'CREATE_ONLINE_ADAPTIVE',
  'CREATE_FROZEN_TREATMENT',
  'RESUME',
  "'waf-triage-v1'",
  "'OpenAI'",
  'reusedByRunName',
  'experiment_run_request',
  'GRANT EXECUTE ON FUNCTION public.resolve_experiment_run_v1(jsonb) TO waf_triage_agent',
  "VALUES (11, 'Add WF-06 n8n experiment run management')",
]) {
  assert.match(migration, new RegExp(required.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')));
}

console.log('WF-06 run-management static tests passed.');
