import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, '../..');
const runtime = path.join(root, 'n8n', 'workflows', '03-review-queue-v2.runtime.json');

function runPwsh(args) {
  return spawnSync('pwsh', ['-NoProfile', '-NonInteractive', ...args], {
    cwd: root,
    encoding: 'utf8',
    env: { ...process.env, NO_COLOR: '1', TERM: 'dumb' },
  });
}

function byName(workflow, name) {
  const matches = workflow.nodes.filter((node) => node.name === name);
  assert.equal(matches.length, 1, `Expected exactly one node named ${name}`);
  return matches[0];
}

const generated = runPwsh([
  '-File',
  path.join(root, 'tools', 'prepare-review-queue-route-v2-final.ps1'),
  '-OutputPath',
  runtime,
]);
assert.equal(
  generated.status,
  0,
  `WF-03 runtime generation failed.\nSTDOUT:\n${generated.stdout}\nSTDERR:\n${generated.stderr}`,
);

const workflow = JSON.parse(fs.readFileSync(runtime, 'utf8').replace(/^\uFEFF/, ''));
assert.equal(workflow.name, '03 - WAF Triage - Review Queue');
assert.equal(Object.hasOwn(workflow, 'active'), false);
assert.equal(workflow.nodes.length, 10);

const load = byName(workflow, 'Load Review Queue');
const write = byName(workflow, 'Insert Queue Analyst Validation');
const validateQueue = byName(workflow, 'Validate Queue Request');
const validateAction = byName(workflow, 'Validate Queue Review Action');
const html = byName(workflow, 'Build Review Queue HTML');
const response = byName(workflow, 'Respond Queue Action JSON');

assert.match(load.parameters.query, /tr\.experiment_run_id/);
assert.match(load.parameters.query, /er\.run_name/);
assert.match(load.parameters.query, /i\.experiment_run_id IS NULL OR tr\.experiment_run_id = i\.experiment_run_id/);
assert.match(String(load.parameters.options.queryReplacement), /\$json\.experimentRunId/);

assert.match(write.parameters.query, /DO UPDATE SET/);
assert.match(write.parameters.query, /CLEAR_VALIDATION/);
assert.match(write.parameters.query, /triage_result_id = NULL/);
assert.match(write.parameters.query, /\[SYSTEM_AUDIT\]/);
assert.match(String(write.parameters.options.queryReplacement), /\$json\.submissionKind/);

assert.match(validateQueue.parameters.jsCode, /experimentRunId/);
assert.match(validateAction.parameters.jsCode, /CLEAR_VALIDATION/);
assert.match(validateAction.parameters.jsCode, /SAVE_VALIDATION/);
assert.match(validateAction.parameters.jsCode, /reusable knowledge can only be requested from FEEDBACK/);
assert.match(validateAction.parameters.jsCode, /replace\(\/\\r\\n\?\/g, '\\n'\)/);
assert.match(validateAction.parameters.jsCode, /\\u0000-\\u0008/);
assert.doesNotMatch(validateAction.parameters.jsCode, /cleanString\(body\.comment, 4000, 'comment'\)/);

const htmlCode = html.parameters.jsCode;
assert.match(htmlCode, /Experiment run ID/);
assert.match(htmlCode, /Triage ID \/ Run/);
assert.match(htmlCode, /Run \$\{Number\(row\.experiment_run_id\)\}/);
assert.match(htmlCode, /CLEAR_VALIDATION/);
assert.match(htmlCode, /validationResultSink/);
assert.match(htmlCode, /SAVE_VALIDATION/);
assert.match(htmlCode, /row\.analyst_comment/);
assert.match(htmlCode, /row\.reusable_knowledge/);
assert.match(htmlCode, /renderAnalystComment/);
assert.match(htmlCode, /\[Show full\]/);
assert.match(htmlCode, /analyst-comment/);
assert.doesNotMatch(htmlCode, /escapeHtml\(short\(row\.analyst_comment, 300\)\)/);

// Long request URIs must wrap inside the WAF cell instead of overflowing into
// neighboring table columns. These are display-only CSS guarantees.
assert.match(htmlCode, /\.waf\{[^}]*overflow-wrap:anywhere/);
assert.match(htmlCode, /\.waf\{[^}]*word-break:break-word/);
assert.match(htmlCode, /\.waf\{[^}]*white-space:normal/);

// Route-v2 is intentionally sandbox-safe and uses a native GET form for filters.
// The bottom Apply control submits the exact same top form through its stable form ID.
assert.match(htmlCode, /<form id="reviewQueueFilters" class="toolbar" method="get" target="_top">/);
assert.match(htmlCode, /class="bottom-apply-row"/);
assert.match(htmlCode, /<button class="apply" type="submit" form="reviewQueueFilters">Apply<\/button>/);
assert.equal(
  (htmlCode.match(/<button class="apply"[^>]*>Apply<\/button>/g) ?? []).length,
  2,
  'Expected exactly two Apply buttons: top toolbar submit and bottom submit of the same GET form',
);

assert.equal(response.parameters.respondWith, 'text');
assert.match(response.parameters.responseBody, /Validation saved!/);
assert.doesNotMatch(response.parameters.responseBody, /parent\.location\.reload/);

const sqlSync = runPwsh([
  '-File',
  path.join(root, 'infra', 'database', 'queries', 'verify-sync.ps1'),
]);
assert.equal(
  sqlSync.status,
  0,
  `SQL synchronization check failed.\nSTDOUT:\n${sqlSync.stdout}\nSTDERR:\n${sqlSync.stderr}`,
);

console.log('WF-03 post-smoke regression checks passed.');
