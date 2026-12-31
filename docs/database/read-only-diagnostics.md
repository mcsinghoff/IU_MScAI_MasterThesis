# Read-only PostgreSQL diagnostics

Use [the local runner](../../tools/run-db-diagnostics.sh) only with a database you are authorized to inspect. The archived results can be analyzed without connecting to a database.

## Setup

Use Bash, Python 3 and the PostgreSQL client. Follow the [reader role setup](../../infra/database/security/readonly-diagnostics/README.md) on an isolated research instance. Set `PGHOST` and supply `PGPASSWORD` from your local secret manager for the session. The runner defaults to `waf_triage` on port 5432, requires `thesis_ai_reader` and enables read-only transactions.

## Checks

From the repository root, validate the query allowlist offline first.

```bash
node infra/database/diagnostics/test-readonly-diagnostics.mjs
```

With a configured database, select a [predefined diagnostic](../../infra/database/diagnostics/README.md). The optional arguments are a record ID, a row limit between 1 and 100 and a private output directory.

```bash
bash tools/run-db-diagnostics.sh summary '' 25 .local/diagnostics
```

The runner writes results and metadata to disk. Keep them private and remove them when finished. No automatic deletion is configured.
