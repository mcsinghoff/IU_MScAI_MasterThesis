// Runs only against a disposable PostgreSQL database created by CI. Never run
// this fixture loader against the Azure thesis database: it adds synthetic rows.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
if (process.env.WF07_DISPOSABLE_DATABASE !== 'true') {
  throw new Error('Set WF07_DISPOSABLE_DATABASE=true only for a disposable local/CI database.');
}
const workflow = JSON.parse(fs.readFileSync(path.join(root, 'n8n/workflows/07-evaluation-and-export.json'), 'utf8'));
function psql(sql, variables = {}, expectError = null, role = 'waf_triage_agent') {
  assert.ok(['waf_triage_agent', 'thesis_ai_reader'].includes(role));
  const args = ['-X', '-q', '-t', '-A', '-v', 'ON_ERROR_STOP=1'];
  for (const [key, value] of Object.entries(variables)) args.push('-v', `${key}=${JSON.stringify(value)}`);
  const result = spawnSync('psql', [...args, '-f', '-'], {
    cwd: root, input: `SET ROLE ${role};\n${sql}\n`, encoding: 'utf8', maxBuffer: 20 * 1024 * 1024,
  });
  if (expectError) {
    assert.notEqual(result.status, 0, 'Expected SQL rejection.');
    assert.match(result.stderr, expectError);
    return;
  }
  assert.equal(result.status, 0, `PostgreSQL failure: ${result.stderr}\n${result.stdout}`);
  return result.stdout.trim();
}
psql('\\i infra/database/migrations/tests/fixtures/wf07-protocol.sql');
psql('\\i infra/database/migrations/010_wf07_release_integrity.sql');
psql('\\i infra/database/migrations/011_wf06_run_management.sql');
psql('\\i infra/database/migrations/012_path_v2_retrieval_methods.sql');
psql('\\i infra/database/migrations/013_post_hoc_feedback_memory_source.sql');
psql('\\i infra/database/migrations/014_wf07_post_hoc_feedback_source.sql');
const runId = (name) => `(SELECT experiment_run_id FROM public.experiment_run WHERE run_name='wf07-protocol-${name}')`;
function buildSql(treatment, protocol) {
  return `public.build_paired_evaluation_dataset_v3(${runId('baseline')}, ${runId(treatment)}, 1, '${protocol}')`;
}
const computeNode = workflow.nodes.find((n) => n.name === 'Compute Paired Evaluation');
function compute(treatment, protocol) {
  const dataset = JSON.parse(psql(`SELECT ${buildSql(treatment, protocol)};`));
  const request = { evaluationName: `${treatment}-release-test`, baselineExperimentRunId: dataset.baselineRun.experimentRunId,
    treatmentExperimentRunId: dataset.treatmentRun.experimentRunId, protocol,
    minimumGroundTruthVotes: 1, bootstrapIterations: 30, bootstrapSeed: 42, minimumGroupSize: 1,
    inputCostPerMillion: null, outputCostPerMillion: null, costCurrency: 'EUR',
    sourceRevision: 'synthetic-ci', artifactRevision: 'synthetic-ci-artifact' };
  const fn = new Function('$input', '$', computeNode.parameters.jsCode);
  const result = fn({ first: () => ({ json: { evaluation_dataset: dataset } }) }, () => ({ first: () => ({ json: request }) }))[0].json;
  assert.equal(result.readyForFinalEvaluation, true, JSON.stringify(result.issues));
  return { result, payload: JSON.parse(result.payloadJson), rows: JSON.parse(result.eventRowsJson) };
}
const frozen = compute('frozen', 'TEMPORAL_HOLDOUT_FROZEN_MEMORY');
const persistSql = "SELECT public.persist_paired_evaluation_v2(:'payload'::jsonb, :'rows'::jsonb);";
const saved = JSON.parse(psql(persistSql, frozen));
assert.equal(saved.evaluationAction, 'CREATED');
assert.equal(saved.snapshot.metricAlgorithmVersion, 'WF07_PAIRED_STRICT_ABSTENTION_V2');
assert.equal(saved.eventRows.length, 2);
assert.equal(saved.snapshot.metrics.baseline.strictMacroF1, frozen.result.metrics.baseline.strictMacroF1);
const renamed = structuredClone(frozen); renamed.payload.evaluationName = 'different-requested-name';
const existing = JSON.parse(psql(persistSql, renamed));
assert.equal(existing.evaluationAction, 'EXISTING');
assert.equal(existing.evaluationId, saved.evaluationId);
assert.equal(existing.snapshot.evaluationName, frozen.payload.evaluationName);
assert.deepEqual(existing.snapshot, saved.snapshot);
psql('\\i infra/database/migrations/018_retire_secondary_wf07_protocol.sql');
psql(`SELECT ${buildSql('online', 'ONLINE_PREQUENTIAL')};`, {}, /supported evaluation protocol/);
const afterRetirement = compute('frozen', 'TEMPORAL_HOLDOUT_FROZEN_MEMORY');
assert.deepEqual(afterRetirement.payload, frozen.payload);
assert.deepEqual(afterRetirement.rows, frozen.rows);
assert.deepEqual(JSON.parse(psql(persistSql, afterRetirement)).snapshot, saved.snapshot);
const retired = structuredClone(frozen); retired.payload.protocol = 'ONLINE_PREQUENTIAL';
psql(persistSql, retired, /supported evaluation protocol/);

const missingEvidence = structuredClone(frozen); delete missingEvidence.payload.parameters.protocolEvidence;
psql(persistSql, missingEvidence, /protocol evidence changed/);
const forged = structuredClone(frozen); forged.rows[0].baseline_prediction = 'TRUE_POSITIVE';
psql(persistSql, forged, /event rows do not match/);
const oldAlgorithm = structuredClone(frozen); oldAlgorithm.payload.metricAlgorithmVersion = 'WF07_PAIRED_STRICT_ABSTENTION_V1';
psql(persistSql, oldAlgorithm, /metric algorithm V2/);
psql(persistSql, frozen, /permission denied/, 'thesis_ai_reader');

// Add an out-of-cohort initial result inside a transaction that is rolled back
// when checked persistence refuses it; do not delete immutable result fixtures.
psql(`BEGIN;
INSERT INTO public.triage_result (
 experiment_run_id,event_id,attempt_number,memory_enabled,classification,confidence,
 rationale,evidence,recommended_action,model_provider,model_name,model_version,prompt_version
) SELECT experiment_run_id,
 (SELECT event_id FROM public.waf_event WHERE source_event_id='WF07-PROTOCOL-ADAPT'),
 1,memory_enabled,classification,confidence,rationale,evidence,recommended_action,
 model_provider,model_name,model_version,prompt_version
 FROM public.triage_result WHERE experiment_run_id=${runId('baseline')} ORDER BY triage_result_id LIMIT 1;
${persistSql}
ROLLBACK;`, frozen, /initial predictions outside cohort/);

function contaminationSql(targetRun, targetEvent) {
  return `INSERT INTO public.memory_retrieval(triage_result_id,memory_id,retrieval_rank,retrieval_method)
  SELECT target.triage_result_id, memory.memory_id, 1, 'EXACT'
  FROM public.triage_result target
  JOIN public.waf_event event ON event.event_id=target.event_id
  CROSS JOIN public.memory_item memory
  WHERE target.experiment_run_id=${runId(targetRun)}
    AND event.source_event_id='WF07-PROTOCOL-EVAL-${targetEvent}'
    AND memory.fact='Online fact learned from event one.';`;
}
// Even echoing the newly contaminated evidence cannot bypass server-side gates.
psql(`BEGIN; ${contaminationSql('frozen', 2)}
SELECT public.persist_paired_evaluation_v2(
 jsonb_set(:'payload'::jsonb, '{parameters,protocolEvidence}',
 (${buildSql('frozen', 'TEMPORAL_HOLDOUT_FROZEN_MEMORY')})->'protocolEvidence'), :'rows'::jsonb);
ROLLBACK;`, frozen, /frozen retrieval/);
assert.equal(Number(psql('SELECT count(*) FROM public.experiment_evaluation;')), 1);
psql(`UPDATE public.experiment_evaluation SET evaluation_name='changed' WHERE evaluation_id=${saved.evaluationId};`, {}, /immutable/);
psql(`DELETE FROM public.experiment_evaluation_event WHERE evaluation_id=${saved.evaluationId};`, {}, /immutable/);
psql('\\i infra/database/migrations/018_retire_secondary_wf07_protocol.sql');
const state = JSON.parse(psql('BEGIN READ ONLY;\n\\i tools/sql/wf07-preflight.sql\nCOMMIT;'));
assert.equal(state.ready, true);
assert.deepEqual(state.missingVersions, []);
assert.equal(state.transactionReadOnly, true);

const exportNode = workflow.nodes.find((n) => n.name === 'Build Persisted Evaluation Result');
const AsyncFunction = Object.getPrototypeOf(async function () {}).constructor;
const result = await new AsyncFunction('$input', '$', 'Buffer', exportNode.parameters.jsCode).call({
  helpers: { prepareBinaryData: async (bytes, fileName, mimeType) => ({ data: bytes.toString('base64'), fileName, mimeType }) },
}, { first: () => ({ json: { evaluation: saved } }) }, () => ({ first: () => ({ json: frozen.result }) }), Buffer);
assert.equal(result[0].json.persisted, true);
const report = JSON.parse(Buffer.from(result[0].binary.evaluationJson.data, 'base64').toString('utf8'));
assert.deepEqual(report.eventRows, saved.eventRows);
assert.deepEqual(report.metrics, saved.snapshot.metrics);
console.log('WF-07 PostgreSQL -> real metric code -> checked persistence -> JSON/CSV export integration passed.');

