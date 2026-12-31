# WAF Triage Agent Architecture

## Purpose

This document records the current implementation architecture for the master-thesis artifact. It is intentionally implementation-oriented and may evolve as the empirical design is refined.

## Responsibility split

- ChatGPT supports architecture, infrastructure, schemas, code, testing, and evaluation development.
- Claude Code is intended only as the implementation agent that will construct the specified n8n workflows through the n8n API after the specification is mature.
- The runtime LLM used by the n8n WAF triage agent is an OpenAI model, not Claude.

## Data flow

```text
Log Analytics CSV
    |
    v
Deterministic CSV parsing and normalization
    |
    v
Normalized WAF event JSON
    |
    +--> exact application/listener context lookup
    |
    +--> exact CRS rule lookup by rule ID
    |
    +--> MEMORY_ENABLED ? validated-memory retrieval : no memory retrieval
    |
    v
Compact context packet
    |
    v
OpenAI triage call
    |
    v
Structured triage result
    |
    v
Persist initial result before analyst feedback
    |
    v
Analyst validation UI
    |
    v
Validation record
    |
    v
Validated reusable memory candidate
```

## Raw versus normalized data

The archived WF-07 exports preserve the outcomes of the synthetic evaluation. The small test fixtures demonstrate import behavior.

During ingestion, n8n converts each relevant record into the canonical normalized JSON structure defined in:

`n8n/schemas/normalized-waf-event.schema.json`

The PostgreSQL database may retain both a raw-record representation and the normalized representation for traceability. Only fields required for the research should be retained.

## Static knowledge

Static organization, application, and listener knowledge is maintained in Git as human-readable Markdown. Git is the authoritative source because it provides reviewable changes and version history.

A runtime copy is stored in PostgreSQL using versioned context records. Static context is ingested only when its source file changes. It is not repeatedly summarized by an LLM for every WAF event.

CRS rule information should be retrieved deterministically by rule ID whenever possible. Semantic retrieval is not required when a stable rule identifier already exists.

## Dynamic state

The separate `waf_triage` PostgreSQL database is authoritative for dynamic experiment state, including:

- imported and normalized WAF events;
- experiment runs;
- initial AI triage results;
- context versions actually supplied to each result;
- analyst validations;
- persistent analyst-validated memories;
- memory retrieval records.

The n8n application database remains separate on the same PostgreSQL Flexible Server.

## Memory design

Only analyst-validated information may become persistent organizational memory.

The initial retrieval strategy is deterministic and structured:

1. filter by application/listener where available;
2. match exact rule ID or rule family;
3. match endpoint and request variable patterns where available;
4. return only a small number of relevant validated memories.

Vector embeddings are not part of version 1. A later migration may add pgvector-based semantic retrieval if deterministic/structured matching proves insufficient.

The experimental switch is:

`MEMORY_ENABLED = false`

versus:

`MEMORY_ENABLED = true`

The OpenAI model, prompt version, static context, and all other experimental settings should remain constant when comparing these conditions.

## Triage result

The OpenAI response must conform to:

`n8n/schemas/triage-result.schema.json`

Primary classifications are:

- `TRUE_POSITIVE`
- `FALSE_POSITIVE`
- `NEEDS_MANUAL_REVIEW`

The initial AI result is persisted before analyst feedback is collected. Feedback may affect only future cases in the memory-enabled condition.

## Analyst validation

The analyst-facing workflow should support at least:

- Confirm True Positive
- Confirm False Positive
- Needs Manual Review / Unsure
- Optional analyst comment

Ground-truth labelling, ordinary feedback, and adjudication are stored as distinguishable validation purposes.

No proposed WAF exclusion may be applied automatically by the thesis artifact.

## PostgreSQL bootstrap

Azure Resource Manager/Bicep creates both databases on the same PostgreSQL Flexible Server:

- `n8n`
- `waf_triage`

The thesis database uses the dedicated PostgreSQL login `waf_triage_agent`, whose password is stored in Azure Key Vault.

Because PostgreSQL roles are SQL-level objects, the role and schema are initialized separately. The preferred Azure-native execution method is a manually triggered Azure Container Apps Job running in the existing Container Apps Environment so it has private network access to PostgreSQL. A dedicated VM should not be necessary.

The initial database migration is:

`infra/database/migrations/001_initial_schema.sql`

## Compute-minimization principles

1. Parse and normalize CSV with deterministic code, not an LLM.
2. Retrieve CRS information by rule ID.
3. Ingest static context only when it changes.
4. Cache/version static context in PostgreSQL.
5. Filter validated memory relationally before considering semantic retrieval.
6. Send only the minimum relevant context to OpenAI.
7. Prefer one primary LLM call per WAF triage case.
8. Record model, prompt, token usage, latency, context versions, and retrieved memories for reproducibility.
