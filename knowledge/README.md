# Static Knowledge for the WAF Triage Agent

This directory contains human-maintained, version-controlled context used by the thesis agent.

Git is the authoritative source for static knowledge. PostgreSQL stores versioned runtime copies so an experimental result can record exactly which context version was supplied to the model.

## Structure

```text
knowledge/
├── organization/
│   └── organization-context.md
├── applications/
│   └── _template.md
├── listeners/
│   └── _template.md
└── context-map.example.json
```

## Rules

- Do not store passwords, API keys, session tokens, private keys, or other secrets here.
- Do not copy unnecessary customer data or raw production requests into context documents.
- Use stable pseudonyms where organizational or application identifiers must be anonymized.
- Keep statements factual and reviewable. Avoid speculative statements that could bias the agent.
- Changes that affect an experiment should be committed before the experiment starts so the Git commit can be recorded with the runtime context version.
- Analyst-learned facts do not belong in these Markdown files during an experiment. They are dynamic validated memories and are stored in PostgreSQL.

## Runtime ingestion

The context-ingestion workflow will:

1. read the relevant Markdown file;
2. calculate a content hash;
3. compare it with the active PostgreSQL context version;
4. do nothing when the content is unchanged;
5. create a new `context_version` record when the file changed;
6. deactivate the previous runtime version for that scope.

No LLM call is required for this versioning process.
