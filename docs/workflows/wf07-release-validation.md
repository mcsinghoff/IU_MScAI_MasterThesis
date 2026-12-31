# WF-07 release validation - 2026-09-05

## Scope and resulting source

- Required database migration level: 001-010.
- Metric algorithm: `WF07_PAIRED_STRICT_ABSTENTION_V2`.
- Nine-node, deterministic, LLM-free WF-07 workflow.
- No canonical WF-00-06 workflow JSON or accepted analyst-review UI was changed by this release.

## Executed validation

The following checks passed on the historical WF-07 release. These results refer to the original validation environment.

| Validation | Outcome |
|---|---|
| WF-02 logic regressions | Passed |
| WF-06 reproducible batch regressions | Passed |
| WF-06 frozen-memory snapshot regressions | Passed |
| WF-07 deterministic metrics, protocol gates and export regressions | Passed |
| Exhaustive small-count confusion matrices (4,095 cases) | Passed |
| PowerShell constrained n8n API helper, using mocked HTTP | Passed |
| PowerShell database helper, using a stubbed PostgreSQL client | Passed |
| Canonical SQL/runtime/workflow synchronization | Passed |
| WF-07 local deployment contract | Passed |
| PostgreSQL migration 006 persistence and immutable snapshots | Passed |
| PostgreSQL migration 009 provenance and safe reapplication | Passed |
| PostgreSQL migration 010 and actual workflow JavaScript integration | Passed |
| Persisted JSON/CSV exports, repeat-run identity and CSV formula protection | Passed |
| Forged provenance, noncausal memory, out-of-cohort attempts and immutable-row guards | Passed |

PostgreSQL integration used isolated PostgreSQL 16 service containers and synthetic data. JavaScript tests used the actual code embedded in the n8n workflow; this is not a claim that the workflow was executed inside the user's live n8n instance.

For current checks run the relevant local tests in `n8n/tests/`. The integration test requires a disposable PostgreSQL instance.

## Deployment remains a separate operation

No live Azure infrastructure, live PostgreSQL data, n8n workflow, WAF policy, API credential or analyst label was modified by this development work. No workflow was activated or published. Live database migration state and live n8n state remain unverified.

Follow [the deployment guide](wf07-evaluation.md):

1. Run local tests and `ValidateEvaluation`.
2. Run `tools/wf07-database.ps1 -Action Inspect`.
3. Preview and apply only missing release migrations with `Migrate -WhatIf`, then `Migrate`.
4. Require database `Ready = True` with versions 001-010 present.
5. Inspect, preview, synchronize and read back WF-07 with the n8n API helper.
6. Require `MatchesRepository = True` and `Active = False`.
7. Perform a manual n8n smoke test on a valid completed baseline/treatment pair with independent scoring labels.

Do not execute the disposable-database integration test or SQL fixtures against the live thesis database. Only the explicitly documented migration helper belongs in the live deployment sequence.
