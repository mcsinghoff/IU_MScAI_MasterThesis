import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const workflow = JSON.parse(readFileSync('./n8n/workflows/03-analyst-review.json', 'utf8').replace(/^\uFEFF/, ''));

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
  fn();
  passed += 1;
  console.log(`PASS ${name}`);
}

test('workflow structure is analyst-review only and LLM-free', () => {
  assert.equal(workflow.name, '03 - WAF Triage - Analyst Review');
  assert.equal(workflow.nodes.length, 12);
  assert.equal(workflow.nodes.filter((n) => n.type === 'n8n-nodes-base.formTrigger').length, 1);
  assert.equal(workflow.nodes.filter((n) => n.type === 'n8n-nodes-base.form').length, 2);
  assert.equal(workflow.nodes.filter((n) => n.type.includes('openAi')).length, 0);
  assert.equal(workflow.nodes.filter((n) => n.type === 'n8n-nodes-base.postgres').length, 2);
});

test('review request validation accepts supported inputs', () => {
  const result = executeCodeNode('Validate Review Request', {
    triage_result_id: '1',
    analyst_key: 'analyst-01',
    validation_purpose: 'FEEDBACK',
  })[0].json;
  assert.deepEqual(result, {
    triageResultId: 1,
    analystKey: 'analyst-01',
    validationPurpose: 'FEEDBACK',
  });
});

test('review request validation rejects unsupported purpose', () => {
  assert.throws(
    () => executeCodeNode('Validate Review Request', {
      triage_result_id: 1,
      analyst_key: 'analyst-01',
      validation_purpose: 'OTHER',
    }),
    /validation_purpose/,
  );
});

const baseReview = {
  triage_result_id: 1,
  event_id: 3874,
  attempt_number: 1,
  memory_enabled: false,
  ai_classification: 'TRUE_POSITIVE',
  ai_confidence: 0.99,
  ai_rationale: 'Example rationale',
  ai_evidence: [{ source: 'WAF_EVENT', observation: 'Example', reference: null }],
  ai_recommended_action: 'RETAIN_PROTECTION',
  model_name: 'gpt-5.6-terra',
  prompt_version: 'waf-triage-v1',
  response_metadata: { exclusionCandidate: null },
  event_time: '2025-12-05T11:35:12Z',
  application_key: 'APP-902',
  listener_key: 'HttpsListener-APP-902-PROD',
  hostname: 'demo-prod-902.example.invalid',
  environment: 'PROD',
  waf_mode: 'PREVENTION',
  rule_id: '942150',
  rule_group: 'REQUEST-942-APPLICATION-ATTACK-SQLI',
  message: 'SQL Injection Attack',
  action: 'Matched',
  request_method: null,
  request_uri: '/',
  match_variable: 'MATCHED_VARS',
  match_value: 'example',
};

function preflightRow(overrides = {}) {
  return {
    triage_result_id: 1,
    analyst_key: 'analyst-01',
    validation_purpose: 'FEEDBACK',
    review_found: 1,
    review_row: { ...baseReview, ...(overrides.review_row || {}) },
    existing_validation_id: overrides.existing_validation_id ?? null,
  };
}

test('review preflight accepts immutable attempt-1 result', () => {
  const result = executeCodeNode('Evaluate Review Preflight', preflightRow())[0].json;
  assert.equal(result.preflightOk, true);
  assert.equal(result.triageResultId, 1);
  assert.equal(result.review.event_id, 3874);
});

test('review preflight rejects duplicate analyst/purpose review', () => {
  const result = executeCodeNode(
    'Evaluate Review Preflight',
    preflightRow({ existing_validation_id: 9 }),
  )[0].json;
  assert.equal(result.preflightOk, false);
  assert.match(result.reason, /Duplicate analyst validation blocked/);
});

test('review display HTML-escapes WAF-controlled strings', () => {
  const preflight = executeCodeNode(
    'Evaluate Review Preflight',
    preflightRow({
      review_row: {
        request_uri: '/<script>alert(1)</script>?a=1&b=2',
        match_value: '<img src=x onerror=alert(1)>',
      },
    }),
  )[0].json;
  const result = executeCodeNode('Build Review Display', preflight)[0].json;
  assert.match(result.reviewHtml, /&lt;script&gt;alert\(1\)&lt;\/script&gt;/);
  assert.match(result.reviewHtml, /&lt;img src=x onerror=alert\(1\)&gt;/);
  assert.equal(result.reviewHtml.includes('<script>alert(1)</script>'), false);
  assert.equal(result.reviewHtml.includes('<img src=x onerror=alert(1)>'), false);
});

test('analyst form exposes decision fields but no client-controlled hidden identity fields', () => {
  const fields = node('Analyst Decision Form').parameters.formFields.values;
  const names = fields.map((f) => f.fieldName).filter(Boolean);
  assert.deepEqual(names, ['analyst_classification', 'comment', 'reusable_knowledge']);
  assert.equal(fields.some((f) => f.fieldType === 'hiddenField'), false);
});

const ancestorPreflight = {
  triageResultId: 1,
  analystKey: 'analyst-01',
  validationPurpose: 'FEEDBACK',
  review: baseReview,
};

test('analyst submission accepts reusable knowledge only with explicit comment', () => {
  const result = executeCodeNode(
    'Validate Analyst Submission',
    {
      analyst_classification: 'FALSE_POSITIVE',
      comment: 'This application legitimately sends the matched structure.',
      reusable_knowledge: 'Yes',
    },
    { 'Evaluate Review Preflight': ancestorPreflight },
  )[0].json;
  assert.equal(result.triageResultId, 1);
  assert.equal(result.eventId, 3874);
  assert.equal(result.classification, 'FALSE_POSITIVE');
  assert.equal(result.reusableKnowledge, true);
});

test('analyst submission rejects reusable knowledge without comment', () => {
  assert.throws(
    () => executeCodeNode(
      'Validate Analyst Submission',
      {
        analyst_classification: 'FALSE_POSITIVE',
        comment: '',
        reusable_knowledge: 'Yes',
      },
      { 'Evaluate Review Preflight': ancestorPreflight },
    ),
    /non-empty analyst comment/,
  );
});

test('analyst submission rejects invalid classification', () => {
  assert.throws(
    () => executeCodeNode(
      'Validate Analyst Submission',
      {
        analyst_classification: 'MAYBE',
        comment: '',
        reusable_knowledge: 'No',
      },
      { 'Evaluate Review Preflight': ancestorPreflight },
    ),
    /analyst_classification/,
  );
});

test('Postgres nodes never update or delete immutable triage results', () => {
  const queries = workflow.nodes
    .filter((n) => n.type === 'n8n-nodes-base.postgres')
    .map((n) => n.parameters.query.toLowerCase())
    .join('\n');
  assert.match(queries, /insert into analyst_validation/);
  assert.equal(/update\s+triage_result/.test(queries), false);
  assert.equal(/delete\s+from\s+triage_result/.test(queries), false);
});

test('final result exposes WF-04 hand-off flag', () => {
  const result = executeCodeNode('Build Review Result', {
    analyst_validation_id: '5',
    triage_result_id: '1',
    event_id: '3874',
    analyst_key: 'analyst-01',
    validation_purpose: 'FEEDBACK',
    classification: 'FALSE_POSITIVE',
    reusable_knowledge: true,
    validated_at: '2026-08-31T20:00:00Z',
  })[0].json;
  assert.equal(result.analystValidationId, '5');
  assert.equal(result.memoryCandidateRequested, true);
});

console.log(`\n${passed} WF-03 regression tests passed.`);
