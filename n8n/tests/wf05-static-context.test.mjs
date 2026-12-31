import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, '../..');

function read(relativePath) {
  return fs.readFileSync(path.join(root, relativePath), 'utf8').replace(/\r\n/g, '\n').trimEnd();
}

function stripAnsi(value) {
  return String(value ?? '').replace(/\x1B\[[0-?]*[ -/]*[@-~]/g, '');
}

function runPwsh(args) {
  return spawnSync('pwsh', ['-NoProfile', '-NonInteractive', ...args], {
    cwd: root,
    encoding: 'utf8',
    env: { ...process.env, NO_COLOR: '1', TERM: 'dumb' },
  });
}

function executeCode(node, items = [{ json: {} }]) {
  const fn = new Function('$input', node.parameters.jsCode);
  return fn({
    first() { return items[0]; },
    all() { return items; },
  });
}

const workflow = JSON.parse(read('n8n/workflows/05-ingest-static-context.json'));
const sql = read('infra/database/queries/wf05/upsert-context-version.sql');

assert.equal(workflow.name, '05 - WAF Triage - Ingest Static Context');
assert.equal(Object.hasOwn(workflow, 'active'), false);
assert.equal(workflow.nodes.length, 5);

const byName = new Map(workflow.nodes.map((node) => [node.name, node]));
const trigger = byName.get('When clicking Execute workflow');
const loader = byName.get('Load Compiled Static Context');
const validate = byName.get('Validate Static Context Documents');
const persist = byName.get('Create or Reuse Context Version');
const summarize = byName.get('Summarize Context Ingestion');
for (const node of [trigger, loader, validate, persist, summarize]) assert.ok(node);

assert.equal(trigger.type, 'n8n-nodes-base.manualTrigger');
assert.equal(loader.type, 'n8n-nodes-base.code');
assert.equal(validate.type, 'n8n-nodes-base.code');
assert.equal(persist.type, 'n8n-nodes-base.postgres');
assert.equal(summarize.type, 'n8n-nodes-base.code');
assert.match(loader.parameters.jsCode, /__WF05_CONTEXT_MANIFEST_JSON__/);
assert.equal(persist.credentials.postgres.id, '__POSTGRES_CREDENTIAL_ID__');
assert.equal(persist.parameters.query.replace(/\r\n/g, '\n').trimEnd(), sql);
assert.match(String(persist.parameters.options.queryReplacement), /documentsJson/);
assert.match(sql, /pg_advisory_xact_lock/);
assert.match(sql, /jsonb_to_recordset/);
assert.match(sql, /SET is_active = false/);
assert.match(sql, /MAX\(cv\.version\)/);
assert.match(sql, /'UNCHANGED' AS context_action/);
assert.match(sql, /'DEACTIVATED_MISSING' AS context_action/);
assert.match(summarize.parameters.jsCode, /deactivatedMissingCount/);
assert.equal(workflow.nodes.filter((node) => /openai|anthropic|langchain/i.test(String(node.type))).length, 0);

const tempRoot = fs.mkdtempSync(path.join(os.tmpdir(), 'wf05-context-test-'));
const knowledgeRoot = path.join(tempRoot, 'knowledge');
const runtimePath1 = path.join(tempRoot, 'wf05-runtime-1.json');
const runtimePath2 = path.join(tempRoot, 'wf05-runtime-2.json');
const runtimePath3 = path.join(tempRoot, 'wf05-runtime-3.json');
const badRuntimePath = path.join(tempRoot, 'wf05-runtime-bad.json');
const sourceCommit = '1111111111111111111111111111111111111111';

fs.mkdirSync(path.join(knowledgeRoot, 'organization'), { recursive: true });
fs.mkdirSync(path.join(knowledgeRoot, 'applications'), { recursive: true });
fs.mkdirSync(path.join(knowledgeRoot, 'listeners'), { recursive: true });

const orgText = '# Organization Context\r\n\r\n## Organization identifier\r\n\r\n`ORG-TEST`\r\n\r\n## Security guardrails\r\n\r\nHuman approval is required.\r\n';
const appText = '# Application Context\r\n\r\n## Application key\r\n\r\n`APP-TEST`\r\n\r\n## Purpose\r\n\r\nSynthetic application for WF-05 tests.\r\n';
const listenerText = '# Listener Context\r\n\r\n## Listener key\r\n\r\n`LISTENER-TEST`\r\n\r\n## Application key\r\n\r\n`APP-TEST`\r\n\r\n## Hostname and environment\r\n\r\nSynthetic listener.\r\n';

fs.writeFileSync(path.join(knowledgeRoot, 'organization', 'organization-context.md'), orgText);
fs.writeFileSync(path.join(knowledgeRoot, 'applications', 'app-test.md'), appText);
fs.writeFileSync(path.join(knowledgeRoot, 'listeners', 'listener-test.md'), listenerText);

function writeMap(environment, applicationContextFile = 'knowledge/applications/app-test.md') {
  fs.writeFileSync(path.join(knowledgeRoot, 'context-map.json'), JSON.stringify({
    applications: [{
      applicationKey: 'APP-TEST',
      contextFile: applicationContextFile,
      hostnames: ['app-test.example.invalid'],
    }],
    listeners: [{
      listenerKey: 'LISTENER-TEST',
      applicationKey: 'APP-TEST',
      contextFile: 'knowledge/listeners/listener-test.md',
      hostnames: ['app-test.example.invalid'],
      environment,
      wafMode: 'PREVENTION',
    }],
  }, null, 2));
}
writeMap('PROD');

function compile(outputPath) {
  const run = runPwsh([
    '-File', path.join(root, 'tools', 'prepare-static-context-workflow.ps1'),
    '-KnowledgeRoot', knowledgeRoot,
    '-OutputPath', outputPath,
    '-SourceCommit', sourceCommit,
  ]);
  assert.equal(run.status, 0, `WF-05 compiler failed.\nSTDOUT:\n${stripAnsi(run.stdout)}\nSTDERR:\n${stripAnsi(run.stderr)}`);
  return JSON.parse(fs.readFileSync(outputPath, 'utf8'));
}

const runtime1 = compile(runtimePath1);
const runtimeLoader1 = runtime1.nodes.find((node) => node.name === 'Load Compiled Static Context');
const runtimeValidate1 = runtime1.nodes.find((node) => node.name === 'Validate Static Context Documents');
assert.ok(runtimeLoader1);
assert.ok(runtimeValidate1);
assert.doesNotMatch(runtimeLoader1.parameters.jsCode, /__WF05_CONTEXT_MANIFEST_JSON__/);

const loaded1 = executeCode(runtimeLoader1);
assert.equal(loaded1.length, 1);
const manifest1 = loaded1[0].json;
assert.equal(manifest1.sourceCommit, sourceCommit);
assert.equal(manifest1.documents.length, 3);
assert.deepEqual(manifest1.documents.map((document) => document.scopeType), ['ORGANIZATION', 'APPLICATION', 'LISTENER']);
for (const document of manifest1.documents) {
  assert.match(document.contentHash, /^sha256:[0-9a-f]{64}$/);
  assert.doesNotMatch(document.contentMarkdown, /\r/);
}

const validated1 = executeCode(runtimeValidate1, loaded1);
assert.equal(validated1.length, 1);
assert.equal(validated1[0].json.documentCount, 3);
const normalizedDocuments1 = validated1[0].json.documents;
assert.equal(JSON.parse(validated1[0].json.documentsJson).length, 3);
const app1 = normalizedDocuments1.find((document) => document.scope_type === 'APPLICATION');
const listener1 = normalizedDocuments1.find((document) => document.scope_type === 'LISTENER');
assert.equal(app1.runtime_context.hostnames[0], 'app-test.example.invalid');
assert.equal(listener1.runtime_context.applicationKey, 'APP-TEST');
assert.equal(listener1.runtime_context.environment, 'PROD');
assert.equal(listener1.runtime_context.wafMode, 'PREVENTION');

const duplicateManifest = {
  ...manifest1,
  documents: [...manifest1.documents, { ...manifest1.documents[0] }],
};
assert.throws(
  () => executeCode(runtimeValidate1, [{ json: duplicateManifest }]),
  /duplicate scope/,
);
assert.throws(
  () => executeCode(runtimeValidate1, [{ json: { ...manifest1, sourceCommit: 'bad' } }]),
  /sourceCommit/,
);

// Line-ending normalization must make an equivalent LF checkout hash identically.
fs.writeFileSync(path.join(knowledgeRoot, 'organization', 'organization-context.md'), orgText.replace(/\r\n/g, '\n'));
fs.writeFileSync(path.join(knowledgeRoot, 'applications', 'app-test.md'), appText.replace(/\r\n/g, '\n'));
fs.writeFileSync(path.join(knowledgeRoot, 'listeners', 'listener-test.md'), listenerText.replace(/\r\n/g, '\n'));
const runtime2 = compile(runtimePath2);
const manifest2 = executeCode(runtime2.nodes.find((node) => node.name === 'Load Compiled Static Context'))[0].json;
const hashMap1 = new Map(manifest1.documents.map((document) => [`${document.scopeType}:${document.scopeKey}`, document.contentHash]));
const hashMap2 = new Map(manifest2.documents.map((document) => [`${document.scopeType}:${document.scopeKey}`, document.contentHash]));
assert.deepEqual(hashMap2, hashMap1);

// Runtime mapping changes must version the context even if Markdown is unchanged.
writeMap('TEST');
const runtime3 = compile(runtimePath3);
const manifest3 = executeCode(runtime3.nodes.find((node) => node.name === 'Load Compiled Static Context'))[0].json;
const listener3 = manifest3.documents.find((document) => document.scopeType === 'LISTENER');
assert.notEqual(listener3.contentHash, hashMap1.get('LISTENER:LISTENER-TEST'));
assert.equal(listener3.runtimeContext.environment, 'TEST');
assert.equal(
  manifest3.documents.find((document) => document.scopeType === 'APPLICATION').contentHash,
  hashMap1.get('APPLICATION:APP-TEST'),
);

// A context-map entry may not silently point at a different source document.
writeMap('TEST', 'knowledge/listeners/listener-test.md');
const badCompile = runPwsh([
  '-File', path.join(root, 'tools', 'prepare-static-context-workflow.ps1'),
  '-KnowledgeRoot', knowledgeRoot,
  '-OutputPath', badRuntimePath,
  '-SourceCommit', sourceCommit,
]);
assert.notEqual(badCompile.status, 0);
const badCompileOutput = `${stripAnsi(badCompile.stdout)}\n${stripAnsi(badCompile.stderr)}`;
assert.match(badCompileOutput, /APP-TEST/i);
assert.match(badCompileOutput, /knowledge[\\/]listeners[\\/]listener-test\.md/i);
assert.match(badCompileOutput, /knowledge[\\/]applications[\\/]app-test\.md/i);
writeMap('TEST');

const summary = executeCode(summarize, [
  { json: { context_version_id: 1, context_action: 'CREATED', scope_type: 'ORGANIZATION', scope_key: 'ORG-TEST', version: 1, source_path: 'knowledge/organization/organization-context.md', source_commit: sourceCommit, content_hash: manifest1.documents[0].contentHash, runtime_context: manifest1.documents[0].runtimeContext, is_active: true, created_at: '2026-09-02T08:00:00Z' } },
  { json: { context_version_id: 2, context_action: 'VERSION_CREATED', scope_type: 'APPLICATION', scope_key: 'APP-TEST', version: 2, source_path: 'knowledge/applications/app-test.md', source_commit: sourceCommit, content_hash: app1.content_hash, runtime_context: app1.runtime_context, is_active: true, created_at: '2026-09-02T08:00:00Z' } },
  { json: { context_version_id: 3, context_action: 'UNCHANGED', scope_type: 'LISTENER', scope_key: 'LISTENER-TEST', version: 1, source_path: 'knowledge/listeners/listener-test.md', source_commit: sourceCommit, content_hash: listener1.content_hash, runtime_context: listener1.runtime_context, is_active: true, created_at: '2026-09-02T08:00:00Z' } },
  { json: { context_version_id: 4, context_action: 'DEACTIVATED_MISSING', scope_type: 'APPLICATION', scope_key: 'APP-OLD', version: 1, source_path: 'knowledge/applications/app-old.md', source_commit: sourceCommit, content_hash: 'sha256:' + '2'.repeat(64), runtime_context: { applicationKey: 'APP-OLD' }, is_active: false, created_at: '2026-09-01T08:00:00Z' } },
])[0].json;
assert.equal(summary.documentCount, 3);
assert.equal(summary.createdCount, 1);
assert.equal(summary.versionCreatedCount, 1);
assert.equal(summary.unchangedCount, 1);
assert.equal(summary.deactivatedMissingCount, 1);

const sqlSyncRun = runPwsh(['-File', path.join(root, 'infra', 'database', 'queries', 'verify-sync.ps1')]);
assert.equal(sqlSyncRun.status, 0, `WF-05 SQL sync failed.\nSTDOUT:\n${stripAnsi(sqlSyncRun.stdout)}\nSTDERR:\n${stripAnsi(sqlSyncRun.stderr)}`);

const validateRun = runPwsh(['-File', path.join(root, 'tools', 'n8n-api.ps1'), '-Action', 'ValidateStaticContext']);
assert.equal(validateRun.status, 0, `WF-05 wrapper validation failed.\nSTDOUT:\n${stripAnsi(validateRun.stdout)}\nSTDERR:\n${stripAnsi(validateRun.stderr)}`);
const validateOutput = stripAnsi(validateRun.stdout);
assert.match(validateOutput, /Validated\s*:\s*True/i);
assert.match(validateOutput, /deterministic V1/i);
assert.match(validateOutput, /EligibleDocuments\s*:\s*\d+/i);

fs.rmSync(tempRoot, { recursive: true, force: true });
console.log('WF-05 static-context compiler and workflow checks passed.');
