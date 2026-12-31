import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, '../..');

function read(relativePath) {
  return fs.readFileSync(path.join(root, relativePath), 'utf8').replace(/\r\n/g, '\n');
}

const finalizer = read('tools/finalize-review-queue-css-feedback.ps1');
const wrapper = read('tools/prepare-review-queue-route-v2-final.ps1');
const apiHelper = read('tools/n8n-api-review-queue.ps1');
const insertSql = read('infra/database/queries/wf03/insert-queue-review-v2.sql');

// Persistence and Save-validation behavior must stay intact.
assert.match(finalizer, /target=\"quickDecisionSink\"/);
assert.match(finalizer, /target=\"validationResultSink\"/);
assert.match(finalizer, /submissionKind\" value=\"QUICK_DECISION/);
assert.match(finalizer, /submissionKind\" value=\"SAVE_VALIDATION/);
assert.match(finalizer, /this\.form\.querySelectorAll/);
assert.match(finalizer, /this\.classList\.add\('selected'\)/);
assert.match(finalizer, /select\.value=this\.value/);
assert.match(finalizer, /✓ Validation saved!/);
assert.doesNotMatch(wrapper, /finalize-review-queue-quick-refresh\.ps1/);
assert.match(apiHelper, /Direct row-local inline selection before hidden-iframe POST/);
assert.match(insertSql, /\$8::text AS submission_kind/);
assert.match(insertSql, /WHEN \(SELECT submission_kind FROM input\) = 'SAVE_VALIDATION'[\s\S]*THEN analyst_validation\.classification/);

const tempDir = fs.mkdtempSync(path.join(os.tmpdir(), 'wf03-feedback-test-'));
const runtimePath = path.join(tempDir, '03-review-queue-v2.runtime.json');
const wrapperPath = path.join(root, 'tools', 'prepare-review-queue-route-v2-final.ps1');

try {
  const generated = spawnSync(
    'pwsh',
    ['-NoProfile', '-File', wrapperPath, '-OutputPath', runtimePath],
    { cwd: root, encoding: 'utf8' },
  );

  assert.equal(
    generated.status,
    0,
    `WF-03 runtime generation failed.\nSTDOUT:\n${generated.stdout || ''}\nSTDERR:\n${generated.stderr || ''}`,
  );

  const workflow = JSON.parse(fs.readFileSync(runtimePath, 'utf8'));
  const buildHtml = workflow.nodes.find((node) => node.name === 'Build Review Queue HTML');
  const validateAction = workflow.nodes.find((node) => node.name === 'Validate Queue Review Action');
  const insertReview = workflow.nodes.find((node) => node.name === 'Insert Queue Analyst Validation');
  const respondAction = workflow.nodes.find((node) => node.name === 'Respond Queue Action JSON');

  assert.ok(buildHtml);
  assert.ok(validateAction);
  assert.ok(insertReview);
  assert.ok(respondAction);

  const htmlCode = String(buildHtml.parameters?.jsCode ?? '');
  assert.match(htmlCode, /<form class=\"actions\"[^>]*target=\"quickDecisionSink\"/);
  assert.match(htmlCode, /target=\"validationResultSink\"/);
  assert.match(htmlCode, /name=\"quickDecisionSink\"[^>]*style=\"display:none\"/);
  assert.match(htmlCode, /name=\"validationResultSink\" class=\"validation-result\"/);
  assert.match(htmlCode, /name=\"submissionKind\" value=\"QUICK_DECISION\"/);
  assert.match(htmlCode, /name=\"submissionKind\" value=\"SAVE_VALIDATION\"/);
  assert.match(htmlCode, /onpointerdown=\"this\.form\.querySelectorAll/);
  assert.match(htmlCode, /onclick=\"this\.form\.querySelectorAll/);
  assert.match(htmlCode, /this\.classList\.add\('selected'\)/);
  assert.match(htmlCode, /select\.value=this\.value/);
  assert.doesNotMatch(htmlCode, /<form class=\"actions\"[^>]*target=\"_top\"/);
  assert.doesNotMatch(htmlCode, /\.btn\.tp:focus/);

  const actionCode = String(validateAction.parameters?.jsCode ?? '');
  assert.match(actionCode, /submissionKind/);
  assert.match(String(insertReview.parameters?.options?.queryReplacement ?? ''), /\$json\.submissionKind/);

  assert.equal(respondAction.parameters?.respondWith, 'text');
  assert.match(String(respondAction.parameters?.responseBody ?? ''), /✓ Validation saved!/);
  assert.doesNotMatch(String(respondAction.parameters?.options?.responseCode ?? ''), /303/);
  const locationHeaders = (respondAction.parameters?.options?.responseHeaders?.entries ?? [])
    .filter((entry) => String(entry.name).toLowerCase() === 'location');
  assert.equal(locationHeaders.length, 0);

  // Execute the actual generated FP pointer-down handler against two independent rows.
  // This validates immediate row-local selection without relying on markDecisionLocal().
  const fpMatch = htmlCode.match(/value=\"FALSE_POSITIVE\" onpointerdown=\"([^\"]+)\" onclick=/);
  assert.ok(fpMatch, 'Could not extract generated FP direct handler.');
  const fpHandler = new Function(fpMatch[1]);

  class FakeClassList {
    constructor(values = []) { this.values = new Set(values); }
    add(value) { this.values.add(value); }
    remove(value) { this.values.delete(value); }
    contains(value) { return this.values.has(value); }
  }

  function makeRow() {
    const select = { value: 'TRUE_POSITIVE' };
    const wrap = {
      querySelector(selector) {
        return selector === '.comment-form select[name=classification]' ? select : null;
      },
    };
    const buttons = {
      tp: { value: 'TRUE_POSITIVE', classList: new FakeClassList(['btn', 'tp', 'selected']) },
      fp: { value: 'FALSE_POSITIVE', classList: new FakeClassList(['btn', 'fp']) },
      review: { value: 'NEEDS_MANUAL_REVIEW', classList: new FakeClassList(['btn', 'review']) },
    };
    const form = {
      querySelectorAll() { return [buttons.tp, buttons.fp, buttons.review]; },
    };
    for (const button of Object.values(buttons)) {
      button.form = form;
      button.closest = (selector) => selector === '.actions-wrap' ? wrap : null;
    }
    return { buttons, select };
  }

  const row1 = makeRow();
  const row2 = makeRow();
  fpHandler.call(row1.buttons.fp);
  fpHandler.call(row2.buttons.fp);

  assert.equal(row1.buttons.fp.classList.contains('selected'), true, 'Row 1 FP must become selected immediately.');
  assert.equal(row1.buttons.tp.classList.contains('selected'), false, 'Row 1 TP must be cleared.');
  assert.equal(row2.buttons.fp.classList.contains('selected'), true, 'Row 2 FP must become selected immediately.');
  assert.equal(row2.buttons.tp.classList.contains('selected'), false, 'Row 2 TP must be cleared.');
  assert.equal(row1.select.value, 'FALSE_POSITIVE', 'Row 1 Comment / memory classification must follow FP.');
  assert.equal(row2.select.value, 'FALSE_POSITIVE', 'Row 2 Comment / memory classification must follow FP.');
} finally {
  fs.rmSync(tempDir, { recursive: true, force: true });
}

console.log('WF-03 in-place direct-selection and existing save behavior checks passed.');
