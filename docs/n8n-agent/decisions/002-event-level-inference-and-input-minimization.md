# ADR-002: Event-level inference and upstream WAF input minimization

- **Status:** Accepted
- **Date:** 2026-08-31
- **Scope:** WF-01 ingestion, WF-02 model inference, and future WF-06 scheduling

## Context

The source Log Analytics export can contain many repeated Azure identifiers and operational columns that are not needed for WAF triage.

The thesis also needs to process thousands or tens of thousands of WAF events while preserving:

- one immutable initial prediction per event and experiment run;
- exact token, latency, model, context, and memory provenance;
- chronology-safe memory retrieval;
- deterministic retries and duplicate protection;
- independent scoring of each event.

## Decision 1: one event per model request

WF-02 remains an event-level inference workflow. One invocation accepts one `event_id` and one `experiment_run_id`, performs at most one OpenAI request, validates one structured result, and persists one attempt-1 `triage_result`.

WF-06 may schedule many WF-02 executions concurrently or asynchronously, but it must not concatenate unrelated WAF events into one model prompt.

### Why

Combining many events into one prompt would reduce repeated prompt text, but it would introduce material research and reliability risks:

- cross-event information leakage and anchoring;
- ambiguous mapping between outputs and source events;
- one malformed result invalidating a whole group;
- imprecise per-event token and latency accounting;
- difficult per-event retries and immutable duplicate protection;
- memory chronology becoming dependent on item order inside one prompt;
- context-window pressure and large structured outputs.

### Approved efficiency mechanisms

1. **Operational batching:** queue many independent one-event requests with bounded concurrency.
2. **OpenAI Batch API for offline runs:** submit independent Responses API requests as JSONL while retaining one request and one result per event. The API currently offers asynchronous completion within 24 hours at a 50% discount.
3. **Prompt caching:** preserve a stable prompt prefix so repeated system instructions can benefit from model-side caching where available.
4. **Future pattern reuse:** evaluate inference reuse for identical `content_hash` values only as a separately specified optimization. It changes the inference unit and must not be introduced silently into the primary experiment.
5. **Future transaction-case evaluation:** consider grouping all rule matches sharing one `transactionId_g` into one semantically coherent request case, but only through an explicit schema/evaluation redesign. A transaction can have several matches. Grouping them would change token attribution and per-rule scoring.

Official references:

- https://platform.openai.com/docs/api-reference/batch/object
- https://developers.openai.com/api/reference/resources/responses/methods/create

## Decision 2: minimize the export before n8n

Prefer the repository KQL query:

`tools/kql/Export-WafTriageEvents-Minimal.kql`

For already-exported anonymized CSVs, use:

`tools/Prepare-WafTriageCsv.ps1`

The stable retained field contract is:

`n8n/schemas/waf-log-analytics-minimal-fields.json`

The contract retains 17 fields used for deterministic identity, normalization, security evidence, application/listener derivation, and ruleset provenance. Tenant, subscription, resource, provider, instance, source-system, and duplicate Azure resource identifiers are removed before n8n ingestion.

## Expected effect

Selecting fewer fields limits transfer volume, CSV parsing and storage of `raw_event`. WF-02 already sends the normalized event and selected context, so a smaller export need not reduce the number of input tokens.

## Consequences

- The model-facing evidence remains unchanged.
- Input files are smaller and expose less irrelevant customer infrastructure metadata.
- WF-01 remains compatible because all fields it uses for source identity and normalization are retained.
- Stable columns are preferred over dropping optional columns differently in every batch.
- Anonymization remains a separate mandatory step; the projection script rejects apparent raw client IP addresses.
