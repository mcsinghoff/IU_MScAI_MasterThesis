# Read-only diagnostics database role

These scripts create the least-privilege PostgreSQL login used by the local diagnostics runner.

## Execution order

1. Connect to database `waf_triage` as the Azure PostgreSQL server administrator and run `01-create-login-role.sql`.
2. In the same administrator `psql` session, run `\password thesis_ai_reader` and enter a generated password interactively. Never place that password in Git, command history, workflow YAML, or a chat message.
3. Connect to `waf_triage` as `waf_triage_agent`, the owner of the thesis tables, and run `02-grant-select.sql`.
4. Connect as `thesis_ai_reader` and run `03-verify-reader.sql`.

The expected verification state is:

- `transaction_read_only = on`;
- SELECT is available on the explicit thesis-table allowlist;
- effective write privilege count is zero;
- SELECT on `review_queue_session` is false.

The grants are deliberately explicit. When a later schema migration adds a table that diagnostics must read, add it to `02-grant-select.sql`, review the change, and rerun that script as the table owner.
