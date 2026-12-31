import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import zlib from 'node:zlib';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, '../..');

function read(relativePath) {
  return fs.readFileSync(path.join(root, relativePath), 'utf8').replace(/\r\n/g, '\n').trimEnd();
}

function loadWorkflow() {
  const encoded = read('n8n/workflows/08-exclusion-recommendation-and-review.json.gz.b64').replace(/\s/g, '');
  const json = zlib.gunzipSync(Buffer.from(encoded, 'base64')).toString('utf8');
  return JSON.parse(json);
}

function byName(workflow, name) {
  const matches = workflow.nodes.filter((node) => node.name === name);
  assert.equal(matches.length, 1, `Expected one node named ${name}`);
  return matches[0];
}

const workflow = loadWorkflow();
const schema = JSON.parse(read('n8n/schemas/waf-exclusion-recommendation.schema.json'));
const migration = read('infra/database/migrations/015_wf08_exclusion_recommendation.sql');
const migration16 = read('infra/database/migrations/016_wf08_evaluation_revision_cohort.sql');
const apiHelper = read('tools/n8n-api-exclusion-recommendation.ps1');

assert.equal(workflow.name, '08 - WAF Triage - Exclusion Recommendation and Review');
assert.equal(Object.hasOwn(workflow, 'active'), false);
assert.equal(workflow.nodes.length, 26);
assert.equal(new Set(workflow.nodes.map((node) => node.id)).size, 26);
assert.equal(new Set(workflow.nodes.map((node) => node.name)).size, 26);

const names = new Set(workflow.nodes.map((node) => node.name));
for (const [source, definition] of Object.entries(workflow.connections)) {
  assert.ok(names.has(source), `Missing connection source ${source}`);
  for (const [outputType, outputs] of Object.entries(definition)) {
    assert.ok(
      Array.isArray(outputs),
      `${source}.${outputType} must be an array of output branches`,
    );
    for (const branch of outputs) {
      assert.ok(
        Array.isArray(branch),
        `${source}.${outputType} must contain branch arrays, not flattened edge objects`,
      );
      for (const edge of branch) {
        assert.equal(Array.isArray(edge), false, 'Connection edge must be an object.');
        assert.ok(names.has(edge.node), `Missing connection target ${edge.node}`);
      }
    }
  }
}

const generationIf = byName(workflow, 'Generation Needed?');
assert.ok(
  Array.isArray(generationIf.parameters.conditions.conditions),
  'Generation Needed? conditions must remain an array.',
);
assert.equal(generationIf.parameters.conditions.conditions.length, 1);

for (const responseNodeName of ['Respond Review Queue', 'Respond Review JSON']) {
  const entries = byName(workflow, responseNodeName)
    .parameters.options.responseHeaders.entries;
  assert.ok(
    Array.isArray(entries),
    `${responseNodeName} responseHeaders.entries must remain an array.`,
  );
  assert.equal(entries.length, 1);
}

const eligibilityCode = byName(workflow, 'Validate Eligibility and Build Context').parameters.jsCode;
const normalizeGenerationCode = byName(workflow, 'Normalize Generation Request').parameters.jsCode;
assert.match(normalizeGenerationCode, /promptVersion:'waf-exclusion-v3'/);
assert.match(
  normalizeGenerationCode,
  /sourceRevisionInput=String\(i\.sourceRevision\?\?'\'\)\.trim\(\)\|\|'__WF08_ARTIFACT_REVISION__'/,
  'WF-08 generation must default an empty optional source revision to the deployed artifact revision.',
);

const validatorCode = byName(workflow, 'Validate Recommendation and Render Bicep').parameters.jsCode;
assert.match(
  eligibilityCode,
  /requestUri\.split\(\/\[\?\#\]\/,1\)\[0\]/,
  'WF-08 must normalize requestPath deterministically by stripping query/fragment evidence.',
);
assert.match(
  eligibilityCode,
  /expectedScopeEvidence:expectedScope/,
  'WF-08 prompt context must expose the normalized scope evidence explicitly.',
);
assert.match(
  validatorCode,
  /requestPath!==sx\.requestPath/,
  'WF-08 validator must compare model requestPath against normalized path evidence, not the full request URI.',
);
assert.match(validatorCode, /WF08_AZURE_EXCLUSION_V2/);
assert.match(
  eligibilityCode,
  /selectorRepresents/,
  'WF-08 must expose whether the selector identifies a value-bearing attribute name or an excluded key.',
);
assert.match(
  eligibilityCode,
  /tokenLevelValueExclusionSupported:false/,
  'WF-08 must explicitly record that Azure exclusions cannot suppress selected substrings inside a value.',
);
const promptCode = byName(workflow, 'Build Exclusion Prompt').parameters.jsCode;
assert.match(promptCode, /selector identifies the REQUEST ATTRIBUTE NAME whose VALUE will be omitted/);
assert.match(promptCode, /cannot ignore only selected tokens such as SELECT or WITH inside a value/);


assert.match(
  eligibilityCode,
  /MATCH_VALUE_PREFIX/,
  'WF-08 must support deterministic selector recovery from canonical match_value prefixes.',
);
assert.match(
  eligibilityCode,
  /matchValue\.indexOf\(':'\)/,
  'WF-08 selector recovery must split canonical match_value evidence deterministically.',
);
assert.match(
  eligibilityCode,
  /\['http','https','urn'\]/,
  'WF-08 must reject obvious URI-scheme prefixes as selectors.',
);
assert.match(
  eligibilityCode,
  /preliminaryCandidate:c\.source\.preliminaryExclusionCandidate/,
  'WF-02 preliminary candidates may be retained as context but must not drive deterministic selector mapping.',
);

const openAiNodes = workflow.nodes.filter((node) => node.type === '@n8n/n8n-nodes-langchain.openAi');
assert.equal(openAiNodes.length, 1);
assert.equal(openAiNodes[0].parameters.options.store, false);
assert.equal(openAiNodes[0].parameters.hideTools, 'hide');
assert.deepEqual(openAiNodes[0].parameters.builtInTools, {});
assert.deepEqual(
  JSON.parse(openAiNodes[0].parameters.options.textFormat.textOptions.schema),
  schema,
);

assert.equal(
  workflow.nodes.filter((node) => /httpRequest|azure|microsoft/i.test(String(node.type))).length,
  0,
  'WF-08 must not contain a deployment-capable HTTP/Azure node.',
);

const queryFiles = {
  'Load Confirmed False Positive and Context': 'load-generation-context.sql',
  'Persist Immutable Recommendation': 'persist-recommendation.sql',
  'Load Review Queue': 'load-review-queue.sql',
  'Persist Immutable Review': 'persist-review.sql',
  'Persist RQ2 Evaluation': 'persist-evaluation.sql',
};
for (const [nodeName, fileName] of Object.entries(queryFiles)) {
  assert.equal(
    byName(workflow, nodeName).parameters.query.trim(),
    read(`infra/database/queries/wf08/${fileName}`),
    `${nodeName} SQL must match its standalone source.`,
  );
}

for (const node of workflow.nodes.filter((candidate) => candidate.type === 'n8n-nodes-base.code')) {
  assert.doesNotThrow(
    () => new Function('$input', '$', node.parameters.jsCode),
    `Code node ${node.name} must compile.`,
  );
}

assert.match(migration, /CREATE TABLE IF NOT EXISTS public\.exclusion_recommendation/);
assert.match(migration, /CREATE TABLE IF NOT EXISTS public\.exclusion_recommendation_review/);
assert.match(migration, /CREATE TABLE IF NOT EXISTS public\.exclusion_recommendation_evaluation/);
assert.match(migration, /wf08_resolve_ground_truth/);
assert.match(migration, /wf08_persist_recommendation/);
assert.match(migration, /wf08_persist_review/);
assert.match(migration, /wf08_persist_evaluation/);
assert.match(migration, /attempt_number=1/);
assert.match(migration, /primarySuccessWilson95Lower/);
assert.match(migration, /BEFORE UPDATE OR DELETE ON public\.exclusion_recommendation/);
assert.match(migration16, /er\.source_revision=p_source_revision/);
assert.match(migration16, /VALUES \(16,'Restrict WF-08 RQ2 evaluation to the selected source revision'\)/);

assert.doesNotMatch(
  apiHelper,
  /Replace-StringValue/,
  'WF-08 deployment must not recursively transform the workflow object because PowerShell can unwrap single-item arrays.',
);
assert.match(
  apiHelper,
  /016_wf08_evaluation_revision_cohort\.sql/,
  'WF-08 artifact contract must include migration 016.',
);
assert.match(
  apiHelper,
  /RequiredSchemaVersion\s*=\s*16/,
  'WF-08 API helper must report schema version 16.',
);

assert.match(
  apiHelper,
  /\$workflowJson = \$workflow \| ConvertTo-Json -Depth 100 -Compress/,
  'WF-08 deployment must stamp the artifact revision through a JSON round-trip that preserves array shape.',
);

assert.doesNotMatch(
  apiHelper,
  /return ,\(\$items\.ToArray\(\)\)/,
  'WF-08 n8n pagination must not return a nested array.',
);
assert.match(
  apiHelper,
  /return \$items\.ToArray\(\)/,
  'WF-08 n8n pagination must emit individual workflow and credential objects.',
);
assert.match(
  apiHelper,
  /credential metadata property '\$property' must be a non-empty scalar string/,
  'WF-08 credential resolution must fail closed on non-scalar metadata.',
);
assert.match(
  apiHelper,
  /'RecreateExclusionRecommendation'/,
  'WF-08 API helper must expose the constrained recreate action.',
);
assert.match(
  apiHelper,
  /ValidateSet\('GET', 'POST', 'PUT', 'DELETE'\)/,
  'WF-08 API helper must support DELETE only through its constrained action.',
);
assert.match(
  apiHelper,
  /Delete and recreate only '\$workflowName' without activation/,
  'WF-08 recreate must remain hard-scoped to the exact workflow name.',
);
assert.match(
  apiHelper,
  /WF-08 deletion was not confirmed/,
  'WF-08 recreate must verify deletion before creating the replacement.',
);
assert.match(
  apiHelper,
  /expected a fresh workflow identity/,
  'WF-08 recreate must require a new workflow ID after deletion.',
);

const researchQuestions = read('research_question/final_measurable_research_questions.md');
assert.match(
  researchQuestions,
  /What is the paired difference in strict macro-F1 between the memory-enabled LLM-based OWASP CRS WAF triage configuration and the otherwise equivalent memory-disabled baseline\?/,
);
assert.match(researchQuestions, /unsafe false-negative rate/);
assert.match(researchQuestions, /What percentage of Azure Application Gateway WAF exclusion recommendations/);

console.log('WF-08 compressed workflow, schema, SQL synchronization, safety boundary, and measurable RQs passed.');
