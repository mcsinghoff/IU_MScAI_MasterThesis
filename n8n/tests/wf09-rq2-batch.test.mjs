import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import zlib from 'node:zlib';

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, '../..');
const read = (relative) => fs.readFileSync(path.join(root, relative), 'utf8').replace(/\r\n/g, '\n').trimEnd();

const workflow = JSON.parse(zlib.gunzipSync(Buffer.from(read('n8n/workflows/09-rq2-exclusion-evaluation-batch.json.gz.b64').replace(/\s/g, ''), 'base64')).toString('utf8'));
const migration = read('infra/database/migrations/017_wf09_rq2_exclusion_batch.sql');
const helper = read('tools/n8n-api-rq2-batch.ps1');
const dispatcher = read('tools/n8n-api.ps1');
const docs = read('docs/workflows/wf09-rq2-exclusion-batch.md');

const byName = (name) => {
  const matches = workflow.nodes.filter((node) => node.name === name);
  assert.equal(matches.length, 1, `Expected exactly one node named ${name}`);
  return matches[0];
};

assert.equal(workflow.name, '09 - WAF Triage - RQ2 Exclusion Evaluation Batch');
assert.equal(Object.hasOwn(workflow, 'active'), false);
assert.equal(workflow.nodes.length, 17);
assert.equal(new Set(workflow.nodes.map((node) => node.id)).size, 17);
assert.equal(new Set(workflow.nodes.map((node) => node.name)).size, 17);

const names = new Set(workflow.nodes.map((node) => node.name));
for (const [source, definition] of Object.entries(workflow.connections)) {
  assert.ok(names.has(source), `Missing connection source ${source}`);
  for (const [outputType, outputs] of Object.entries(definition)) {
    assert.ok(Array.isArray(outputs), `${source}.${outputType} must be an array`);
    for (const branch of outputs) {
      assert.ok(Array.isArray(branch), `${source}.${outputType} must contain branch arrays`);
      for (const edge of branch) assert.ok(names.has(edge.node), `Missing connection target ${edge.node}`);
    }
  }
}

const postgresNodes = workflow.nodes.filter((node) => node.type === 'n8n-nodes-base.postgres');
assert.equal(postgresNodes.length, 4);
for (const node of postgresNodes) {
  assert.equal(node.credentials.postgres.id, '__POSTGRES_CREDENTIAL_ID__');
  assert.equal(node.parameters.operation, 'executeQuery');
}

const queryFiles = {
  'Prepare Frozen RQ2 Batch': 'prepare-batch.sql',
  'Claim Frozen RQ2 Items': 'claim-items.sql',
  'Complete Frozen RQ2 Item': 'complete-item.sql',
  'Finalize Frozen RQ2 Batch': 'finalize-batch.sql',
};
for (const [nodeName, fileName] of Object.entries(queryFiles)) {
  assert.equal(byName(nodeName).parameters.query.trim(), read(`infra/database/queries/wf09/${fileName}`));
}

for (const node of workflow.nodes.filter((candidate) => candidate.type === 'n8n-nodes-base.code')) {
  assert.doesNotThrow(() => new Function('$input', '$', node.parameters.jsCode), `Code node ${node.name} must compile`);
}

const executeNodes = workflow.nodes.filter((node) => node.type === 'n8n-nodes-base.executeWorkflow');
assert.equal(executeNodes.length, 1);
assert.equal(executeNodes[0].parameters.workflowId.value, '__WF08_WORKFLOW_ID__');
assert.equal(executeNodes[0].parameters.workflowId.cachedResultName, '08 - WAF Triage - Exclusion Recommendation and Review');
assert.equal(executeNodes[0].parameters.options.waitForSubWorkflow, true);
assert.equal(workflow.nodes.filter((node) => /openAi|httpRequest|azure|microsoft/i.test(String(node.type))).length, 0);

const serialized = JSON.stringify(workflow);
assert.match(serialized, /RQ2-FINAL-JULY-AUGUST-2026/);
assert.match(serialized, /210,265,298,316,343,357/);
assert.match(serialized, /expectedItemCount/);
assert.match(serialized, /486/);
assert.match(serialized, /sha256:\[0-9a-f\]\{64\}/i);
assert.match(serialized, /__WF09_ARTIFACT_REVISION__/);

assert.match(migration, /CREATE TABLE IF NOT EXISTS public\.rq2_exclusion_batch/);
assert.match(migration, /CREATE TABLE IF NOT EXISTS public\.rq2_exclusion_batch_item/);
assert.match(migration, /wf09_prepare_rq2_batch/);
assert.match(migration, /wf09_claim_rq2_batch_items/);
assert.match(migration, /wf09_complete_rq2_batch_item/);
assert.match(migration, /wf09_finalize_rq2_batch/);
assert.match(migration, /eev\.ground_truth_label = 'FALSE_POSITIVE'/);
assert.match(migration, /eev\.treatment_triage_result_id/);
assert.match(migration, /tr\.experiment_run_id = ee\.treatment_experiment_run_id/);
assert.match(migration, /tr\.attempt_number = 1/);
assert.match(migration, /NOT \(eev\.event_id = ANY\(v_excluded_event_ids\)\)/);
assert.match(migration, /v_rec\.source_revision IS DISTINCT FROM v_batch\.source_revision/);
assert.match(migration, /recommendation\.source_triage_result_id = item\.source_triage_result_id/);
assert.match(migration, /recommendation\.source_revision = v_batch\.source_revision/);
assert.match(migration, /VALUES \(17,'Add WF-09 frozen resumable RQ2 exclusion-evaluation batch runner'\)/);
assert.doesNotMatch(migration, /GROUP BY\s+[^;]*(rule_id|rule_group|match_variable|selector)/i, 'WF-09 must not semantically deduplicate the event cohort');

assert.match(helper, /ValidateRq2Batch/);
assert.match(helper, /InspectRq2Batch/);
assert.match(helper, /SyncRq2Batch/);
assert.match(helper, /RequiredSchemaVersion = 17/);
assert.match(helper, /SemanticDeduplication = 'Disabled/);
assert.match(dispatcher, /'ValidateRq2Batch'.*WF-09/s);
assert.match(dispatcher, /'InspectRq2Batch'.*WF-09/s);
assert.match(dispatcher, /'SyncRq2Batch'.*WF-09/s);
assert.match(docs, /no semantic deduplication/i);
assert.match(docs, /486/);
assert.match(docs, /Exact retries are handled separately/i);

console.log('WF-09 frozen cohort, resumability, child-workflow, SQL synchronization, and no-semantic-deduplication tests passed.');
