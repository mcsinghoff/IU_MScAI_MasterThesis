# PostgreSQL diagnostic query allowlist

The [local runner](../../../tools/run-db-diagnostics.sh) uses a fixed list of read-only diagnostic queries in this directory.

The runner accepts only the following diagnostic inputs.

- one diagnostic name from a fixed choice list;
- an optional positive numeric record ID for provenance diagnostics;
- a bounded row limit from 1 to 100.

Each diagnostic returns one JSON document. The runner writes it to a private local directory.

## Query inventory

- `summary.sql`
- `latest-events.sql`
- `latest-triage.sql`
- `latest-validations.sql`
- `active-memories.sql`
- `active-context.sql`
- `context-history.sql`
- `experiment-runs.sql`
- `triage-provenance.sql`
- `memory-provenance.sql`

These are diagnostics, not n8n Postgres-node query sources, so they are intentionally separate from `infra/database/queries/` and its workflow synchronization checker.
