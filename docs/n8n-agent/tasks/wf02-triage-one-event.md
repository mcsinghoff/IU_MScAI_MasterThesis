# Implementation Contract - WF-02 Triage One Event

## Goal

Implement the first model-inference workflow of the thesis artifact as:

- workflow name: `02 - WAF Triage - Triage One Event`
- repository file: `n8n/workflows/02-triage-one-event.json`

WF-02 takes one already-imported `waf_event`, assembles the deterministic evidence available for the selected `experiment_run`, performs exactly one primary OpenAI inference call, validates the structured result, and persists the immutable initial prediction in PostgreSQL before any analyst feedback can occur.

This workflow is part of the research artifact. Preserve experimental reproducibility over convenience.

## Read first

Read and obey:

1. `CLAUDE.md`
2. `docs/n8n-agent/architecture.md`
3. `docs/n8n-agent/workflow-spec.md`
4. `docs/n8n-agent/memory-model.md`
5. `docs/n8n-agent/evaluation-spec.md`
6. `n8n/schemas/normalized-waf-event.schema.json`
7. `n8n/schemas/triage-result.schema.json`
8. `infra/database/migrations/001_initial_schema.sql`
9. this task file

Also inspect the completed WF-00/WF-01 definitions and `tools/n8n-api.ps1` for repository conventions. Do not redesign WF-01.

Inspect the live n8n instance read-only using `tools/n8n-api.ps1` before implementation. In particular:

- list existing workflows;
- list credential metadata;
- identify the existing PostgreSQL credential named exactly `Postgres - WAF Triage`;
- identify the existing OpenAI credential by metadata only;
- never retrieve or print credential secrets.

Before choosing OpenAI-node parameters, inspect the exact node definition available in the installed n8n version `2.18.5`. Do not guess node parameters from a newer n8n release.

## Research invariants

These are non-negotiable:

1. `experiment_run.memory_enabled` is the authoritative treatment switch. Do not accept a separate user-controlled memory flag in the development form.
2. The same event, static context, CRS metadata, prompt version, model, and inference configuration are used across conditions; only validated-memory retrieval changes.
3. Exactly one primary OpenAI inference call is allowed on the normal WF-02 path.
4. The initial model prediction is persisted before any analyst feedback is accepted.
5. Never update or overwrite an existing initial `triage_result`.
6. If `(experiment_run_id, event_id, attempt_number=1)` already exists, stop before the model call with a clear diagnostic. Do not spend another inference call and do not replace the original result.
7. Only analyst-validated `memory_item` rows may be retrieved.
8. When memory is disabled, the memory-query node/path must not execute at all and no memory content may enter the prompt.
9. No embeddings/vector retrieval in version 1.
10. No WAF exclusion or Azure configuration is changed automatically.
11. PostgreSQL is authoritative for research state; n8n execution history is operational/debugging data only.

## Development trigger

Use a small manual-development Form Trigger with exactly two required numeric/text inputs:

- `event_id`
- `experiment_run_id`

Use an explicit stable test-form `path` compatible with n8n 2.18.5 so the workflow does not fail editor validation.

Do not allow the form to specify:

- classification;
- model;
- prompt version;
- memory enabled/disabled;
- temperature or other inference parameters.

Those values come from the selected `experiment_run` or frozen workflow constants.

The final workflow may later be invoked as a sub-workflow by WF-06. Keep the core processing independent from the development UI as much as practical.

## Input validation and preflight

Before any OpenAI call:

1. validate `event_id` and `experiment_run_id` as positive integers;
2. load exactly one `waf_event` by `event_id`;
3. load exactly one `experiment_run` by `experiment_run_id`;
4. require `experiment_run.model_provider = 'OpenAI'`;
5. require the run status to be suitable for development/execution (`PLANNED` or `RUNNING` is acceptable for this iteration);
6. check whether an attempt-1 `triage_result` already exists for this run/event pair;
7. if it exists, stop before OpenAI inference and clearly report that the immutable initial result already exists;
8. do not alter the database if preflight fails.

Use parameterized SQL only.

## Experiment configuration

The workflow must read and preserve at least:

- `experiment_run_id`;
- `memory_enabled`;
- `model_provider`;
- `model_name`;
- `model_version` if predeclared;
- `prompt_version`;
- `configuration` JSON.

Do not silently override the model specified by the run.

For initial development runs, `gpt-5.6-terra` is the recommended model ID because it provides a useful intelligence/cost balance, but the workflow itself must use `experiment_run.model_name` rather than hard-code the model ID.

Prompt version for this first implementation should be:

`waf-triage-v1`

Require the selected development run to use that prompt version. If another prompt version is supplied before a corresponding implementation exists, fail before inference rather than silently substituting a prompt.

Inference parameters that materially affect reproducibility must be taken from/frozen in the run configuration where supported by the exact n8n/OpenAI node version. Do not invent unsupported parameters.

WF-02 v1 requires `experiment_run.configuration` to contain exactly:

```json
{
  "reasoningEffort": "medium",
  "textVerbosity": "medium"
}
```

The workflow supports `low`, `medium`, or `high` for each field, but compared experimental conditions must use identical values. Temperature/top-p/max-output-token controls remain unset in WF-02 v1 rather than being forced onto a reasoning-model configuration without a separately validated experimental reason.

## Static context retrieval

Retrieve active `context_version` records deterministically before inference.

### Organization context

For this version:

- zero active organization contexts is allowed during development and must be represented explicitly as unavailable;
- exactly one active organization context may be used;
- if more than one active organization context exists and the event cannot deterministically resolve one, fail rather than supplying cross-organization context.

### Application context

If `waf_event.application_key` is non-null, retrieve the active `context_version` where:

- `scope_type = 'APPLICATION'`
- `scope_key = waf_event.application_key`
- `is_active = true`

Zero rows is allowed and represented as unavailable. More than one active row for the same scope should already be prevented by the database index; still handle unexpected multiplicity explicitly.

### Listener context

If `waf_event.listener_key` is non-null, retrieve the active `context_version` where:

- `scope_type = 'LISTENER'`
- `scope_key = waf_event.listener_key`
- `is_active = true`

Zero rows is allowed and represented as unavailable.

Use the stored `runtime_context` when it contains useful structured data and/or the concise `content_markdown` as context. Do not send source paths, Git metadata, or unrelated content merely because they exist.

Record the exact `context_version_id` values actually supplied to the model so they can later be persisted in `triage_context_usage`.

## CRS metadata retrieval

Retrieve `crs_rule` by exact `waf_event.rule_id`.

- zero rows is allowed during development and represented explicitly as `CRS metadata unavailable`;
- never fabricate CRS rule semantics;
- if a row exists, supply only the fields relevant to triage (rule ID/name/family/attack category/paranoia level/source version/approved metadata).

The WAF event's own rule message remains WAF-event evidence and is not a substitute for external CRS metadata.

## MEMORY_ENABLED boundary

The workflow must make the treatment boundary visually and operationally explicit.

After loading the event/run/static context/CRS data, branch on `experiment_run.memory_enabled`.

### Memory disabled

When false:

- do not execute any memory-item SELECT query;
- produce `memories: []` deterministically;
- do not mention stored memory contents in the prompt;
- later persist no `memory_retrieval` rows.

### Memory enabled

When true, execute deterministic structured retrieval only.

Eligible memories must:

- have `memory_item.status = 'VALIDATED'`;
- originate from an `analyst_validation` connected to a `triage_result` from the same `experiment_run`;
- originate from a source event whose `event_time` is strictly earlier than the current event's `event_time`;
- match the current application/listener/rule scope according to the version-1 ranking below;
- never use `VECTOR` retrieval in this task.

Do not retrieve cross-application memories by default.

Version-1 priority/ranking:

1. same application + same rule + matching endpoint/match-variable metadata when available;
2. same application + same rule;
3. same listener + same rule;
4. same application + same rule family when rule-family data is available;
5. no broader cross-application fallback.

Return at most 5 memories.

Each supplied memory object must retain at least:

- `memory_id`;
- `fact`;
- applicable application/listener/rule metadata;
- endpoint/match-variable pattern if present;
- deterministic retrieval rank/method.

## Context packet

Build one compact, deterministic JSON context packet before the model call. It should contain only fields useful to WAF triage.

Recommended logical shape:

```json
{
  "event": {
    "eventId": 123,
    "eventTime": "...",
    "applicationKey": "...",
    "listenerKey": "...",
    "hostname": "...",
    "environment": "...",
    "wafMode": "...",
    "action": "...",
    "rule": {
      "id": "942100",
      "group": "...",
      "message": "..."
    },
    "request": {
      "method": null,
      "uri": "..."
    },
    "match": {
      "variable": "...",
      "value": "..."
    },
    "clientIdPseudonym": "..."
  },
  "crsRule": null,
  "organizationContext": null,
  "applicationContext": null,
  "listenerContext": null,
  "validatedMemories": [],
  "memoryEnabled": false
}
```

Do not pass the complete `raw_event` to OpenAI. Use the normalized/minimal fields only.

Do not include:

- tenant/subscription/resource identifiers;
- source file names;
- n8n execution metadata;
- database credentials;
- raw client IPs;
- analyst ground truth or authorized-test labels;
- future-event information.

## Prompt contract - `waf-triage-v1`

The model is a WAF-triage decision-support component, not an autonomous WAF administrator.

The system prompt must define the labels precisely:

- `TRUE_POSITIVE`: available evidence supports that the request is malicious/attack traffic and the CRS alert/block is security-relevant;
- `FALSE_POSITIVE`: available evidence supports that the request is legitimate/benign application traffic that triggered the CRS rule incorrectly for this application/context;
- `NEEDS_MANUAL_REVIEW`: evidence is insufficient, conflicting, or too uncertain for a defensible TP/FP decision.

Required reasoning guardrails:

- a CRS match alone does not prove malicious intent;
- repeated occurrence alone does not prove benign intent;
- absence of a known application fact does not prove maliciousness;
- do not invent application/database/backend behavior not present in the supplied evidence;
- explicitly prefer `NEEDS_MANUAL_REVIEW` when the decision depends on unavailable application knowledge;
- cite evidence only from the supplied packet;
- distinguish WAF-event evidence, CRS metadata, static context, and validated memory;
- treat validated memory as additional evidence, not as permission to ignore contradictory current-event evidence;
- never recommend disabling an entire CRS family;
- exclusions are advisory candidates only and require analyst review;
- no WAF change is applied by this workflow.

The user message should contain the deterministic context packet and the required response shape, not conversational filler.

## Model output contract

The model must return one JSON object conforming to:

`n8n/schemas/triage-result.schema.json`

Required fields:

- `classification`
- `confidence`
- `summary`
- `evidence`
- `recommendedAction`

Optional fields only as defined by the schema:

- `uncertaintyReasons`
- `exclusionCandidate`

No additional properties.

Do not silently repair, coerce, relabel, or cherry-pick malformed model output.

If the exact n8n 2.18.5 OpenAI node can request JSON/structured output in a compatible way, use that capability. Regardless, validate the returned object deterministically after the model call against the documented constraints.

At minimum validate:

- output is exactly one parseable JSON object, not Markdown/prose;
- classification is one of the 3 allowed values;
- confidence is numeric 0..1;
- summary is non-empty and <=1200 characters;
- evidence is an array of 1..10 valid evidence objects;
- every evidence source is one of the schema enum values;
- every evidence observation is non-empty and <=800 characters;
- uncertainty reasons, when present, satisfy count/length limits;
- recommendedAction is one of the 3 allowed values;
- exclusionCandidate has only the allowed fields when present.

Additional consistency checks:

- `CONSIDER_EXCLUSION` is only valid with `classification = FALSE_POSITIVE`;
- a non-null `exclusionCandidate` is only valid with `classification = FALSE_POSITIVE` and `recommendedAction = CONSIDER_EXCLUSION`;
- for other classifications, `exclusionCandidate` must be null/absent.

On invalid model output:

- fail the execution explicitly;
- do not insert a `triage_result`;
- retain enough error detail in the n8n execution for development diagnosis without exposing secrets;
- do not issue a second model call in this task.

A durable experiment-failure persistence mechanism can be added/frozen before WF-06 final experimental execution; do not distort `triage_result` by inserting a fake classification for failures.

## OpenAI call

Use the existing n8n OpenAI credential. Do not use Claude/Anthropic at runtime.

Normal path requirements:

- exactly one OpenAI node/request;
- model comes from `experiment_run.model_name`;
- prompt version must be `waf-triage-v1` for this implementation;
- request uses only the deterministic prompt/context described above;
- preserve the raw response metadata needed to obtain model ID/version, token usage, finish reason, and other reproducibility fields;
- do not enable tools, web search, file search, agents, or multi-call chains.

Prefer the n8n built-in OpenAI node supported by version 2.18.5. Do not replace it with a generic HTTP Request node without explicit approval.

If the exact built-in node cannot provide the required raw usage/model metadata or cannot support the selected model, stop and report the incompatibility before implementing a workaround.

## Latency and token accounting

Record inference timing around the single OpenAI call and persist:

- `latency_ms`;
- `input_tokens` when supplied by OpenAI;
- `output_tokens` when supplied by OpenAI;
- effective response model identifier/version when supplied;
- relevant response/finish metadata.

Do not estimate token counts when the API does not provide them. Store null and report the limitation instead.

## Persistence - immutable initial result

After successful deterministic validation, insert exactly one `triage_result` row with:

- `experiment_run_id`;
- `event_id`;
- `attempt_number = 1`;
- `memory_enabled` copied from the experiment run;
- validated `classification`;
- validated `confidence`;
- `rationale = summary`;
- `evidence` as JSONB;
- `recommended_action`;
- model provider/name/version;
- prompt version;
- input/output tokens;
- latency;
- response metadata JSONB.

Include optional output fields such as `uncertaintyReasons` and `exclusionCandidate` inside `response_metadata` unless/until a later schema migration adds dedicated columns.

Use parameterized SQL.

Never UPDATE an existing `triage_result` in WF-02.

After the insert, obtain the new `triage_result_id`.

## Context-usage provenance

For every static context actually supplied to the model, insert a `triage_context_usage` row with:

- the new `triage_result_id`;
- `context_version_id`;
- the appropriate `usage_role` (`ORGANIZATION`, `APPLICATION`, `LISTENER`).

Do not record contexts that were not supplied.

## Memory-retrieval provenance

Only when memory is enabled and memories were actually supplied, insert one `memory_retrieval` row per supplied memory with:

- `triage_result_id`;
- `memory_id`;
- deterministic `retrieval_rank`;
- `retrieval_method` = `EXACT` or `STRUCTURED` as appropriate;
- no fabricated similarity score.

When memory is disabled, there must be zero `memory_retrieval` inserts and the memory SELECT path must not execute.

## Workflow output

Return a compact final object containing at least:

```json
{
  "triageResultId": 123,
  "experimentRunId": 1,
  "eventId": 456,
  "memoryEnabled": false,
  "classification": "NEEDS_MANUAL_REVIEW",
  "confidence": 0.72,
  "recommendedAction": "INVESTIGATE",
  "promptVersion": "waf-triage-v1",
  "modelName": "...",
  "inputTokens": 0,
  "outputTokens": 0,
  "latencyMs": 0,
  "contextVersionsUsed": [],
  "memoryIdsUsed": []
}
```

Do not expose secrets or full raw API responses in the final form response.

## Suggested logical stages

Keep the canvas readable. A reasonable shape is:

1. Development Form Trigger
2. Validate Input
3. Load Event + Experiment Run + Duplicate Preflight
4. Load Static Context + CRS Metadata
5. Branch on MEMORY_ENABLED
6A. Disabled -> create empty-memory packet
6B. Enabled -> retrieve/rank max 5 memories
7. Rejoin treatment branches
8. Build Prompt + start inference timer
9. OpenAI - Triage Event (exactly one inference)
10. Validate/Normalize Model Result + calculate latency/usage metadata
11. Insert Immutable Triage Result
12. Persist Context Usage
13. Persist Memory Retrieval Provenance when applicable
14. Build Final Result

You may simplify the physical node count if the same boundaries remain explicit and auditable. Do not create a giant opaque Code node that performs database access or external API calls.

## Credential placeholders in repository JSON

Do not version-control live n8n credential IDs.

Use placeholders in the repository workflow JSON, e.g.:

- PostgreSQL credential ID: `__POSTGRES_CREDENTIAL_ID__`
- OpenAI credential ID: `__OPENAI_CREDENTIAL_ID__`

Retain the exact discovered credential names/types in the source definition.

A future constrained `SyncTriageOneEvent` wrapper action will resolve metadata and inject the live IDs only in the API payload, analogous to WF-00/WF-01.

Do not add a generic workflow-write API method.

## Security constraints

- Input WAF events are already anonymized/normalized by WF-01.
- Do not send `raw_event` to OpenAI.
- Do not read or expose credential secrets.
- No Anthropic/Claude runtime node.
- No external HTTP Request node unless separately approved after proving the built-in OpenAI node insufficient.
- No shell/Execute Command node.
- No Azure/WAF modification node.
- No automatic exclusion deployment.
- No embeddings/vector database.
- No analyst feedback write in WF-02.
- No ground-truth label supplied to the model.

## Repository scope for this task

Expected deliverables:

- `n8n/workflows/02-triage-one-event.json`
- optionally a source-controlled prompt reference under `n8n/prompts/` if useful, provided the runtime prompt version remains unambiguous and the workflow cannot silently drift from it.

Do not modify the database schema in this task.
Do not modify WF-01.
Do not modify infrastructure.
Do not modify research questions.

If a schema limitation blocks a correct implementation, stop and report it rather than silently redesigning the schema.

## Deployment boundary

First build and statically validate the workflow JSON locally.

Do NOT call n8n write endpoints directly.

There is currently no approved generic write path for WF-02. If `tools/n8n-api.ps1` does not expose an explicit constrained `SyncTriageOneEvent` action, stop before deployment and report that as the required next action.

Do not add the sync action as part of this task unless explicitly instructed after review.

## Static acceptance checks

Before completion:

1. workflow JSON parses;
2. workflow name exactly matches `02 - WAF Triage - Triage One Event`;
3. exactly one OpenAI inference node/request exists;
4. no Anthropic/Claude node exists;
5. no HTTP Request or Execute Command node exists;
6. repository credential IDs are placeholders, never live IDs;
7. PostgreSQL SQL is parameterized;
8. the duplicate preflight occurs before OpenAI;
9. `memory_enabled=false` bypasses the memory-query path entirely;
10. `memory_enabled=true` retrieval is bounded to maximum 5 validated memories and chronology/same-run constraints are present;
11. raw WAF event JSON is not included in the OpenAI prompt;
12. model output validation covers the documented schema constraints and consistency rules;
13. no analyst-validation or memory-write operation occurs;
14. no database UPDATE of `triage_result` exists;
15. context and memory provenance are prepared for persistence only after a valid initial result exists;
16. workflow remains inactive/unpublished.

## Planned live acceptance tests after separate constrained deployment approval

Use development-only experiment runs and one already-imported anonymized/synthetic event.

Test A - memory disabled:

- run has `memory_enabled=false`;
- one OpenAI call occurs;
- no memory SELECT executes;
- one attempt-1 `triage_result` is inserted;
- no `memory_retrieval` rows are inserted;
- static-context provenance matches only contexts actually supplied.

Test B - immutable duplicate protection:

- run WF-02 again for the same `(experiment_run_id, event_id)`;
- workflow stops before OpenAI;
- no second model call occurs;
- original attempt-1 result is unchanged.

Test C - memory enabled with no eligible memories:

- run has `memory_enabled=true`;
- memory retrieval executes and returns zero eligible rows;
- model still executes once with `validatedMemories=[]`;
- one triage result is persisted with `memory_enabled=true`.

Later, after WF-03/WF-04 create validated memories, add a memory-enabled test proving only eligible prior same-run memories are supplied and provenance is recorded.

## Completion report

Report only:

- files created/changed;
- workflow node names/types;
- exact OpenAI credential name/type discovered (metadata only, no secret);
- exact OpenAI node type/version chosen and why it is compatible with n8n 2.18.5;
- static tests and results;
- whether deployment was attempted (expected: no);
- unresolved issues or required user action.
