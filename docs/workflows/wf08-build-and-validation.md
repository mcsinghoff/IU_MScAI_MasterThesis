# WF-08 Build, Validation and n8n Synchronization

The source-controlled workflow payload is stored as:

`n8n/workflows/08-exclusion-recommendation-and-review.json.gz.b64`

It is a base64-encoded gzip representation of the complete n8n workflow JSON. This keeps the large generated workflow artifact exact and reviewable without changing any existing workflow file.

## Materialize the runtime JSON

From the repository root in PowerShell 7:

```powershell
.\tools\prepare-wf08-workflow.ps1
```

The helper writes:

`n8n/workflows/08-exclusion-recommendation-and-review.runtime.json`

To validate without writing the runtime file:

```powershell
.\tools\prepare-wf08-workflow.ps1 -ValidateOnly
```

The helper checks the workflow name, node count, inactive source state, exactly one OpenAI node, and the absence of HTTP/Azure deployment-capable nodes.

## Run the static test

Node.js 20 or later:

```powershell
node .\n8n\tests\wf08-exclusion-recommendation.test.mjs
```

The test decompresses the source artifact and verifies:

- workflow graph integrity and unique node identifiers;
- n8n editor-critical array shape, including nested `connections.main` branches, IF condition arrays, and response-header entry arrays;
- strict OpenAI structured-output schema synchronization;
- standalone SQL synchronization for all PostgreSQL nodes;
- JavaScript compilation for every Code node;
- one OpenAI call with response storage and tools disabled;
- absence of deployment-capable HTTP/Azure nodes;
- required immutable database tables, functions and triggers;
- the measurable RQ1 and RQ2 formulations.

## Validate the constrained n8n API payload

The main n8n API facade now exposes WF-08-specific actions. Local validation performs no network or database operation:

```powershell
.\tools\n8n-api.ps1 -Action ValidateExclusionRecommendation
```

The validation decodes the source artifact, verifies the complete 26-node graph, checks the five PostgreSQL queries against their standalone SQL copies, verifies the OpenAI schema and safety settings, and confirms that the credential and artifact-revision placeholders remain intact.

## Inspect and synchronize WF-08

Inspect the live n8n instance without writing:

```powershell
.\tools\n8n-api.ps1 -Action InspectExclusionRecommendation
```

Preview the synchronization:

```powershell
.\tools\n8n-api.ps1 -Action SyncExclusionRecommendation -WhatIf
```

Create WF-08 when absent or update only that exact workflow when it already exists:

```powershell
.\tools\n8n-api.ps1 -Action SyncExclusionRecommendation
```

Verify the read-back state:

```powershell
.\tools\n8n-api.ps1 -Action InspectExclusionRecommendation
```

The constrained helper:

- resolves the existing PostgreSQL, OpenAI and HTTP Basic Auth credentials by name and type without reading their secrets;
- injects credential IDs only into the n8n API payload;
- refuses ambiguous credential or workflow matches;
- refuses to modify WF-08 while it is active/published;
- preserves n8n's nested single-item arrays while stamping the artifact revision into the API payload;
- rejects flattened connection branches, IF conditions, or response-header entries before deployment;
- reads the workflow back and compares graph, code, queries, credentials and settings;
- creates or updates only `08 - WAF Triage - Exclusion Recommendation and Review`;
- never activates or publishes the workflow;
- cannot deploy an Azure WAF exclusion.

The defaults are:

```text
Postgres - WAF Triage
OpenAI - Thesis Runtime
HTTP Basic Auth - waf_triage_agent
```

Override a name explicitly when the n8n instance uses a different existing credential name.

## Database prerequisite

Workflow synchronization does not apply database migration 015. WF-08 requires:

`infra/database/migrations/015_wf08_exclusion_recommendation.sql`

Apply and verify that migration in a separate, reviewed database step before executing WF-08. The API helper reports `RequiredSchemaVersion = 15` and `DatabaseChecked = false` so that workflow creation cannot be mistaken for database readiness.

## Deployment boundary

The synchronization helper only creates or updates the inactive n8n workflow. It does not deploy, activate or publish WF-08, apply migration 015, change credentials, modify WF-00 through WF-07, or alter an Azure WAF policy.
