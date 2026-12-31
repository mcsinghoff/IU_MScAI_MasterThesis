# RQ2 local review frontend

`Show-RQ2Review-Table.ps1` recreates the local browser table used to review the 486 frozen RQ2 cases. PowerShell reads the existing recommendations, request evidence, and recorded reviews in a read-only database transaction, then writes a self-contained HTML page and full JSON snapshot. An existing snapshot can also regenerate the page offline. The page stores new review drafts in the browser and exports them; it does not import reviews or change a WAF policy.

See [the reproduction guide](../../docs/reproduce-review-frontends.md) for PowerShell commands, prerequisites, and the difference between historical and final review state. `export-rq2-review-table.sql` is an exact standalone copy of the script's embedded query. Retain generated HTML, research JSON, and review exports privately outside Git.

The server name defaults to `db.example.invalid`. Pass `-ServerFqdn` when reading from an authorized database.
