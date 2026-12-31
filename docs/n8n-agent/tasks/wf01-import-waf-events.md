# Claude Implementation Task - WF-01 Import WAF Events

## Goal

Implement and maintain the deterministic research-data ingestion workflow:

- workflow name: `01 - WAF Triage - Import WAF Events`
- repository file: `n8n/workflows/01-import-waf-events.json`

WF-01 ingests an **already anonymized Azure Application Gateway WAF Log Analytics CSV export** into PostgreSQL. It must not call OpenAI, Claude, another LLM, or an external HTTP service.

## Read first

Read and obey:

1. `CLAUDE.md`
2. `docs/n8n-agent/architecture.md`
3. `docs/n8n-agent/workflow-spec.md`
4. `n8n/schemas/normalized-waf-event.schema.json`
5. `infra/database/migrations/001_initial_schema.sql`
6. `n8n/test-data/waf-events-canonical-synthetic.csv`

For local validation use the synthetic CSVs under `n8n/test-data/`. Keep any operational exports out of Git.

## Accepted source schemas

WF-01 accepts two deterministic CSV schemas:

1. the Azure Log Analytics/Application Gateway WAF export format described below, represented by the synthetic fixture,
2. the legacy canonical synthetic development schema for regression testing.

The Log Analytics fixture is semicolon-delimited UTF-8 CSV with a BOM. Configure the built-in n8n CSV parser with the following settings.

- delimiter: `;`
- BOM handling enabled

Do not parse CSV by splitting strings manually.

## Real Azure Log Analytics columns

The Log Analytics schema includes the following columns.

- `TenantId`
- `TimeGenerated`
- `ResourceId`
- `Category`
- `ResourceGroup`
- `SubscriptionId`
- `ResourceProvider`
- `Resource`
- `ResourceType`
- `OperationName`
- `requestUri_s`
- `Message`
- `instanceId_s`
- `SourceSystem`
- `details_message_s`
- `details_file_s`
- `details_line_s`
- `engine_s`
- `clientIp_s`
- `ruleSetType_s`
- `ruleSetVersion_s`
- `ruleId_s`
- `ruleGroup_s`
- `action_s`
- `details_data_s`
- `hostname_s`
- `policyId_s`
- `policyScope_s`
- `policyScopeName_s`
- `timeStamp_t`
- `transactionId_g`
- `Type`
- `_ResourceId`

The source file is expected to be anonymized before WF-01 receives it. Do not implement reversible anonymization inside WF-01.

## Azure-to-normalized mapping

Map each Azure row deterministically as follows.

| Normalized field | Source/derivation |
| --- | --- |
| `sourceType` | constant `LOG_ANALYTICS_CSV` |
| `sourceEventId` | deterministic composite `la|transactionId_g|ruleId_s|TimeGenerated|details_line_s` with null-safe fallback tokens |
| `eventTime` | prefer `timeStamp_t`, fall back to `TimeGenerated` |
| `applicationKey` | extract `APP-<number>` from `policyScopeName_s`; fall back to `hostname_s` |
| `listenerKey` | `policyScopeName_s` |
| `hostname` | `hostname_s` |
| `environment` | derive from listener first, then hostname, then policy ID; recognized values: `PROD`, `DEV`, `TEST`, `STAGING`/`STAGE`, `QA`, `UAT` |
| `wafMode` | derive from `policyId_s` containing `-detection-` or `-prevention-`; fall back to `Detected` => `DETECTION`, `Blocked` => `PREVENTION`; otherwise null |
| `action` | `action_s` |
| `rule.id` | `ruleId_s` |
| `rule.group` | `ruleGroup_s` |
| `rule.message` | prefer `Message`, fall back to `details_message_s` |
| `request.method` | null because the export does not contain HTTP method |
| `request.uri` | `requestUri_s` |
| `clientIdPseudonym` | `clientIp_s`, but only if it is already pseudonymized; reject obvious raw IPv4/IPv6 values |

### Match extraction

Use `details_message_s` and `details_data_s` to derive a compact match object:

- extract the ModSecurity variable from a trailing `at <VARIABLE>.` pattern in `details_message_s` when present;
- use the first bracketed `[VARIABLE:value]` structure in `details_data_s` to obtain the matched value;
- where the message contains only a collection such as `ARGS`, refine it with the argument name from the bracketed data when possible, e.g. `ARGS:state`;
- if a variable exists but no value is present (for example anomaly-score rules), keep `match.value = null`;
- if both are absent, `match` may be null.

### Additional context

Keep a small triage-useful set under `additionalContext`:

- `ruleSetType`
- `ruleSetVersion`
- `engine`
- `policyId`
- `policyScope`
- `policyScopeName`
- `transactionId`
- `logTimeGenerated`
- `detailsMessage`
- `detailsFile`
- `detailsLine`
- `instanceId`

Store the complete parsed anonymized source row in `raw_event`.

## Source-event identity

Do not use `transactionId_g` alone as `sourceEventId`: one HTTP request can produce multiple CRS rule hits.

WF-01 uses a deterministic composite to distinguish multiple matches in a transaction.

`la|transactionId_g|ruleId_s|TimeGenerated|details_line_s`

This preserves idempotency while allowing multiple rule hits within the same transaction. Duplicate derived source IDs within one uploaded batch are a validation error.

## Validation rules

Validate the complete batch before any database insert.

For all accepted schemas:

- `source_event_id`: required and non-empty after mapping;
- `event_time`: strict RFC-3339/ISO-8601 date-time with valid calendar/time components;
- `rule_id`: required and must begin with `9`;
- `request_uri`: required and non-empty;
- `waf_mode`: null or `DETECTION`/`PREVENTION`;
- duplicate non-null source IDs inside the uploaded batch: reject with row diagnostics;
- raw-looking IPv4/IPv6 in `client_id_pseudonym`: reject and require anonymization before import.

For Azure Log Analytics rows additionally enforce, when present:

- `Category = ApplicationGatewayFirewallLog`;
- `ruleSetType_s = OWASP CRS`;
- `ruleSetVersion_s = 3.2` for the frozen thesis dataset;
- `transactionId_g` is required.

## Stable content-hash contract

Use SHA-256 over a deterministic JSON-array serialization of these normalized values, in this exact order:

1. `applicationKey`
2. `listenerKey`
3. `hostname`
4. `environment`
5. `wafMode`
6. `action`
7. `rule.id`
8. `rule.group`
9. `rule.message`
10. `request.method`
11. `request.uri`
12. `match.variable`
13. `match.value`
14. `clientIdPseudonym`

Represent null consistently. Do not include `sourceEventId`, `eventTime`, transaction ID, or import-batch metadata. This intentionally allows repeated/campaign-like requests at different times to share a content hash.

## PostgreSQL behavior

Populate the existing `waf_event` table only; do not change the database schema for this task.

Persist:

- mapped scalar columns;
- `normalized_event` = normalized object;
- `raw_event` = original parsed anonymized source row;
- `content_hash` = deterministic SHA-256;
- `import_batch` = execution-specific identifier containing no customer data.

Use the existing n8n credential named exactly `Postgres - WAF Triage` and parameterized SQL only.

Idempotency remains application-level for version 1: when the same `source_type='LOG_ANALYTICS_CSV'` and `source_event_id` already exists, return `skipped-existing` rather than inserting another row. The known concurrent-import race remains accepted until a future explicit schema migration adds a unique constraint.

## Workflow shape

Keep the approved seven-node WF-01 shape so the constrained wrapper remains valid:

1. `Upload WAF CSV Export` - Form Trigger
2. `Parse WAF CSV` - Extract From File / CSV
3. `Validate Batch` - Code; detect source schema, map Azure rows to canonical intermediate fields, validate complete batch
4. `Normalize Events & Build Hash Input` - Code
5. `Compute Content Hash` - Crypto / SHA-256
6. `Upsert-Check WAF Event` - PostgreSQL
7. `Build Import Summary` - Code

No AI node, HTTP Request node, Execute Command node, or WAF-policy write is allowed.

## Security and research constraints

- Raw/non-anonymized customer WAF exports must not be imported or committed.
- Explicitly user-approved anonymized research exports may be used for controlled manual testing but must not be committed to the repository.
- No AI/LLM node in WF-01.
- No external HTTP request node.
- No shell/Execute Command node.
- No automatic WAF change.
- No credentials created, edited, exported, or rotated.
- Keep the repository credential placeholder `__POSTGRES_CREDENTIAL_ID__`; the constrained wrapper injects the live ID only in the API payload.
- Preserve the PowerShell URL interpolation convention `"workflows/$($workflowId)..."`.

## Deployment boundary

Deployment is allowed only through:

```powershell
./tools/n8n-api.ps1 -Action SyncImportWafEvents
```

Do not bypass the wrapper with direct API calls. The workflow must remain inactive/unpublished.

## Acceptance checks

Static/regression checks:

- workflow JSON parses;
- exactly the approved seven nodes exist;
- parser uses semicolon delimiter and BOM handling;
- no OpenAI/Anthropic/HTTP Request/Execute Command nodes exist;
- exactly one Postgres credential reference exists and uses the repository placeholder;
- six-row synthetic fixture maps successfully;
- synthetic repeated-content rows produce the same content hash while keeping distinct source IDs;
- invalid timestamp, non-9 rule ID, raw IP, wrong CRS version, and duplicate source-ID cases fail validation.

Expected result for `waf-events-log-analytics-synthetic.csv`

- 6 parsed rows
- 6 unique source IDs
- application keys `APP-901` and `APP-902`
- environments: `PROD`, `DEV`, `TEST`;
- WAF modes: `DETECTION`, `PREVENTION`;
- rule set: OWASP CRS `3.2` only.

Live import expectations for a previously empty `waf_event` table:

- first import: all valid rows inserted, none skipped;
- second import of the identical export: zero inserted, all rows skipped-existing;
- no workflow publication/activation.

## Completion report

Report only:

- files/workflows changed;
- static/live tests and results;
- deviations from this contract;
- unresolved errors or required user actions.
