import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

function normalizeSql(text) {
  return String(text ?? '')
    .replace(/\r\n/g, '\n')
    .replace(/\r/g, '\n')
    .trimEnd();
}

const workflow = JSON.parse(readFileSync('./n8n/workflows/03-review-queue.json', 'utf8').replace(/^\uFEFF/, ''));
const loadSql = normalizeSql(readFileSync('./infra/database/queries/wf03/load-review-queue.sql', 'utf8'));
const insertSql = normalizeSql(readFileSync('./infra/database/queries/wf03/insert-queue-review.sql', 'utf8'));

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

test('queue workflow uses two authenticated webhooks and no LLM', () => {
  assert.equal(workflow.name, '03Q - WAF Triage - Review Queue');
  assert.equal(workflow.nodes.length, 10);
  assert.equal(workflow.nodes.filter((n) => n.type.includes('openAi')).length, 0);
  const webhooks = workflow.nodes.filter((n) => n.type === 'n8n-nodes-base.webhook');
  assert.equal(webhooks.length, 2);
  for (const webhook of webhooks) {
    assert.equal(webhook.typeVersion, 2.1);
    assert.equal(webhook.parameters.authentication, 'basicAuth');
    assert.equal(webhook.parameters.responseMode, 'responseNode');
    assert.equal(webhook.credentials.httpBasicAuth.id, '__HTTP_BASIC_AUTH_CREDENTIAL_ID__');
  }
  assert.notEqual(node('Review Queue GET').parameters.options?.ignoreBots, true);
});

test('queue request defaults feedback mode to lowest confidence first', () => {
  const result = executeCodeNode('Validate Queue Request', {
    query: { analyst_key: 'analyst-01' },
  })[0].json;
  assert.equal(result.ready, true);
  assert.equal(result.validationPurpose, 'FEEDBACK');
  assert.equal(result.blinded, false);
  assert.equal(result.sortKey, 'CONFIDENCE_ASC');
  assert.equal(result.reviewedFilter, 'PENDING');
});

test('ground truth mode is blinded and rejects AI-driven sort by coercing to chronological', () => {
  const result = executeCodeNode('Validate Queue Request', {
    query: {
      analyst_key: 'analyst-01',
      validation_purpose: 'GROUND_TRUTH',
      sort: 'CONFIDENCE_DESC',
      ai_classification: 'TRUE_POSITIVE',
    },
  })[0].json;
  assert.equal(result.blinded, true);
  assert.equal(result.aiClassification, '');
  assert.equal(result.sortKey, 'EVENT_TIME_ASC');
});

test('queue request validates rule prefix and paging bounds', () => {
  assert.throws(
    () => executeCodeNode('Validate Queue Request', {
      query: { analyst_key: 'analyst-01', rule_id: '942*' },
    }),
    /rule_id/,
  );
  assert.throws(
    () => executeCodeNode('Validate Queue Request', {
      query: { analyst_key: 'analyst-01', page_size: '1000' },
    }),
    /page_size/,
  );
});

test('queue SQL hides AI material server-side when blinded', () => {
  for (const field of ['classification', 'confidence', 'rationale', 'evidence', 'recommended_action', 'response_metadata']) {
    assert.match(loadSql, new RegExp(`CASE WHEN i\\.blinded THEN NULL ELSE tr\\.${field}`));
  }
  assert.match(loadSql, /i\.blinded = true\s+OR i\.ai_classification IS NULL\s+OR tr\.classification = i\.ai_classification/s);
});

test('queue SQL supports pending/reviewed filtering and safe parameterized sorting', () => {
  assert.match(loadSql, /reviewed_filter = 'PENDING'/);
  assert.match(loadSql, /reviewed_filter = 'REVIEWED'/);
  assert.match(loadSql, /sort_key = 'CONFIDENCE_ASC'/);
  assert.match(loadSql, /sort_key = 'RULE_ID'/);
  assert.equal(/\bEXECUTE\b/i.test(loadSql), false);
});

test('embedded queue SQL matches standalone source files', () => {
  assert.equal(normalizeSql(node('Load Review Queue').parameters.query), loadSql);
  assert.equal(normalizeSql(node('Insert Queue Analyst Validation').parameters.query), insertSql);
});

test('queue action accepts one-click feedback decisions', () => {
  const result = executeCodeNode('Validate Queue Review Action', {
    body: {
      triageResultId: 12,
      analystKey: 'analyst-01',
      validationPurpose: 'FEEDBACK',
      classification: 'TRUE_POSITIVE',
      comment: '',
      reusableKnowledge: false,
    },
  })[0].json;
  assert.equal(result.triageResultId, 12);
  assert.equal(result.classification, 'TRUE_POSITIVE');
  assert.equal(result.reusableKnowledge, false);
});

test('reusable knowledge requires feedback purpose and a comment', () => {
  assert.throws(
    () => executeCodeNode('Validate Queue Review Action', {
      body: {
        triageResultId: 12,
        analystKey: 'analyst-01',
        validationPurpose: 'GROUND_TRUTH',
        classification: 'FALSE_POSITIVE',
        comment: 'Reusable fact',
        reusableKnowledge: true,
      },
    }),
    /only be requested from FEEDBACK/,
  );
  assert.throws(
    () => executeCodeNode('Validate Queue Review Action', {
      body: {
        triageResultId: 12,
        analystKey: 'analyst-01',
        validationPurpose: 'FEEDBACK',
        classification: 'FALSE_POSITIVE',
        comment: '',
        reusableKnowledge: true,
      },
    }),
    /comment is required/,
  );
});

test('queue persistence is append-only and idempotent for analyst/purpose/result', () => {
  assert.match(insertSql, /INSERT INTO analyst_validation/i);
  assert.match(insertSql, /ON CONFLICT \(triage_result_id, analyst_key, validation_purpose\)\s+WHERE triage_result_id IS NOT NULL\s+DO NOTHING/i);
  assert.equal(/UPDATE\s+triage_result/i.test(insertSql), false);
  assert.equal(/DELETE\s+FROM\s+triage_result/i.test(insertSql), false);
  assert.equal(/UPDATE\s+analyst_validation/i.test(insertSql), false);
  assert.equal(/DELETE\s+FROM\s+analyst_validation/i.test(insertSql), false);
});

test('rendered queue escapes WAF-controlled strings and includes fast-action controls', () => {
  const state = executeCodeNode('Validate Queue Request', {
    query: { analyst_key: 'analyst-01', validation_purpose: 'FEEDBACK' },
  })[0].json;
  const rendered = executeCodeNode(
    'Build Review Queue HTML',
    {
      total_count: 1,
      queue_rows: [{
        triage_result_id: 12,
        event_time: '2025-12-05T11:35:12Z',
        application_key: 'APP-902',
        listener_key: 'listener',
        rule_id: '942150',
        rule_group: 'REQUEST-942',
        request_uri: '/<script>alert(1)</script>',
        request_method: 'POST',
        match_variable: 'ARGS:x',
        match_value: '<img src=x onerror=alert(1)>',
        message: 'SQL Injection Attack',
        ai_classification: 'TRUE_POSITIVE',
        ai_confidence: 0.99,
        ai_rationale: 'rationale',
        ai_evidence: [],
        ai_recommended_action: 'RETAIN_PROTECTION',
        analyst_validation_id: null,
      }],
    },
    { 'Validate Queue Request': state },
  )[0].json.html;
  assert.equal(rendered.includes('<script>alert(1)</script>'), false);
  assert.equal(rendered.includes('<img src=x onerror=alert(1)>'), false);
  assert.match(rendered, /submitQuick\(12, 'TRUE_POSITIVE'/);
  assert.match(rendered, /submitQuick\(12, 'FALSE_POSITIVE'/);
  assert.match(rendered, /submitQuick\(12, 'NEEDS_MANUAL_REVIEW'/);
  assert.match(rendered, /Comment \/ memory/);
  assert.match(rendered, /<details open><summary>Matched value \/ message<\/summary>/);
});

test('queue filter UI avoids sandbox-blocked localStorage', () => {
  const code = node('Build Review Queue HTML').parameters.jsCode;
  assert.equal(code.includes('localStorage'), false);
  assert.match(code, /url\.searchParams\.set\('analyst_key', analystKey\)/);
  assert.match(code, /window\.location\.assign\(url\.toString\(\)\)/);
});

test('blinded queue rendering does not expose AI values', () => {
  const state = executeCodeNode('Validate Queue Request', {
    query: { analyst_key: 'analyst-01', validation_purpose: 'GROUND_TRUTH' },
  })[0].json;
  const rendered = executeCodeNode(
    'Build Review Queue HTML',
    {
      total_count: 1,
      queue_rows: [{
        triage_result_id: 12,
        event_time: '2025-12-05T11:35:12Z',
        application_key: 'APP-902',
        listener_key: 'listener',
        rule_id: '942150',
        rule_group: 'REQUEST-942',
        request_uri: '/',
        request_method: 'POST',
        match_variable: 'ARGS:x',
        match_value: 'test',
        message: 'SQL Injection Attack',
        ai_classification: null,
        ai_confidence: null,
        ai_rationale: null,
        ai_evidence: null,
        ai_recommended_action: null,
        analyst_validation_id: null,
      }],
    },
    { 'Validate Queue Request': state },
  )[0].json.html;
  assert.match(rendered, /Blinded Ground-Truth\/Adjudication mode/);
  assert.match(rendered, />Hidden</);
  assert.equal(rendered.includes('Lowest AI confidence first'), false);
});

test('HTML response has anti-caching and browser-hardening headers', () => {
  const entries = node('Respond Review Queue HTML').parameters.options.responseHeaders.entries;
  const headers = Object.fromEntries(entries.map((entry) => [entry.name.toLowerCase(), entry.value]));
  assert.equal(headers['cache-control'], 'no-store');
  assert.equal(headers['x-frame-options'], 'DENY');
  assert.match(headers['content-security-policy'], /default-src 'none'/);
  assert.match(headers['content-security-policy'], /connect-src 'self'/);
});

console.log(`\n${passed} WF-03 review-queue regression tests passed.`);
