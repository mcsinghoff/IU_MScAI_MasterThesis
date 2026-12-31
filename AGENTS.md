# Codex / coding-agent repository instructions

Before changing this repository, read and obey `CLAUDE.md`. Despite the historical filename, `CLAUDE.md` remains the canonical engineering and research-artifact instruction file for this project until it is deliberately renamed.

Additional durable rules:
- Preserve experimental reproducibility over convenience.
- Never version-control credential secrets or live n8n credential IDs.
- Every SQL query executed by an application workflow must have a synchronized standalone copy under `infra/database/queries/`.
- Run the repository's prompt, SQL, schema, workflow, and logic checks relevant to the files you change.
- Do not deploy, publish, activate, or modify live infrastructure unless the user explicitly requests that step.
