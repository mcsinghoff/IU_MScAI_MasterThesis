# Database Query Copies

This directory contains standalone SQL sources used by n8n workflow PostgreSQL nodes.

The files keep database behavior reviewable and version-controlled independently from exported or generated n8n workflow JSON.

## WF-00

- `wf00/health-check.sql`

## WF-01

- `wf01/upsert-check-waf-event.sql`

## WF-02

- `wf02/load-event-run-duplicate.sql`
- `wf02/load-static-context-crs.sql`
- `wf02/retrieve-validated-memories.sql`
- `wf02/insert-triage-result-provenance.sql`

## WF-03

Canonical workflow SQL:

- `wf03/load-review-context.sql`
- `wf03/insert-analyst-validation.sql`
- `wf03/load-review-queue.sql`
- `wf03/insert-queue-review.sql`

Accepted sandbox-safe Route-v2 runtime SQL loaded directly by `tools/prepare-review-queue-route-v2.ps1`:

- `wf03/load-review-queue-v2.sql` — loads queue rows and mints a random 30-minute `review_queue_session` UUID only after the Basic-Auth-protected GET request has supplied a valid analyst key.
- `wf03/insert-queue-review-v2.sql` — verifies that UUID is unexpired and scoped to the same analyst key and validation purpose before creating or updating an `analyst_validation` row.

The Route-v2 SQL requires `infra/database/migrations/003_review_queue_session.sql`.

The POST Webhook node intentionally uses `authentication = none` because n8n's sandboxed HTML cannot reliably propagate the GET page's Basic-Auth credentials to a separate POST webhook. The database session token is therefore the authoritative authentication gate for analyst writes; a request without a valid scoped token cannot reach a successful insert.

The generated `*.runtime.json` workflow is a local deployment artifact and remains excluded from Git. Its two SQL files are nevertheless covered by `verify-sync.ps1`, which verifies that the Route-v2 generator binds and reads those exact standalone files directly.

## WF-04

- `wf04/load-memory-candidate.sql` — loads one analyst validation plus its source event, immutable initial triage result, and CRS rule family for deterministic eligibility and normalization.
- `wf04/upsert-validated-memory.sql` — idempotently returns an unchanged active memory or supersedes it with a new validated version under an advisory lock.

## WF-05

- `wf05/upsert-context-version.sql` — processes the complete compiled static-context manifest in one advisory-lock-protected transaction. It reuses unchanged active hashes, creates monotonically increasing versions for changed scopes, deactivates the previous version, and deactivates active organization/application/listener scopes that no longer exist in the Git manifest.

The deployed WF-05 payload is compiled from reviewed files under `knowledge/` by `tools/prepare-static-context-workflow.ps1`. The hash covers normalized Markdown plus deterministic runtime metadata so mapping changes create a new context version even when the Markdown text itself is unchanged. Removing a context document from the committed manifest therefore removes it from future active runtime context without deleting its historical `context_version` rows.

## Synchronization

`verify-sync.ps1` checks SQL embedded in committed workflows byte-for-byte after line-ending/trailing-newline normalization. It also verifies generator-managed SQL by confirming that the generator binds the exact standalone file and assigns its directly loaded content to the intended Postgres node. Any other `.sql` file is reported as an orphan.