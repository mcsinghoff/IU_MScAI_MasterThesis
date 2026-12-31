import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, '../..');

function read(relativePath) {
  return fs.readFileSync(path.join(root, relativePath), 'utf8').replace(/\r\n/g, '\n');
}

const migration = read('infra/database/migrations/003_review_queue_session.sql');
const loadSql = read('infra/database/queries/wf03/load-review-queue-v2.sql');
const insertSql = read('infra/database/queries/wf03/insert-queue-review-v2.sql');
const generator = read('tools/prepare-review-queue-route-v2.ps1');

assert.match(migration, /CREATE TABLE IF NOT EXISTS review_queue_session/);
assert.match(migration, /review_session_token uuid PRIMARY KEY DEFAULT gen_random_uuid\(\)/);
assert.match(migration, /interval '30 minutes'/);
assert.match(migration, /VALUES \(3, 'Add short-lived authenticated sessions for the analyst review queue'\)/);

assert.match(loadSql, /INSERT INTO review_queue_session/);
assert.match(loadSql, /review_session_token::text/);
assert.match(loadSql, /WHERE i\.ready = true/);
assert.match(loadSql, /av\.classification AS analyst_classification/);

assert.match(insertSql, /\$7::uuid AS review_session_token/);
assert.match(insertSql, /s\.review_session_token = i\.review_session_token/);
assert.match(insertSql, /s\.analyst_key = i\.analyst_key/);
assert.match(insertSql, /s\.validation_purpose = i\.validation_purpose/);
assert.match(insertSql, /s\.expires_at > now\(\)/);
assert.match(insertSql, /ON CONFLICT \(triage_result_id, analyst_key, validation_purpose\)/);
assert.match(insertSql, /DO UPDATE SET/);
assert.match(insertSql, /classification = EXCLUDED\.classification/);
assert.match(insertSql, /validated_at = now\(\)/);
assert.match(insertSql, /WHEN EXCLUDED\.comment IS NULL THEN analyst_validation\.comment/);
assert.match(insertSql, /EXISTS \(SELECT 1 FROM session_touch\) AS session_valid/);

assert.match(generator, /\$postWebhook\.parameters\.authentication = 'none'/);
assert.match(generator, /target=\"reviewActionSink\"/);
assert.match(generator, /markDecisionLocal/);
assert.match(generator, /btn\.review\.selected/);
assert.match(generator, /status\.review/);
assert.match(generator, /query\.reviewed \|\| 'ALL'/);
assert.match(generator, /Existing validation:\s+updated in place/);
assert.match(generator, /respondWith = 'json'/);
assert.doesNotMatch(generator, /Successful write:\s+HTTP 303 redirect/);

console.log('WF-03 editable review-session regression checks passed.');