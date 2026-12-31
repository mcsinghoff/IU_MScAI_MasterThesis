# n8n WAF Triage Agent Architecture

## Purpose

This document freezes the implementation architecture for the thesis artifact before the n8n workflows are built. The primary research variable is persistent analyst-validated memory.

## Architectural principles

1. The same runtime model, prompt version, predefined context, normalization logic, and evaluation procedure are used in both experimental conditions.
2. `MEMORY_ENABLED` is the primary treatment switch.
3. The agent's initial triage result is persisted and scored before any analyst feedback is accepted.
4. Analyst feedback never overwrites the initial model prediction.
5. Only analyst-validated information may become persistent memory.
6. Static organization/application/listener knowledge remains human-editable and versioned in Git; PostgreSQL stores a runtime/versioned representation.
7. Deterministic retrieval is preferred over LLM-based retrieval. Embeddings/vector search are optional later extensions, not a version-1 dependency.
8. PostgreSQL is the authoritative store for events, triage results, validations, persistent memory, retrieval provenance, and experiment runs.
9. Use synthetic data for development. Keep operational data outside version control.
10. One primary OpenAI inference call per WAF event is the target. Extra LLM calls are not part of the normal triage path unless explicitly justified and logged.

## Runtime components

```text
Raw Log Analytics CSV / later API source
                 |
                 v
        deterministic import
                 |
                 v
       NormalizedWafEvent JSON
                 |
                 +---------------------------+
                 |                           |
                 v                           v
       static context lookup          exact CRS lookup
                 |                           |
                 +------------+--------------+
                              |
                       MEMORY_ENABLED?
                         /         \
                       no           yes
                       |             |
                       |      deterministic memory
                       |      filtering/ranking
                       |             |
                       +------+------+
                              |
                              v
                      compact context packet
                              |
                              v
                         OpenAI model
                              |
                              v
                    structured TriageResult
                              |
                              v
                       persist initial result
                              |
                              v
                       analyst review path
                              |
                              v
                    analyst_validation table
                              |
                              v
                 optional validated memory item
```

## Static versus dynamic knowledge

### Static knowledge

Authoritative source: Git repository under `knowledge/`.

Examples:
- organization context;
- application purpose and expected behavior;
- listener/hostname mapping;
- known existing exclusions;
- approved architectural facts.

Static knowledge is ingested only when its source changes. A content hash and source revision are recorded in PostgreSQL. The triage workflow retrieves the already-prepared runtime representation; it does not ask the LLM to reread all Markdown files for every event.

### Dynamic knowledge

Authoritative source: PostgreSQL `waf_triage` database.

Examples:
- imported WAF events;
- model predictions;
- analyst validations;
- reusable analyst-validated memories;
- experiment configuration;
- memory retrieval provenance.

## Retrieval strategy

Version 1 uses deterministic retrieval:

1. resolve application/listener from normalized identifiers and mappings;
2. retrieve active static context for the resolved scope;
3. retrieve CRS metadata by exact `rule_id` when available;
4. when `MEMORY_ENABLED=true`, filter active memory by application/listener/rule/endpoint/match-variable metadata;
5. rank exact matches before broader structured matches;
6. return only the small relevant subset to the model.

Vector/embedding retrieval may be added later as a fallback if deterministic matching proves insufficient. If introduced, it must be versioned and logged because it becomes part of the experimental artifact.

## Experiment configuration

Each experiment run must persist at least:

```json
{
  "memoryEnabled": false,
  "contextMode": "full",
  "modelProvider": "OpenAI",
  "modelName": "<frozen model id>",
  "promptVersion": "<version>",
  "temperature": 0
}
```

For RQ1, static application/organization context remains identical in both treatment conditions. Only persistent-memory retrieval changes.

## Security boundaries

- OpenAI receives only the minimum necessary normalized/anonymized event data and relevant context.
- Secrets never enter prompts, workflow JSON, source control, or research datasets.
- n8n credentials are stored in n8n's credential store / Azure secrets infrastructure.
- PostgreSQL access uses TLS and dedicated credentials.
- The `waf_triage_agent` database user is separate from n8n's own database state.
- Exclusion recommendations are advisory; no workflow automatically deploys a WAF exclusion.

## Later portability

The artifact is implemented in n8n first. Data contracts, prompts, database schema, and evaluation logic should remain platform-neutral enough to port the runtime to Microsoft Foundry later without changing the research semantics.
