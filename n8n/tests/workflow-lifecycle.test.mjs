import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, '../..');
const scriptPath = path.join(root, 'tools', 'n8n-workflow-lifecycle.ps1');
const source = fs.readFileSync(scriptPath, 'utf8').replace(/\r\n/g, '\n');

for (const flag of ['PublishAll', 'ActivateAll', 'UnpublishAll', 'DeactivateAll']) {
  assert.match(source, new RegExp(`\\[switch\\]\\$${flag}`));
}

const expectedPublishOrder = [
  '00 - WAF Triage - Health Check',
  '01 - WAF Triage - Import WAF Events',
  '02 - WAF Triage - Triage One Event',
  '04 - WAF Triage - Create Validated Memory',
  '05 - WAF Triage - Ingest Static Context',
  '03 - WAF Triage - Review Queue',
  '06 - WAF Triage - Experiment Batch',
  '06 - WAF Triage - Experiment Run Manager',
  '07 - WAF Triage - Evaluation and Export',
];
let previous = -1;
for (const name of expectedPublishOrder) {
  const index = source.indexOf(`'${name}'`);
  assert.ok(index > previous, `${name} is out of dependency order`);
  previous = index;
}

assert.match(source, /\[array\]::Reverse\(\$order\)/);
assert.match(source, /'publish' \{ 'activate' \}/);
assert.match(source, /'unpublish' \{ 'deactivate' \}/);
assert.match(source, /SupportsShouldProcess/);
assert.match(source, /03Q - WAF Triage - Review Queue Route v2/);

const escaped = scriptPath.replace(/'/g, "''");
const syntax = spawnSync(
  'pwsh',
  [
    '-NoProfile',
    '-NonInteractive',
    '-Command',
    `$tokens=$null;$errors=$null;[System.Management.Automation.Language.Parser]::ParseFile('${escaped}',[ref]$tokens,[ref]$errors)|Out-Null;if($errors.Count -gt 0){$errors|ForEach-Object{Write-Error $_.Message};exit 1}`,
  ],
  { cwd: root, encoding: 'utf8' },
);
assert.equal(
  syntax.status,
  0,
  `Lifecycle PowerShell syntax check failed.\nSTDOUT:\n${syntax.stdout}\nSTDERR:\n${syntax.stderr}`,
);

console.log('n8n workflow lifecycle helper checks passed.');
