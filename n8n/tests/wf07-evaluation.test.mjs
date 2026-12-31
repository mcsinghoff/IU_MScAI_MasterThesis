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

function byName(workflow, name) {
  const matches = workflow.nodes.filter((node) => node.name === name);
  assert.equal(matches.length, 1, `Expected exactly one node named ${name}`);
  return matches[0];
}

function executeCode(node, json, referenced = {}) {
  const fn = new Function('$input', '$', node.parameters.jsCode);
  return fn(
    {
      first() { return { json }; },
      all() { return [{ json }]; },
    },
    (name) => ({
      first() {
        assert.ok(Object.hasOwn(referenced, name), `Missing referenced node ${name}`);
        return { json: referenced[name] };
      },
    }),
  );
}

function runPowerShell(args) {
  return spawnSync('pwsh', ['-NoProfile', '-NonInteractive', ...args], {
    cwd: root,
    encoding: 'utf8',
    env: { ...process.env, NO_COLOR: '1', TERM: 'dumb' },
  });
}

const workflow = JSON.parse(read('n8n/workflows/07-evaluation-and-export.json'));
const migration = read('infra/database/migrations/006_paired_evaluation.sql');
const migrationV9 = read('infra/database/migrations/009_wf07_protocol_provenance.sql');
const migrationV14 = read('infra/database/migrations/014_wf07_post_hoc_feedback_source.sql');
const loadSql = read('infra/database/runtime/wf07/load-paired-evaluation-dataset.sql');
const persistSql = read('infra/database/runtime/wf07/persist-paired-evaluation.sql');

assert.equal(workflow.name, '07 - WAF Triage - Evaluation and Export');
assert.equal(Object.hasOwn(workflow, 'active'), false);
assert.equal(workflow.nodes.length, 9);

const expectedNodes = new Map([
  ['Evaluation Form', 'n8n-nodes-base.formTrigger'],
  ['When Executed by Another Workflow', 'n8n-nodes-base.executeWorkflowTrigger'],
  ['Normalize Evaluation Request', 'n8n-nodes-base.code'],
  ['Load Paired Evaluation Dataset', 'n8n-nodes-base.postgres'],
  ['Compute Paired Evaluation', 'n8n-nodes-base.code'],
  ['Ready for Final Evaluation?', 'n8n-nodes-base.if'],
  ['Persist Immutable Evaluation Snapshot', 'n8n-nodes-base.postgres'],
  ['Build Persisted Evaluation Result', 'n8n-nodes-base.code'],
  ['Build Evaluation Readiness Report', 'n8n-nodes-base.code'],
]);
for (const [name, type] of expectedNodes) {
  assert.equal(byName(workflow, name).type, type, `${name} has an unexpected type`);
}
assert.equal(
  workflow.nodes.filter((node) => /openai|anthropic|langchain/i.test(String(node.type))).length,
  0,
  'WF-07 must be LLM-free.',
);

const postgresNodes = workflow.nodes.filter((node) => node.type === 'n8n-nodes-base.postgres');
assert.equal(postgresNodes.length, 2);
for (const node of postgresNodes) {
  assert.equal(node.parameters.operation, 'executeQuery');
  assert.equal(node.credentials.postgres.id, '__POSTGRES_CREDENTIAL_ID__');
}
assert.equal(byName(workflow, 'Load Paired Evaluation Dataset').parameters.query.trim(), loadSql);
assert.equal(byName(workflow, 'Persist Immutable Evaluation Snapshot').parameters.query.trim(), persistSql);
assert.match(loadSql, /build_paired_evaluation_dataset_v3/);
assert.match(byName(workflow, 'Load Paired Evaluation Dataset').parameters.options.queryReplacement, /\$json\.protocol/);
assert.match(persistSql, /persist_paired_evaluation/);

const triggerInputs = byName(workflow, 'When Executed by Another Workflow')
  .parameters.workflowInputs.values.map(({ name, type }) => ({ name, type }));

for (const required of [
  'baselineExperimentRunId',
  'treatmentExperimentRunId',
  'protocol',
  'minimumGroundTruthVotes',
  'bootstrapIterations',
  'bootstrapSeed',
  'minimumGroupSize',
]) {
  assert.ok(triggerInputs.some((entry) => entry.name === required), `Missing input ${required}`);
}

const protocolField = byName(workflow, 'Evaluation Form').parameters.formFields.values.find(field => field.fieldName === 'protocol');
assert.deepEqual(protocolField.fieldOptions.values.map(option => option.option), ['TEMPORAL_HOLDOUT_FROZEN_MEMORY']);
const normalize = byName(workflow, 'Normalize Evaluation Request');
let normalized = executeCode(normalize, {
  evaluationName: 'primary-holdout',
  baselineExperimentRunId: '10',
  treatmentExperimentRunId: 11,
  protocol: 'TEMPORAL_HOLDOUT_FROZEN_MEMORY',
  minimumGroundTruthVotes: 2,
  bootstrapIterations: 1000,
  bootstrapSeed: 42,
  minimumGroupSize: 20,
  inputCostPerMillion: 1.25,
  outputCostPerMillion: 5,
  costCurrency: 'eur',
});
assert.equal(normalized[0].json.baselineExperimentRunId, 10);
assert.equal(normalized[0].json.treatmentExperimentRunId, 11);
assert.equal(normalized[0].json.protocol, 'TEMPORAL_HOLDOUT_FROZEN_MEMORY');
assert.equal(normalized[0].json.costCurrency, 'EUR');
assert.throws(
  () => executeCode(normalize, { baselineExperimentRunId: 1, treatmentExperimentRunId: 1 }),
  /must differ/,
);
assert.throws(
  () => executeCode(normalize, {
    baselineExperimentRunId: 1,
    treatmentExperimentRunId: 2,
    inputCostPerMillion: 1,
  }),
  /both token prices/,
);
assert.throws(
  () => executeCode(normalize, {
    baselineExperimentRunId: 1,
    treatmentExperimentRunId: 2,
    protocol: 'LEAKY_REPLAY',
  }),
  /unsupported protocol/,
);

const request = {
  evaluationName: 'primary-holdout',
  baselineExperimentRunId: 10,
  treatmentExperimentRunId: 11,
  protocol: 'TEMPORAL_HOLDOUT_FROZEN_MEMORY',
  minimumGroundTruthVotes: 1,
  bootstrapIterations: 100,
  bootstrapSeed: 42,
  minimumGroupSize: 1,
  inputCostPerMillion: null,
  outputCostPerMillion: null,
  costCurrency: 'USD',
  sourceRevision: 'test-revision',
  artifactRevision: 'test-artifact',
};

function evaluationDataset(overrides = {}) {
  const rows = [
    {
      sequenceNumber: 1, eventId: 1001, eventTime: '2026-02-01T00:00:00Z', monthBucket: '2026-02-01',
      applicationKey: 'APP-A', listenerKey: 'LISTENER-A', ruleId: '942100', ruleGroup: 'SQLI',
      contentHash: 'hash-a', clusterKey: 'hash-a', groundTruthLabel: 'TRUE_POSITIVE',
      groundTruthSource: 'SINGLE_EXPERT', groundTruthValidationIds: [1], groundTruthVoteCount: 1, adjudicationCount: 0,
      groundTruthVotes: [{ analystValidationId: 1, analystKey: 'expert-a', purpose: 'GROUND_TRUTH', classification: 'TRUE_POSITIVE' }],
      baselineTriageResultId: 101, baselinePrediction: 'FALSE_POSITIVE', baselineInputTokens: 100,
      baselineOutputTokens: 20, baselineLatencyMs: 500, baselineMemoryCount: 0, baselineMemoryIds: [],
      treatmentTriageResultId: 201, treatmentPrediction: 'TRUE_POSITIVE', treatmentInputTokens: 120,
      treatmentOutputTokens: 22, treatmentLatencyMs: 550, treatmentMemoryCount: 1, treatmentMemoryIds: [9],
      treatmentMemorySourceRunIds: [5], treatmentMemoryMinimumSourceEventTime: '2026-01-15T00:00:00Z',
      treatmentMemoryMaximumSourceEventTime: '2026-01-15T00:00:00Z', treatmentMemorySourceTimeMissingCount: 0,
      treatmentMemorySourceFromEvaluatedRunCount: 0, treatmentMemoryExactSourceDuplicate: false,
    },
    {
      sequenceNumber: 2, eventId: 1002, eventTime: '2026-02-02T00:00:00Z', monthBucket: '2026-02-01',
      applicationKey: 'APP-A', listenerKey: 'LISTENER-A', ruleId: '942200', ruleGroup: 'SQLI',
      contentHash: 'hash-b', clusterKey: 'hash-b', groundTruthLabel: 'FALSE_POSITIVE',
      groundTruthSource: 'CONSENSUS', groundTruthValidationIds: [2, 3], groundTruthVoteCount: 2, adjudicationCount: 0,
      groundTruthVotes: [
        { analystValidationId: 2, analystKey: 'expert-a', purpose: 'GROUND_TRUTH', classification: 'FALSE_POSITIVE' },
        { analystValidationId: 3, analystKey: 'expert-b', purpose: 'GROUND_TRUTH', classification: 'FALSE_POSITIVE' },
      ],
      baselineTriageResultId: 102, baselinePrediction: 'TRUE_POSITIVE', baselineInputTokens: 110,
      baselineOutputTokens: 21, baselineLatencyMs: 510, baselineMemoryCount: 0, baselineMemoryIds: [],
      treatmentTriageResultId: 202, treatmentPrediction: 'NEEDS_MANUAL_REVIEW', treatmentInputTokens: 130,
      treatmentOutputTokens: 24, treatmentLatencyMs: 600, treatmentMemoryCount: 0, treatmentMemoryIds: [],
      treatmentMemorySourceRunIds: [], treatmentMemoryMinimumSourceEventTime: null,
      treatmentMemoryMaximumSourceEventTime: null, treatmentMemorySourceTimeMissingCount: 0,
      treatmentMemorySourceFromEvaluatedRunCount: 0, treatmentMemoryExactSourceDuplicate: false,
    },
    {
      sequenceNumber: 3, eventId: 1003, eventTime: '2026-03-01T00:00:00Z', monthBucket: '2026-03-01',
      applicationKey: 'APP-B', listenerKey: 'LISTENER-B', ruleId: '941100', ruleGroup: 'XSS',
      contentHash: 'hash-c', clusterKey: 'hash-c', groundTruthLabel: 'FALSE_POSITIVE',
      groundTruthSource: 'ADJUDICATION', groundTruthValidationIds: [4, 5, 6], groundTruthVoteCount: 2, adjudicationCount: 1,
      groundTruthVotes: [
        { analystValidationId: 4, analystKey: 'expert-a', purpose: 'GROUND_TRUTH', classification: 'FALSE_POSITIVE' },
        { analystValidationId: 5, analystKey: 'expert-b', purpose: 'GROUND_TRUTH', classification: 'TRUE_POSITIVE' },
        { analystValidationId: 6, analystKey: 'adjudicator', purpose: 'ADJUDICATION', classification: 'FALSE_POSITIVE' },
      ],
      baselineTriageResultId: 103, baselinePrediction: 'FALSE_POSITIVE', baselineInputTokens: null,
      baselineOutputTokens: null, baselineLatencyMs: null, baselineMemoryCount: 0, baselineMemoryIds: [],
      treatmentTriageResultId: 203, treatmentPrediction: 'FALSE_POSITIVE', treatmentInputTokens: null,
      treatmentOutputTokens: null, treatmentLatencyMs: null, treatmentMemoryCount: 1, treatmentMemoryIds: [9],
      treatmentMemorySourceRunIds: [5], treatmentMemoryMinimumSourceEventTime: '2026-01-15T00:00:00Z',
      treatmentMemoryMaximumSourceEventTime: '2026-01-15T00:00:00Z', treatmentMemorySourceTimeMissingCount: 0,
      treatmentMemorySourceFromEvaluatedRunCount: 0, treatmentMemoryExactSourceDuplicate: true,
    },
  ];
  return {
    schemaVersion: 3,
    datasetFingerprint: '0123456789abcdef0123456789abcdef',
    baselineRun: { experimentRunId: 10, runName: 'baseline', memoryEnabled: false, status: 'COMPLETED' },
    treatmentRun: { experimentRunId: 11, runName: 'treatment', memoryEnabled: true, status: 'COMPLETED' },
    pairing: {
      baselineDefinitionFound: true,
      treatmentDefinitionFound: true,
      treatmentClonedFromBaseline: true,
      cohortFingerprintMatch: true,
      contextFingerprintMatch: true,
      conditionFingerprintMatch: true,
    },
    protocolEvidence: {
      schemaVersion: 1,
      algorithmVersion: 'WF07_PROTOCOL_PROVENANCE_V2',
      expectedEvaluationProtocol: 'TEMPORAL_HOLDOUT_FROZEN_MEMORY',
      requiredBaselineMemoryProtocol: 'NONE',
      requiredTreatmentMemoryProtocol: 'FROZEN_PRIOR_PERIOD',
      protocolMappingValid: true,
      baseline: { definitionFound: true, memoryEnabled: false, memoryProtocol: 'NONE' },
      treatment: {
        definitionFound: true, memoryEnabled: true, memoryProtocol: 'FROZEN_PRIOR_PERIOD',
        memorySourceExperimentRunId: 5, memorySourceMode: 'ONLINE_ADAPTIVE',
        sourceMaxEventTime: '2026-01-15T00:00:00Z',
        recordedSnapshotCount: 1, recordedSnapshotFingerprint: 'snapshot-fingerprint',
      },
      memorySourceRun: {
        found: true, experimentRunId: 5, status: 'COMPLETED', memoryEnabled: true,
        memoryProtocol: 'ONLINE_ADAPTIVE', sourceMode: 'ONLINE_ADAPTIVE',
        feedbackCount: 1, feedbackBeforeCompletionCount: 0, validatedReusableMemoryCount: 1,
        sourceModeConsistent: true, actualMaxEventTime: '2026-01-15T00:00:00Z',
        recordedMaxEventTimeMatches: true,
      },
      frozenSnapshot: {
        actualCount: 1, actualFingerprint: 'snapshot-fingerprint', fingerprintMatchesDefinition: true,
        metadataMismatchCount: 0, sourceResultMissingCount: 0, sourceRunMismatchCount: 0,
        sourceTimeMissingCount: 0, sourceNotBeforeEvaluationCount: 0,
        sourceAfterRecordedCutoffCount: 0, sourceFromEvaluatedRunCount: 0,
      },
      retrievals: {
        count: 2, distinctMemoryCount: 1, targetPositionMissingCount: 0,
        sourceResultMissingCount: 0, sourceTimeMissingCount: 0,
        sourceFromEvaluatedRunCount: 0, outsideSnapshotCount: 0,
        snapshotMetadataMismatchCount: 0, sourceRunNotMemorySourceCount: 0,
        sourceRunNotTreatmentCount: 2, sourcePositionMissingCount: 2,
        sameOrFutureSourceCount: 0, sameEventSourceCount: 0,
      },
    },
    counts: {
      cohortSize: 3,
      baselineExtraAttempt1ResultCount: 0,
      treatmentExtraAttempt1ResultCount: 0,
      cohortMismatchCount: 0,
      missingBaselineResultCount: 0,
      missingTreatmentResultCount: 0,
      unresolvedGroundTruthCount: 0,
      adjudicatedCount: 1,
      consensusCount: 1,
      singleExpertCount: 1,
      baselineMemoryRetrievalCount: 0,
      treatmentMemoryRetrievalCount: 2,
      treatmentMemoryHitEventCount: 2,
      treatmentMemorySourceNotBeforeTestCount: 0,
      treatmentMemorySourceTimeMissingEventCount: 0,
      treatmentMemorySourceFromEvaluatedRunEventCount: 0,
      treatmentMemoryExactSourceDuplicateEventCount: 1,
    },
    rows,
    ...overrides,
  };
}

const compute = byName(workflow, 'Compute Paired Evaluation');
const computed = executeCode(
  compute,
  { evaluation_dataset: evaluationDataset() },
  { 'Normalize Evaluation Request': request },
)[0].json;
assert.equal(computed.readyForFinalEvaluation, true);
assert.equal(computed.evaluatedEventCount, 3);
assert.equal(computed.metrics.baseline.strictMacroF1, 0.25);
assert.equal(computed.metrics.treatment.strictMacroF1, 0.833333);
assert.equal(computed.pairedComparison.treatmentOnlyCorrect, 1);
assert.equal(computed.metrics.treatment.manualReviewRate, 0.333333);
assert.equal(computed.groundTruthSummary.adjudicatedCount, 1);
assert.equal(computed.groundTruthSummary.reliability.multiRatedEventCount, 2);
assert.equal(computed.groundTruthSummary.reliability.unanimousMultiRatedEventCount, 1);
assert.equal(computed.groundTruthSummary.reliability.disagreementMultiRatedEventCount, 1);
assert.equal(computed.strata.treatmentMemoryGeneralization.exactSourceDuplicate.eventCount, 1);
assert.equal(computed.strata.treatmentMemoryGeneralization.nonExactSourceDuplicate.eventCount, 1);
assert.ok(computed.warnings.some((warning) => /exact content-hash duplicate/i.test(warning)));
assert.equal(JSON.parse(computed.eventRowsJson).length, 3);
assert.equal(JSON.parse(computed.payloadJson).metricAlgorithmVersion, 'WF07_PAIRED_STRICT_ABSTENTION_V2');
assert.equal(JSON.parse(computed.payloadJson).parameters.protocolEvidence.algorithmVersion, 'WF07_PROTOCOL_PROVENANCE_V2');

const notReady = executeCode(
  compute,
  { evaluation_dataset: evaluationDataset({
    counts: {
      ...evaluationDataset().counts,
      unresolvedGroundTruthCount: 1,
      treatmentMemorySourceNotBeforeTestCount: 1,
    },
  }) },
  { 'Normalize Evaluation Request': request },
)[0].json;
assert.equal(notReady.readyForFinalEvaluation, false);
assert.ok(notReady.issues.some((issue) => /ground truth/i.test(issue)));
assert.ok(notReady.issues.some((issue) => /at or after the evaluation start/i.test(issue)));

const missingSourceTime = executeCode(
  compute,
  { evaluation_dataset: evaluationDataset({
    counts: { ...evaluationDataset().counts, treatmentMemorySourceTimeMissingEventCount: 1 },
  }) },
  { 'Normalize Evaluation Request': request },
)[0].json;
assert.equal(missingSourceTime.readyForFinalEvaluation, false);
assert.ok(missingSourceTime.issues.some((issue) => /no timestamp/i.test(issue)));

const sameRunMemory = executeCode(
  compute,
  { evaluation_dataset: evaluationDataset({
    counts: { ...evaluationDataset().counts, treatmentMemorySourceFromEvaluatedRunEventCount: 1 },
  }) },
  { 'Normalize Evaluation Request': request },
)[0].json;
assert.equal(sameRunMemory.readyForFinalEvaluation, false);
assert.ok(sameRunMemory.issues.some((issue) => /evaluated runs/i.test(issue)));


const protocolMismatch = executeCode(
  compute,
  { evaluation_dataset: evaluationDataset({
    protocolEvidence: { ...evaluationDataset().protocolEvidence, protocolMappingValid: false },
  }) },
  { 'Normalize Evaluation Request': request },
)[0].json;
assert.equal(protocolMismatch.readyForFinalEvaluation, false);
assert.ok(protocolMismatch.issues.some((issue) => /memory protocols do not match/i.test(issue)));

const snapshotDrift = executeCode(
  compute,
  { evaluation_dataset: evaluationDataset({
    protocolEvidence: {
      ...evaluationDataset().protocolEvidence,
      frozenSnapshot: { ...evaluationDataset().protocolEvidence.frozenSnapshot, fingerprintMatchesDefinition: false },
    },
  }) },
  { 'Normalize Evaluation Request': request },
)[0].json;
assert.equal(snapshotDrift.readyForFinalEvaluation, false);
assert.ok(snapshotDrift.issues.some((issue) => /snapshot count or fingerprint/i.test(issue)));

const outsideSnapshot = executeCode(
  compute,
  { evaluation_dataset: evaluationDataset({
    protocolEvidence: {
      ...evaluationDataset().protocolEvidence,
      retrievals: { ...evaluationDataset().protocolEvidence.retrievals, outsideSnapshotCount: 1 },
    },
  }) },
  { 'Normalize Evaluation Request': request },
)[0].json;
assert.equal(outsideSnapshot.readyForFinalEvaluation, false);
assert.ok(outsideSnapshot.issues.some((issue) => /outside the immutable prior-period snapshot/i.test(issue)));

const postHocEvidence = structuredClone(evaluationDataset().protocolEvidence);
postHocEvidence.treatment.memorySourceMode = 'POST_HOC_FEEDBACK';
postHocEvidence.memorySourceRun = {
  ...postHocEvidence.memorySourceRun,
  memoryEnabled: false,
  memoryProtocol: 'NONE',
  sourceMode: 'POST_HOC_FEEDBACK',
  feedbackCount: 200,
  feedbackBeforeCompletionCount: 0,
  validatedReusableMemoryCount: 18,
  sourceModeConsistent: true,
};
const postHocComputed = executeCode(
  compute,
  { evaluation_dataset: evaluationDataset({ protocolEvidence: postHocEvidence }) },
  { 'Normalize Evaluation Request': request },
)[0].json;
assert.equal(postHocComputed.readyForFinalEvaluation, true);

const earlyPostHocFeedback = structuredClone(postHocEvidence);
earlyPostHocFeedback.memorySourceRun.feedbackBeforeCompletionCount = 1;
earlyPostHocFeedback.memorySourceRun.sourceModeConsistent = false;
const earlyPostHocComputed = executeCode(
  compute,
  { evaluation_dataset: evaluationDataset({ protocolEvidence: earlyPostHocFeedback }) },
  { 'Normalize Evaluation Request': request },
)[0].json;
assert.equal(earlyPostHocComputed.readyForFinalEvaluation, false);
assert.ok(earlyPostHocComputed.issues.some((issue) => /before source-run completion|inconsistent/i.test(issue)));
const wrongMemorySourceProtocol = executeCode(
  compute,
  { evaluation_dataset: evaluationDataset({
    protocolEvidence: {
      ...evaluationDataset().protocolEvidence,
      memorySourceRun: { ...evaluationDataset().protocolEvidence.memorySourceRun, memoryProtocol: 'FROZEN_PRIOR_PERIOD' },
    },
  }) },
  { 'Normalize Evaluation Request': request },
)[0].json;
assert.equal(wrongMemorySourceProtocol.readyForFinalEvaluation, false);
assert.ok(wrongMemorySourceProtocol.issues.some((issue) => /ONLINE_ADAPTIVE/i.test(issue)));

// The secondary protocol is retired. Reject it at both entry and computation.
assert.throws(
  () => executeCode(normalize, { baselineExperimentRunId: 1, treatmentExperimentRunId: 2, protocol: 'ONLINE_PREQUENTIAL' }),
  /unsupported protocol/,
);
const retiredRequest = { ...request, protocol: 'ONLINE_PREQUENTIAL' };
const retiredComputed = executeCode(
  compute,
  { evaluation_dataset: evaluationDataset() },
  { 'Normalize Evaluation Request': retiredRequest },
)[0].json;
assert.equal(retiredComputed.readyForFinalEvaluation, false);
assert.ok(retiredComputed.issues.some((issue) => /unsupported protocol/i.test(issue)));

for (const required of [
  'CREATE TABLE IF NOT EXISTS public.experiment_evaluation',
  'CREATE TABLE IF NOT EXISTS public.experiment_evaluation_event',
  'guard_experiment_evaluation_immutable',
  'build_paired_evaluation_dataset',
  'persist_paired_evaluation',
  "'ADJUDICATION'",
  'ground_truth_vote_count',
  'treatment_memory_source_not_before_test_count',
  'treatment_memory_source_time_missing_count',
  'treatment_memory_exact_source_duplicate',
  "'eventRows', p_event_rows",
  'GRANT SELECT ON public.experiment_evaluation TO thesis_ai_reader',
  "VALUES (6, 'Add reproducible paired WF-07 evaluation snapshots and event-level metrics')",
]) {
  assert.match(migration, new RegExp(required.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'), 'i'));
}
assert.doesNotMatch(migration, /GRANT\s+(UPDATE|DELETE|INSERT|ALL)\s+ON\s+public\.experiment_evaluation/i);

for (const required of [
  'WF07_PROTOCOL_PROVENANCE_V2',
  'POST_HOC_FEEDBACK',
  'feedbackBeforeCompletionCount',
  'validatedReusableMemoryCount',
  'sourceModeConsistent',
]) {
  assert.match(migrationV14, new RegExp(required.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'), 'i'));
}

for (const required of [
  'build_paired_evaluation_dataset_v2',
  'WF07_PROTOCOL_PROVENANCE_V1',
  'experiment_run_memory_definition',
  'experiment_run_memory_snapshot',
  'outside_snapshot_count',
  'same_or_future_source_count',
  "VALUES (\n    9,\n    'Add independent WF-07 protocol and memory-snapshot provenance checks'",
]) {
  assert.match(migrationV9, new RegExp(required.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'), 'i'));
}
// Release regression: evaluate the actual embedded metric functions, not a
// second implementation that could drift away from the n8n artifact.
const preamble = compute.parameters.jsCode.slice(0, compute.parameters.jsCode.indexOf('const dataset = parseJsonObject'));
const metricFunctions = new Function('$input', '$', preamble + '\nreturn { calculateMetrics, exactMcNemarPValue, clusteredBootstrap };')(
  { first: () => ({ json: {} }) }, () => ({ first: () => ({ json: request }) }),
);
for (let mask = 1; mask < 4096; mask++) {
  let rest = mask;
  const cells = Array.from({ length: 6 }, () => { const n = rest % 4; rest = Math.floor(rest / 4); return n; });
  const [tp, fn, mr, fp, tn, br] = cells;
  const labels = ['TRUE_POSITIVE', 'FALSE_POSITIVE', 'NEEDS_MANUAL_REVIEW'];
  const rows = cells.flatMap((count, index) => Array.from({ length: count }, () => ({
    groundTruthLabel: index < 3 ? 'TRUE_POSITIVE' : 'FALSE_POSITIVE',
    prediction: labels[index % 3],
  })));
  const actual = metricFunctions.calculateMetrics(rows, 'prediction');
  const expectedF1 = (correct, other) => correct * 2 + other === 0 ? null : 2 * correct / (2 * correct + other);
  const a = expectedF1(tp, fp + fn + mr);
  const b = expectedF1(tn, fn + fp + br);
  const rounded = (x) => x === null ? null : Number(x.toFixed(6));
  assert.equal(actual.maliciousF1Strict, rounded(a));
  assert.equal(actual.benignF1Strict, rounded(b));
  assert.equal(actual.strictMacroF1, a === null || b === null ? null : rounded((a + b) / 2));
}
const abstained = metricFunctions.calculateMetrics([
  { groundTruthLabel: 'TRUE_POSITIVE', prediction: 'NEEDS_MANUAL_REVIEW' },
  { groundTruthLabel: 'FALSE_POSITIVE', prediction: 'NEEDS_MANUAL_REVIEW' },
], 'prediction');
assert.equal(abstained.strictMacroF1, 0);
assert.equal(abstained.maliciousPrecision, null);
assert.equal(abstained.automaticDecisionAccuracy, null);
assert.equal(metricFunctions.calculateMetrics([], 'prediction').correctionsPer100Events, null);
assert.ok(Math.abs(metricFunctions.exactMcNemarPValue(130000, 130000) - 1) < 1e-6);
assert.equal(metricFunctions.exactMcNemarPValue(0, 0), 1);
assert.equal(metricFunctions.exactMcNemarPValue(0, 5), 0.0625);

for (const invalid of [true, false, {}, [], '0x10', '1e3', '-2', '1.5']) {
  assert.throws(() => executeCode(normalize, { baselineExperimentRunId: invalid, treatmentExperimentRunId: 2 }), /integer/);
}
for (const invalid of [true, {}, [], '0x10', Infinity]) {
  assert.throws(() => executeCode(normalize, { baselineExperimentRunId: 1, treatmentExperimentRunId: 2,
    inputCostPerMillion: invalid, outputCostPerMillion: 0 }), /number/);
}
const runCompute = (dataset) => executeCode(compute, { evaluation_dataset: dataset }, { 'Normalize Evaluation Request': request })[0].json;
for (const group of ['counts', 'retrievals', 'frozenSnapshot']) {
  const source = group === 'counts' ? evaluationDataset().counts : evaluationDataset().protocolEvidence[group];
  for (const key of Object.keys(source).filter((key) => Number.isInteger(source[key]))) {
    for (const invalid of [undefined, null, '0', -1, true, 0.5]) {
      const dataset = evaluationDataset();
      const target = group === 'counts' ? dataset.counts : dataset.protocolEvidence[group];
      target[key] = invalid;
      const result = runCompute(dataset);
      // Some diagnostic-only counters are not readiness gates. Required gates
      // must never coerce null/string/boolean/missing values into a passing zero.
      const gated = compute.parameters.jsCode.includes(`'${key}'`);
      if (gated) assert.equal(result.readyForFinalEvaluation, false, `${group}.${key}=${String(invalid)}`);
    }
  }
}
const extraPrediction = evaluationDataset();
extraPrediction.counts.baselineExtraAttempt1ResultCount = 1;
assert.equal(runCompute(extraPrediction).readyForFinalEvaluation, false);
const wrongPair = evaluationDataset(); wrongPair.baselineRun.experimentRunId = 99;
assert.equal(runCompute(wrongPair).readyForFinalEvaluation, false);
const duplicateEvent = evaluationDataset(); duplicateEvent.rows[1].eventId = duplicateEvent.rows[0].eventId;
assert.throws(() => runCompute(duplicateEvent), /duplicate event/);
const badOrder = evaluationDataset(); badOrder.rows.reverse();
assert.throws(() => runCompute(badOrder), /sequence ID/);
const corruptLatency = evaluationDataset(); corruptLatency.rows[0].baselineLatencyMs = -1;
assert.throws(() => runCompute(corruptLatency), /invalid baselineLatencyMs/);

// Real export node, with the n8n binary helper represented by an in-memory stub.
const AsyncFunction = Object.getPrototypeOf(async function () {}).constructor;
const exportNode = byName(workflow, 'Build Persisted Evaluation Result');
async function executeExport(persisted) {
  return new AsyncFunction('$input', '$', 'Buffer', exportNode.parameters.jsCode).call({
    helpers: { async prepareBinaryData(bytes, fileName, mimeType) {
      assert.ok(Buffer.isBuffer(bytes));
      return { data: bytes.toString('base64'), fileName, mimeType };
    } },
  }, { first: () => ({ json: { evaluation: persisted } }) },
  () => ({ first: () => ({ json: computed }) }), Buffer);
}
const payload = JSON.parse(computed.payloadJson);
const stored = {
  evaluationId: 55, evaluationAction: 'CREATED', inputFingerprint: 'a'.repeat(32), evaluatedEventCount: 3,
  snapshot: {
    evaluationId: 55, evaluationName: 'stored-name', inputFingerprint: 'a'.repeat(32),
    datasetFingerprint: computed.datasetFingerprint, metricAlgorithmVersion: computed.metricAlgorithmVersion,
    protocol: computed.protocol, evaluatedEventCount: 3, createdAt: '2026-09-01T00:00:00Z',
    parameters: payload.parameters, metrics: computed.metrics, strata: computed.strata,
    groundTruthSummary: computed.groundTruthSummary, pairedComparison: computed.pairedComparison,
    operational: computed.operational,
  },
  eventRows: JSON.parse(computed.eventRowsJson).map((row) => ({ ...row, evaluation_id: 55 })),
};
stored.eventRows[0].application_key = '=HYPERLINK("bad")';
stored.eventRows[1].listener_key = 'line, "quoted"\r\nnext line';
stored.eventRows[2].application_key = 'Gr\u00fc\u00dfe';
const exported = (await executeExport(stored))[0];
assert.equal(exported.json.evaluationName, 'stored-name');
assert.equal(exported.json.persisted, true);
const jsonBytes = Buffer.from(exported.binary.evaluationJson.data, 'base64');
const csvBytes = Buffer.from(exported.binary.pairedEventsCsv.data, 'base64');
const report = JSON.parse(jsonBytes.toString('utf8'));
assert.equal(report.eventRows[0].application_key, '=HYPERLINK("bad")');
assert.equal(report.csv.formulaProtectedCellCount, 1);
assert.equal(csvBytes.subarray(0, 3).toString('hex'), 'efbbbf');
assert.match(csvBytes.toString('utf8'), /'\=HYPERLINK/);
assert.match(csvBytes.toString('utf8'), /line, ""quoted""\r\nnext line/);
assert.equal(exported.binary.pairedEventsCsv.mimeType, 'text/csv');
const replay = structuredClone(stored); replay.evaluationAction = 'EXISTING';
assert.deepEqual((await executeExport(replay))[0].binary, exported.binary, 'Identical stored snapshot must export identical bytes.');
for (const key of ['snapshot', 'eventRows']) {
  const broken = structuredClone(stored); delete broken[key];
  await assert.rejects(executeExport(broken), /export refused/);
}
const badSnapshot = structuredClone(stored); badSnapshot.snapshot.evaluatedEventCount = 999;
await assert.rejects(executeExport(badSnapshot), /metadata\/counts/);
const badAction = structuredClone(stored); badAction.evaluationAction = 'PENDING';
await assert.rejects(executeExport(badAction), /persistence action/);
assert.equal(JSON.parse(read('n8n/workflows/07-evaluation-and-export.json')).nodes.length, 9);
assert.equal(loadSql, read('infra/database/queries/wf07/load-paired-evaluation-dataset.sql'));
assert.equal(persistSql, read('infra/database/queries/wf07/persist-paired-evaluation.sql'));

// --metrics-only runs all JS tests on hosts without PowerShell. CI always runs
// the full command, including the PowerShell contract and separate mock tests.
if (!process.argv.includes('--metrics-only')) {
  // Validate the object contract, not terminal-dependent Format-List wrapping.
  const scriptPath = path.join(root, 'tools', 'n8n-api-evaluation.ps1').replace(/'/g, "''");
  const validateRun = runPowerShell([
    '-Command',
    `& '${scriptPath}' -Action ValidateEvaluation | ConvertTo-Json -Depth 10 -Compress`,
  ]);
  assert.equal(
    validateRun.status,
    0,
    `WF-07 PowerShell validation failed.\nSTDOUT:\n${stripAnsi(validateRun.stdout)}\nSTDERR:\n${stripAnsi(validateRun.stderr)}`,
  );
  const validation = JSON.parse(stripAnsi(validateRun.stdout));
  assert.equal(validation.Validated, true);
  assert.equal(validation.NodeCount, 9);
  assert.equal(validation.RequiredSchemaVersion, 14);
  assert.match(validation.PairedInference, /Exact McNemar/i);
  assert.match(validation.PairedInference, /cluster bootstrap/i);
  assert.match(validation.Persistence, /Immutable summary and event-level evaluation snapshots/i);
  assert.ok(Object.hasOwn(validation, 'ProtocolEvidence'));
}
console.log('WF-07 paired evaluation workflow, release regression, export and deterministic metric checks passed.');

