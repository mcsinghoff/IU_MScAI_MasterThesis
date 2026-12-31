import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const workflow = JSON.parse(readFileSync('./n8n/workflows/02-triage-one-event.json', 'utf8').replace(/^\uFEFF/, ''));
const canonicalSchema = JSON.parse(readFileSync('./n8n/schemas/triage-result.schema.json', 'utf8').replace(/^\uFEFF/, ''));

function node(name) {
  const matches = workflow.nodes.filter((n) => n.name === name);
  assert.equal(matches.length, 1, `Expected one node named ${name}, found ${matches.length}`);
  return matches[0];
}

function executeCodeNode(name, inputJson, ancestors = {}) {
  const code = node(name).parameters.jsCode;
  const fn = new Function('$input', '$', code);
  const $input = {
    first: () => ({ json: inputJson }),
    all: () => [{ json: inputJson }],
  };
  const $ = (ancestorName) => ({
    first: () => {
      if (!(ancestorName in ancestors)) throw new Error(`Missing mocked ancestor: ${ancestorName}`);
      return { json: ancestors[ancestorName] };
    },
  });
  return fn($input, $);
}

let passed = 0;
function test(name, fn) {
  try {
    fn();
    passed += 1;
    console.log(`PASS ${name}`);
  } catch (error) {
    console.error(`FAIL ${name}`);
    throw error;
  }
}

const openAi = node('OpenAI - Triage Event');

test('workflow structure and supported OpenAI node', () => {
  assert.equal(workflow.name, '02 - WAF Triage - Triage One Event');
  assert.equal(workflow.nodes.length, 20);
  assert.equal(Object.prototype.hasOwnProperty.call(workflow, 'active'), false);
  assert.equal(node('WF-06 Subworkflow Trigger').type, 'n8n-nodes-base.executeWorkflowTrigger');
  assert.equal(workflow.connections['WF-06 Subworkflow Trigger'].main[0][0].node, 'Validate Form Input');
  assert.equal(workflow.nodes.filter((n) => n.type === 'n8n-nodes-base.openAi').length, 0);
  assert.equal(workflow.nodes.filter((n) => n.type === '@n8n/n8n-nodes-langchain.openAi').length, 1);
  assert.equal(openAi.typeVersion, 2.3);
  assert.equal(openAi.parameters.resource, 'text');
  assert.equal(openAi.parameters.operation, 'response');
  assert.equal(openAi.parameters.simplify, false);
  assert.equal(openAi.parameters.modelId.mode, 'id');
  assert.equal(openAi.parameters.modelId.value, '={{ $json.experimentRun.modelName }}');
});

test('OpenAI node has no tools/storage/automatic truncation', () => {
  assert.equal(openAi.parameters.hideTools, 'hide');
  assert.deepEqual(openAi.parameters.builtInTools, {});
  assert.equal(openAi.parameters.options.store, false);
  assert.equal(openAi.parameters.options.parallelToolCalls, false);
  assert.equal(openAi.parameters.options.truncation, false);
});

test('OpenAI inference settings come from experiment_run', () => {
  assert.equal(
    openAi.parameters.options.reasoning.reasoningOptions.effort,
    '={{ $json.experimentRun.configuration.reasoningEffort }}',
  );
  assert.equal(
    openAi.parameters.options.textFormat.textOptions.verbosity,
    '={{ $json.experimentRun.configuration.textVerbosity }}',
  );
  assert.equal(openAi.parameters.options.textFormat.textOptions.type, 'json_schema');
});

test('embedded OpenAI JSON schema matches canonical derivative', () => {
  const expected = JSON.parse(JSON.stringify(canonicalSchema));
  delete expected.$schema;
  delete expected.$id;
  delete expected.title;
  const embedded = JSON.parse(openAi.parameters.options.textFormat.textOptions.schema);
  assert.deepEqual(embedded, expected);
});

test('OpenAI node remains on the single main inference path', () => {
  assert.equal(workflow.connections['Build Prompt Messages'].main[0][0].node, 'OpenAI - Triage Event');
  assert.equal(workflow.connections['OpenAI - Triage Event'].main[0][0].node, 'Capture Timing & Raw Response');
});

const baseEventRow = {
  event_id: 101,
  event_time: '2026-08-01T10:00:00Z',
  application_key: 'APP-901',
  listener_key: 'LISTENER-001',
  hostname: 'app.example.invalid',
  environment: 'TEST',
  waf_mode: 'PREVENTION',
  action: 'Blocked',
  rule_id: '942100',
  rule_group: 'REQUEST-942-APPLICATION-ATTACK-SQLI',
  message: 'SQL Injection Attack Detected',
  request_method: 'POST',
  request_uri: '/api/example',
  match_variable: 'ARGS:q',
  match_value: 'example',
  client_id_pseudonym: 'CLIENT-001',
};

function makeRun(configuration = { reasoningEffort: 'medium', textVerbosity: 'medium' }) {
  return {
    experiment_run_id: 7,
    memory_enabled: false,
    model_provider: 'OpenAI',
    model_name: 'gpt-5.6-terra',
    model_version: null,
    prompt_version: 'waf-triage-v1',
    configuration,
    status: 'PLANNED',
  };
}

function makePreflightRow(configuration, duplicate = null) {
  return {
    event_id: 101,
    experiment_run_id: 7,
    event_found: 1,
    run_found: 1,
    event_row: baseEventRow,
    run_row: makeRun(configuration),
    existing_triage_result_id: duplicate,
  };
}

test('preflight accepts explicit supported inference configuration', () => {
  const result = executeCodeNode(
    'Evaluate Preflight',
    makePreflightRow({ reasoningEffort: 'medium', textVerbosity: 'medium' }),
  );
  assert.equal(result[0].json.preflightOk, true);
  assert.deepEqual(result[0].json.experimentRun.configuration, {
    reasoningEffort: 'medium',
    textVerbosity: 'medium',
  });
});

test('preflight rejects empty inference configuration', () => {
  const result = executeCodeNode('Evaluate Preflight', makePreflightRow({}));
  assert.equal(result[0].json.preflightOk, false);
  assert.match(result[0].json.reason, /requires experiment_run\.configuration/);
});

test('preflight rejects unsupported configuration keys', () => {
  const result = executeCodeNode(
    'Evaluate Preflight',
    makePreflightRow({ reasoningEffort: 'medium', textVerbosity: 'medium', temperature: 0 }),
  );
  assert.equal(result[0].json.preflightOk, false);
  assert.match(result[0].json.reason, /Unsupported key/);
});

test('preflight rejects unsupported reasoning effort', () => {
  const result = executeCodeNode(
    'Evaluate Preflight',
    makePreflightRow({ reasoningEffort: 'xhigh', textVerbosity: 'medium' }),
  );
  assert.equal(result[0].json.preflightOk, false);
  assert.match(result[0].json.reason, /reasoningEffort must be low, medium, or high/);
});

test('preflight duplicate protection still stops before inference', () => {
  const result = executeCodeNode(
    'Evaluate Preflight',
    makePreflightRow({ reasoningEffort: 'medium', textVerbosity: 'medium' }, 999),
  );
  assert.equal(result[0].json.preflightOk, false);
  assert.match(result[0].json.reason, /Immutable duplicate protection/);
});

const validModelOutput = {
  classification: 'NEEDS_MANUAL_REVIEW',
  confidence: 0.55,
  summary: 'Available evidence is insufficient for a defensible TP/FP decision.',
  evidence: [
    {
      source: 'WAF_EVENT',
      observation: 'The request triggered the supplied CRS/WAF event.',
      reference: '942100',
    },
  ],
  uncertaintyReasons: ['Application-specific intent is unavailable.'],
  recommendedAction: 'INVESTIGATE',
  exclusionCandidate: null,
};

const preCall = {
  event: { eventId: 101 },
  experimentRun: {
    experimentRunId: 7,
    modelProvider: 'OpenAI',
    modelName: 'gpt-5.6-terra',
    modelVersion: null,
    promptVersion: 'waf-triage-v1',
    configuration: { reasoningEffort: 'medium', textVerbosity: 'medium' },
  },
  contextVersionsUsed: [],
  validatedMemories: [],
  memoryEnabled: false,
  promptVersion: 'waf-triage-v1',
  inferenceStartedAt: Date.now() - 10,
};

function makeRawResponse(outputText = validModelOutput) {
  return {
    id: 'resp_test_123',
    model: 'gpt-5.6-terra',
    status: 'completed',
    error: null,
    incomplete_details: null,
    service_tier: 'default',
    output: [
      { type: 'reasoning', id: 'rs_test', summary: [] },
      {
        type: 'message',
        id: 'msg_test',
        role: 'assistant',
        status: 'completed',
        content: [{ type: 'output_text', text: outputText, annotations: [], logprobs: [] }],
      },
    ],
    usage: {
      input_tokens: 321,
      output_tokens: 87,
      total_tokens: 408,
      input_tokens_details: { cached_tokens: 0 },
      output_tokens_details: { reasoning_tokens: 12 },
    },
  };
}

test('Responses API raw envelope is captured with token/model metadata', () => {
  const result = executeCodeNode(
    'Capture Timing & Raw Response',
    makeRawResponse(),
    { 'Build Prompt Messages': preCall },
  )[0].json;
  assert.deepEqual(result.parsedModelOutput, validModelOutput);
  assert.equal(result.openAiResponseId, 'resp_test_123');
  assert.equal(result.effectiveResponseModel, 'gpt-5.6-terra');
  assert.equal(result.inputTokens, 321);
  assert.equal(result.outputTokens, 87);
  assert.equal(result.responseStatus, 'completed');
  assert.deepEqual(result.outputItemTypes, ['reasoning', 'message']);
});

test('Responses API string JSON output is accepted without repair', () => {
  const raw = makeRawResponse(JSON.stringify(validModelOutput));
  const result = executeCodeNode(
    'Capture Timing & Raw Response',
    raw,
    { 'Build Prompt Messages': preCall },
  )[0].json;
  assert.deepEqual(result.parsedModelOutput, validModelOutput);
});

test('incomplete Responses API result is rejected', () => {
  const raw = makeRawResponse();
  raw.status = 'incomplete';
  raw.incomplete_details = { reason: 'max_output_tokens' };
  assert.throws(
    () => executeCodeNode('Capture Timing & Raw Response', raw, { 'Build Prompt Messages': preCall }),
    /status must be 'completed'/,
  );
});

test('refusal Responses API result is rejected', () => {
  const raw = makeRawResponse();
  raw.output[1].content = [{ type: 'refusal', refusal: 'Cannot comply.' }];
  assert.throws(
    () => executeCodeNode('Capture Timing & Raw Response', raw, { 'Build Prompt Messages': preCall }),
    /model returned a refusal/,
  );
});

test('unexpected tool-call output is rejected', () => {
  const raw = makeRawResponse();
  raw.output.unshift({ type: 'function_call', name: 'unexpected', arguments: '{}' });
  assert.throws(
    () => executeCodeNode('Capture Timing & Raw Response', raw, { 'Build Prompt Messages': preCall }),
    /unexpected tool\/call output item/,
  );
});

test('deterministic model-output validator accepts valid output and records Responses metadata', () => {
  const captured = executeCodeNode(
    'Capture Timing & Raw Response',
    makeRawResponse(),
    { 'Build Prompt Messages': preCall },
  )[0].json;
  const validated = executeCodeNode('Validate Model Output', captured)[0].json;
  assert.equal(validated.classification, 'NEEDS_MANUAL_REVIEW');
  assert.equal(validated.responseMetadata.responseApi, 'responses');
  assert.deepEqual(validated.responseMetadata.inferenceConfiguration, {
    reasoningEffort: 'medium',
    textVerbosity: 'medium',
  });
  assert.equal(validated.responseMetadata.responseStatus, 'completed');
});

test('exclusion consistency guard remains enforced', () => {
  const invalidOutput = {
    ...validModelOutput,
    classification: 'TRUE_POSITIVE',
    recommendedAction: 'CONSIDER_EXCLUSION',
    exclusionCandidate: {
      ruleId: '942100',
      rationale: 'Should fail.',
    },
  };
  const captured = executeCodeNode(
    'Capture Timing & Raw Response',
    makeRawResponse(invalidOutput),
    { 'Build Prompt Messages': preCall },
  )[0].json;
  assert.throws(
    () => executeCodeNode('Validate Model Output', captured),
    /exclusionCandidate is only valid/,
  );
});

console.log(`\n${passed} WF-02 regression tests passed.`);
