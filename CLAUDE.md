# Claude Code Scope - IU MSc AI Master Thesis

This repository contains a master's-thesis research artifact. Claude Code may be used as a narrowly scoped implementation tool for n8n workflow construction. It must not redesign the research architecture.

## Read first

Before making changes, read:

- `README.md`
- `docs/thesis-evidence/README.md`
- `research_question/refined_master_thesis_research_questions.md`
- `docs/n8n-agent/architecture.md`
- `docs/n8n-agent/workflow-spec.md`
- `docs/n8n-agent/memory-model.md`
- `docs/n8n-agent/evaluation-spec.md`
- `n8n/schemas/normalized-waf-event.schema.json`
- `n8n/schemas/triage-result.schema.json`

For a task-specific implementation, also read the matching file under `docs/n8n-agent/tasks/` before editing anything. For WF-01, the authoritative task is:

- `docs/n8n-agent/tasks/wf01-import-waf-events.md`

## Runtime-model constraint

The resulting n8n workflows MUST use the existing OpenAI credential in n8n for runtime inference.

Claude/Anthropic MUST NOT be used as an inference provider inside the resulting workflow.

Claude Code is only the implementation tool.

## Research constraints

- Preserve `MEMORY_ENABLED` as the primary treatment switch.
- Persist and score the initial triage prediction before any analyst feedback.
- Never overwrite an initial prediction with an analyst label.
- Only analyst-validated information may become persistent memory.
- No WAF exclusion may be deployed automatically.
- PostgreSQL `waf_triage` is authoritative for research state.
- Prefer deterministic normalization/retrieval over extra LLM calls.
- Target one OpenAI inference call per WAF event on the normal triage path.
- Do not introduce embeddings/vector retrieval unless explicitly requested.

## Allowed repository scope

Read:
- `docs/n8n-agent/`
- `n8n/`
- `knowledge/`
- `tools/`
- `research_question/`

Write:
- `n8n/`
- `tools/` only when the requested implementation requires wrapper changes
- `infra/database/queries/` for standalone SQL source-of-truth files (see "SQL query source-of-truth convention" below); `infra/database/migrations/` remains off-limits unless explicitly instructed

Do not modify unless explicitly instructed:
- `infra/`
- `research_question/`
- thesis prose, archived data and evidence
- GitHub workflows/settings

## n8n access

Use only the repository-provided `tools/n8n-api.ps1` wrapper when available.

The wrapper may resolve the n8n base URL from the Azure Container App and the API key from Azure Key Vault at runtime. It may alternatively use these process environment variables when explicitly configured:

- `N8N_BASE_URL`
- `N8N_API_KEY`
- `N8N_API_KEY_SECRET_NAME`

Never print, log, persist, copy into source control, or expose secret values. Do not call `az keyvault secret show` directly when the wrapper can perform the required lookup.

Credential names/IDs may be inspected only as required to bind existing credentials. Never export credential secrets.

The wrapper intentionally does not expose generic workflow-write methods. API writes are allowed only through explicit constrained wrapper actions. At present:

- `SyncHealthCheck` may create/update only `00 - WAF Triage - Health Check` from `n8n/workflows/00-waf-triage-health-check.json`.
- `SyncImportWafEvents` may create/update only `01 - WAF Triage - Import WAF Events` from `n8n/workflows/01-import-waf-events.json`.
- Both actions must resolve the existing `Postgres - WAF Triage` credential by metadata only; secret values must never be exported.
- The WF-01 repository definition must retain `__POSTGRES_CREDENTIAL_ID__`; `SyncImportWafEvents` injects the live credential ID only in the API payload.
- `SyncImportWafEvents` is restricted to the approved seven-node WF-01 shape and must refuse unexpected/extra nodes.
- Neither action may publish/activate a workflow. `SyncImportWafEvents` must refuse to update WF-01 if it is already active/published.
- Do not bypass these restrictions with direct `Invoke-RestMethod`, `curl`, the n8n API playground, or another API client.

## SQL query source-of-truth convention

Every SQL query executed by an n8n Postgres node, in any workflow, must also exist as a standalone, current `.sql` file in Git — reviewable independent of the workflow JSON and independent of the live n8n instance. This is a permanent rule for all current and future workflows, not just the workflow that introduced it.

- `infra/database/migrations/` remains schema migrations **only**. A schema change must never be represented only inside a workflow.
- Every other Postgres-node query lives under `infra/database/queries/<workflow-id>/<descriptive-kebab-name>.sql` (e.g. `infra/database/queries/wf02/load-event-run-duplicate.sql`).
- `infra/database/queries/README.md` documents this convention and indexes the files by workflow.
- The standalone file's content must be identical to the corresponding node's embedded `query` parameter, modulo line-ending/trailing-newline normalization only — no other normalization (no whitespace/comment stripping). `infra/database/queries/verify-sync.ps1` enforces this and must pass before a workflow change touching a Postgres node's query is considered complete.
- When adding or changing a workflow's Postgres node query, update the matching standalone file and rerun `verify-sync.ps1` in the same change.

## PowerShell tooling convention

When interpolating variables into URL/path strings, especially immediately before delimiters such as `?`, `&`, `/`, or `:`, use an explicit subexpression. Example:

```powershell
"workflows/$($workflowIdToUpdate)?publishIfActive=false"
```

Do not regress this to ambiguous forms such as `"workflows/$workflowIdToUpdate?publishIfActive=false"`.

## Implementation procedure

1. Inspect the n8n instance read-only first using `tools/n8n-api.ps1`.
2. Record existing workflow names/IDs relevant to the task.
3. Identify existing credential names/IDs without exposing secret values.
4. Build workflow JSON locally under `n8n/workflows/`.
5. Validate JSON and node connections before API deployment.
6. Keep every Postgres node's query synced to its standalone file under `infra/database/queries/` and run `infra/database/queries/verify-sync.ps1` before considering a Postgres-node change complete.
7. Create/update only the workflows defined in `docs/n8n-agent/workflow-spec.md` and only through explicit constrained wrapper actions.
8. Read back a deployed workflow and compare it with the intended definition.
9. Test with synthetic data under `n8n/test-data/`, read-only operational preflights such as WF-00, or an explicitly user-approved anonymized research export. Raw/non-anonymized customer WAF data must never be used.
10. Correct a failing implementation at most two times per test failure, then stop and report the remaining problem.

## Forbidden behavior

- Do not access or import raw/non-anonymized production/customer WAF data. Explicitly user-approved anonymized research exports are allowed for controlled WF-01 testing but must not be committed to Git.
- Do not modify Azure infrastructure.
- Do not create or rotate secrets.
- Do not change the research question or experimental design.
- Do not replace OpenAI with Anthropic/Claude in runtime workflows.
- Do not enable automatic WAF-policy modification.
- Do not silently change schemas, labels, or evaluation semantics.
- Do not call n8n write endpoints directly; use only an explicit constrained wrapper action.

## Completion report

At the end of an implementation task, report only:
- workflow names and IDs created/updated;
- tests executed and their results;
- deviations from the specification;
- unresolved errors or required user actions.
