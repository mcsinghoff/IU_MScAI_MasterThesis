# n8n Workflow Specification

## Scope

This document defines the n8n workflow responsibilities before implementation. It is an implementation contract, not generated workflow JSON.

## WF-00 - Operational Health Check

Purpose: verify the n8n-to-PostgreSQL path before research workflows are implemented.

This workflow is operational preflight only and is not part of the thesis experiment or evaluation dataset.

Trigger:
- manual execution only.

Steps:
1. use the existing `Postgres - WAF Triage` credential;
2. execute one read-only SQL query against `waf_triage`;
3. report the current database/user/server version;
4. report the latest `schema_migration` version;
5. verify that the core research tables exist;
6. perform no inserts, updates, deletes, model calls, or customer-data access.

Source-controlled definition:
- `n8n/workflows/00-waf-triage-health-check.json`

Deployment rule:
- the repository wrapper may create/update this exact workflow through the public n8n API;
- the wrapper must resolve the existing Postgres credential by metadata only and must never retrieve credential secrets from n8n;
- the workflow remains unpublished/inactive and is run manually.

## WF-01 - Import WAF Events

Purpose: ingest research data without involving an LLM.

Initial trigger:
- manual execution with CSV input during development;
- later optional Log Analytics/API ingestion.

Steps:
1. receive CSV/file input;
2. parse CSV robustly, including delimiter/quoting/escaped characters;
3. map source columns into `NormalizedWafEvent`;
4. anonymize/remove fields not required for the research before any model call;
5. calculate stable content hash for duplicate/campaign analysis;
6. insert/upsert into `waf_event`;
7. return import counts and rejected-row diagnostics.

The WF-01 task describes the CSV mapping for Log Analytics and canonical fixtures.

## WF-02 - Triage One Event

Purpose: produce and persist the initial model decision used for evaluation.

Inputs:
- `event_id` or one `NormalizedWafEvent`;
- `experiment_run_id`;
- run configuration including `MEMORY_ENABLED`.

Steps:
1. load normalized event;
2. resolve relevant organization/application/listener context deterministically;
3. load exact CRS rule metadata when `rule_id` exists;
4. if `MEMORY_ENABLED=false`, bypass memory retrieval entirely;
5. if `MEMORY_ENABLED=true`, retrieve a bounded set of active analyst-validated memories using deterministic structured filters/ranking;
6. build one compact context packet;
7. call the configured OpenAI model once;
8. require output matching `triage-result.schema.json`;
9. validate the result before persistence;
10. persist `triage_result` including model ID/version, prompt version, token usage, latency, and the effective `memory_enabled` value;
11. persist which static-context versions and memories were supplied;
12. return the immutable initial triage result for analyst review.

Important: no analyst feedback is accepted before step 10 completes.

## WF-03 - Analyst Review

Purpose: collect human validation efficiently without modifying the initial model result.

WF-03 has two UI surfaces that share the same append-only `analyst_validation` model:

- `03-analyst-review.json`: single-result development harness used to inspect one known `triage_result_id` while implementing and debugging the review path;
- `03-review-queue.json`: analyst-facing fast review queue used to process many pending results with filtering, sorting, pagination, and one-click classifications.

The fast review queue must support at least:
- pending/reviewed/all status filtering;
- rule-ID prefix filtering;
- application filtering;
- event-time sorting;
- one-click True Positive, False Positive, or Needs Manual Review decisions;
- optional comment entry only when needed;
- pagination/bounded result sets.

### Feedback / operations mode

For `validation_purpose=FEEDBACK`, display at least:
- event/case ID;
- AI classification;
- confidence if used;
- CRS rule and message;
- relevant URI/match variable;
- concise rationale/evidence;
- recommended action/exclusion when present.

Feedback mode may sort/filter by AI classification and confidence. An analyst comment may be explicitly marked as reusable knowledge for later WF-04 processing.

### Ground-truth and adjudication modes

For `GROUND_TRUTH` and `ADJUDICATION`, the queue is blinded by default to avoid anchoring the expert on the model answer.

The server-side data query must suppress before rendering:
- AI classification;
- AI confidence;
- AI rationale/evidence;
- recommended action;
- model response metadata that can reveal the decision.

AI-label filtering and confidence-based sorting are unavailable in blinded modes. Reusable-memory capture is also unavailable because evaluation labels must remain separate from the memory-treatment mechanism.

### Persistence

Analyst actions:
- Confirm True Positive;
- Confirm False Positive;
- Needs Manual Review / Indeterminate;
- optional comment.

Steps:
1. accept a structured analyst decision;
2. write a new `analyst_validation` row;
3. never update the original `triage_result.classification`;
4. reject or resolve duplicate `(triage_result_id, analyst_key, validation_purpose)` submissions idempotently;
5. only in FEEDBACK mode, if an analyst explicitly marks a comment as reusable knowledge, pass the resulting validation to WF-04 as a memory candidate;
6. otherwise finish.

WF-03 itself remains LLM-free.

## WF-04 - Create Validated Memory

Purpose: convert analyst-validated feedback into small reusable organizational knowledge.

Version-1 rule: do not save full chat history as persistent research memory.

Steps:
1. receive `analyst_validation_id`;
2. load source event, initial triage result, and analyst validation;
3. determine whether the validation contains a reusable fact rather than a one-off label;
4. normalize it into structured fields such as application, listener, rule, endpoint pattern, match-variable pattern, and concise fact;
5. persist one `memory_item` with source provenance;
6. set `status=VALIDATED` only for analyst-validated information;
7. support later `SUPERSEDED` and `REVOKED` states.

If an LLM is used to condense free-form analyst comments, that is a separate post-feedback call and must not affect the already-scored prediction. Its model/configuration must be logged.

## WF-05 - Ingest Static Context

Purpose: create runtime context from Git-maintained knowledge without repeated LLM processing.

Trigger:
- manual during development;
- later optionally Git-triggered or scheduled.

Steps:
1. read organization/application/listener source documents and mapping files;
2. calculate a content hash;
3. compare with current active `context_version`;
4. if unchanged, do nothing;
5. if changed, create a new version and deactivate the previous active version for the same scope;
6. store both source text and a deterministic structured/runtime representation where possible.

No embedding generation is required in version 1.

## WF-06 - Run Experiment Batch

Purpose: execute a reproducible chronological experiment over a selected subset.

Inputs:
- absolute start/end timestamps or relative time window;
- experiment condition/configuration;
- optional application/listener filters.

Steps:
1. create `experiment_run` row with frozen configuration;
2. select events in chronological order;
3. call WF-02 for each event;
4. for memory-enabled longitudinal runs, expose only memories that would have existed before the current event under the defined analyst-feedback protocol;
5. record failures without silently skipping cases;
6. complete experiment run with status and timestamps.

Batch execution must support development subsets to control model cost.

## WF-07 - Evaluation / Export

Purpose: produce research-ready outputs from PostgreSQL, not from n8n execution history.

Outputs should support:
- confusion matrix;
- macro-F1;
- malicious-event precision/recall;
- false-negative rate;
- manual-review rate;
- analyst corrections per 100 events;
- recurring corrected-pattern performance;
- per-month secondary analysis;
- token use, latency, and optional model-cost calculation;
- per-application/listener summaries;
- exclusion-recommendation review where enabled.

## Operational rules

- Workflows should be small and composable; use Execute Sub-workflow rather than one giant canvas.
- PostgreSQL is authoritative; n8n execution history is debugging/operations data only.
- Any failure to validate model JSON must be persisted or surfaced explicitly; never coerce an invalid answer into a label silently.
- No workflow automatically changes Azure WAF policy or deploys exclusions.
- Test workflows use synthetic data.
