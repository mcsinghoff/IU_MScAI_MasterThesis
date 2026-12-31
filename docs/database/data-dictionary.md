# WAF Triage PostgreSQL Data Dictionary

## Purpose

This document describes **which data is stored in which PostgreSQL table** for the WAF triage thesis artifact. It is intended as a practical lookup guide for development, debugging, experiment execution, analyst review, and thesis evaluation.

The authoritative schema is defined by database migrations `001` through `011` under `infra/database/migrations/`. This document summarizes the resulting schema; it does not replace the migrations.

## Quick lookup

| Question | Table(s) to inspect |
|---|---|
| What is WAF event `136` or `137`? | `waf_event` |
| Which events belong to an experiment run and in what order? | `experiment_run_event` |
| What configuration/model/memory switch belongs to a run? | `experiment_run` |
| How was the run created, and which baseline/memory-source run was requested? | `experiment_run_request` |
| Was the run baseline, online-adaptive, or frozen-memory? | `experiment_run_memory_definition` |
| Which baseline run was actually cloned for a treatment? | `experiment_run_batch_definition` |
| What did the LLM classify for an event/run? | `triage_result` |
| Which context versions were used by a triage result? | `triage_context_usage` |
| Which memories were retrieved for a triage result? | `memory_retrieval` + `memory_item` |
| What analyst feedback exists? | `analyst_validation` with `validation_purpose = 'FEEDBACK'` |
| What independent ground truth exists? | `analyst_validation` with `validation_purpose = 'GROUND_TRUTH'` or `ADJUDICATION` |
| What reusable analyst knowledge became memory? | `memory_item` |
| What exact static context was frozen for a run? | `experiment_run_context` + `context_version` |
| What exact frozen-memory snapshot was used? | `experiment_run_memory_snapshot` + `memory_item` |
| What did WF-07 persist as the final evaluation? | `experiment_evaluation` + `experiment_evaluation_event` |
| Which schema migrations are installed? | `schema_migration` |

## Workflow-to-table map

| Workflow | Primary tables read/written |
|---|---|
| WF-01 Import | `waf_event` |
| WF-02 Triage One Event | `waf_event`, `experiment_run`, `context_version`, `crs_rule`, `memory_item`; writes `triage_result`, `triage_context_usage`, `memory_retrieval` |
| WF-03 Analyst Review | `triage_result`, `waf_event`; writes `analyst_validation`; uses `review_queue_session` |
| WF-04 Validated Memory | reads `analyst_validation`, `triage_result`, `waf_event`, `crs_rule`; writes/version-controls `memory_item` |
| WF-05 Static Context | `context_version` |
| WF-06 Experiment Run Manager | creates/resolves `experiment_run`; writes/reads `experiment_run_request`; delegates execution to WF-06 Experiment Batch |
| WF-06 Experiment Batch | `experiment_run`, `experiment_run_event`, `experiment_run_context`, `experiment_run_batch_definition`, `experiment_run_batch_lease`, `experiment_run_memory_definition`, `experiment_run_memory_snapshot`, `experiment_run_cohort_selection`; dispatches WF-02 |
| WF-07 Evaluation | reads experiment, prediction, validation and provenance tables; writes immutable `experiment_evaluation` and `experiment_evaluation_event` |

---

# Core WAF and triage tables

## `waf_event`

**Purpose:** One normalized WAF log event imported into the research database.

**Typical contents:**

- `event_id` — internal database ID used throughout the workflows, e.g. `136` or `137`.
- `source_event_id` — source-system identifier if available.
- `event_time` — original WAF event timestamp.
- `application_key`, `listener_key`, `hostname`, `environment` — application/listener scope.
- `waf_mode` — `DETECTION` or `PREVENTION` when known.
- `rule_id`, `rule_group`, `message`, `action` — WAF/CRS detection information.
- `request_method`, `request_uri` — request metadata.
- `match_variable`, `match_value` — field/value associated with the WAF match.
- `client_id_pseudonym` — anonymized/pseudonymized client identifier.
- `content_hash` — deterministic content grouping/deduplication field.
- `normalized_event` — normalized JSON representation used by the agent.
- `raw_event` — imported raw event JSON retained inside the thesis database.
- `imported_at` — import timestamp.

**Important:** `event_id` is the ID to use when you want to inspect a specific WAF event. It is different from `experiment_run_id` and `triage_result_id`.

## `crs_rule`

**Purpose:** Local metadata about OWASP CRS rules.

**Typical contents:**

- `rule_id`
- `rule_name`
- `rule_family`
- `attack_category`
- `paranoia_level`
- `source_version`
- `metadata`

WF-02 uses this table to enrich a WAF event with CRS-specific context.

## `triage_result`

**Purpose:** Immutable model decision for one event in one experiment run.

**Typical contents:**

- `triage_result_id` — unique prediction ID.
- `experiment_run_id` — experiment condition/run that produced the prediction.
- `event_id` — WAF event that was classified.
- `attempt_number` — attempt number; WF-06/WF-07 normally use immutable attempt `1`.
- `memory_enabled` — whether memory was enabled for the run.
- `classification` — `TRUE_POSITIVE`, `FALSE_POSITIVE`, or `NEEDS_MANUAL_REVIEW`.
- `confidence`, `rationale`, `evidence`, `recommended_action`.
- model/provider/version/prompt fields.
- `input_tokens`, `output_tokens`, `latency_ms`.
- `response_metadata`.
- `created_at`.

To answer **“What did the AI decide for event X in run Y?”**, start here.

## `triage_context_usage`

**Purpose:** Provenance bridge showing exactly which static context versions a triage result used.

**Key fields:**

- `triage_result_id`
- `context_version_id`
- `usage_role` — `ORGANIZATION`, `APPLICATION`, or `LISTENER`.

## `memory_retrieval`

**Purpose:** Provenance bridge showing which memory items were actually retrieved for a specific triage result.

**Key fields:**

- `triage_result_id`
- `memory_id`
- `retrieval_rank`
- `retrieval_method` — `EXACT`, `STRUCTURED`, or `VECTOR`.
- `similarity_score`
- `retrieved_at`

A memory existing in `memory_item` does **not** prove it influenced a prediction. A corresponding `memory_retrieval` row is the evidence that it was retrieved.

---

# Analyst validation and memory tables

## `analyst_validation`

**Purpose:** Human labels associated with WAF events and, when applicable, specific triage results.

**Key fields:**

- `analyst_validation_id`
- `event_id`
- `triage_result_id`
- `analyst_key`
- `validation_purpose`
- `classification`
- `comment`
- `reusable_knowledge`
- `validated_at`

**`validation_purpose` meanings:**

- `FEEDBACK` — feedback to the adaptive agent. May become reusable memory.
- `GROUND_TRUTH` — independent label used for scientific scoring.
- `ADJUDICATION` — resolving/final label that takes precedence during evaluation.

**Important:** WF-07 never silently treats `FEEDBACK` as ground truth. Ground truth must come from `GROUND_TRUTH` or `ADJUDICATION`.

## `memory_item`

**Purpose:** Versioned, analyst-validated reusable knowledge available to the agent.

**Typical contents:**

- `memory_id`
- application/listener/rule scoping fields.
- `endpoint_pattern`, `match_variable_pattern`.
- `fact` — reusable analyst statement.
- `structured_memory` — deterministic structured representation and provenance.
- `status` — `VALIDATED`, `SUPERSEDED`, or `REVOKED`.
- `version`
- `source_validation_id`
- `supersedes_memory_id`
- `created_at`, `retired_at`

The lifecycle preserves history rather than overwriting an old memory version.

## `review_queue_session`

**Purpose:** Short-lived WF-03 review-session state.

**Typical contents:**

- `review_session_token`
- `analyst_key`
- `validation_purpose`
- `created_at`, `expires_at`, `last_used_at`

This is **operational/session data**, not research evidence. Session tokens are deliberately excluded from the read-only diagnostics role.

---

# Static context tables

## `context_version`

**Purpose:** Versioned organization/application/listener context supplied to the agent.

**Typical contents:**

- `context_version_id`
- `scope_type` — `ORGANIZATION`, `APPLICATION`, or `LISTENER`.
- `scope_key`
- `version`
- `source_path`, `source_commit`
- `content_hash`
- `content_markdown`
- `runtime_context`
- `is_active`
- `created_at`

WF-05 creates context versions. WF-06 freezes the exact version IDs used by an experiment.

---

# Experiment-control tables (WF-06)

## `experiment_run`

**Purpose:** Defines one experimental condition/run.

**Typical contents:**

- `experiment_run_id`
- `run_name`
- `memory_enabled`
- `model_provider`, `model_name`, `model_version`
- `prompt_version`
- `configuration`
- `status` — `PLANNED`, `RUNNING`, `COMPLETED`, or `FAILED`.
- `started_at`, `completed_at`, `created_at`

An `experiment_run_id` is **not an event ID**. WF-07 compares two experiment runs, not two WAF events.

## `experiment_run_request`

**Purpose:** Run-creation provenance for the n8n Experiment Run Manager introduced by migration 011.

**Key fields:**

- `experiment_run_id` — the created run.
- `create_action` — `CREATE_BASELINE`, `CREATE_ONLINE_ADAPTIVE`, or `CREATE_FROZEN_TREATMENT`.
- `source_experiment_run_id` — requested baseline/source run for a cloned treatment, when applicable.
- `memory_source_experiment_run_id` — requested online-adaptive source run for frozen prior-period memory, when applicable.
- `created_at`.

The table preserves **creation intent** separately from the later frozen execution evidence. `experiment_run_batch_definition` remains authoritative for the cohort actually cloned, and `experiment_run_memory_definition` remains authoritative for the memory protocol/snapshot actually materialized.

The run manager also uses this provenance to make create retries idempotent: reusing a `run_name` is allowed only when the existing run has the same condition and the same recorded creation intent. Legacy or conflicting names are rejected rather than guessed.

## `experiment_run_event`

**Purpose:** Immutable membership and chronological order of WAF events in one WF-06 run.

**Key fields:**

- `experiment_run_id`
- `event_id`
- `sequence_number`
- `selected_at`

This is the table to inspect when asking **“Which events are in run 8, and which one is sequence 1 vs sequence 2?”**

## `experiment_run_context`

**Purpose:** Immutable context snapshot for a run.

**Key fields:**

- `experiment_run_id`
- `usage_role`
- `scope_key`
- `context_version_id`
- `selected_at`

This ensures baseline and treatment can be compared using the same static context.

## `experiment_run_batch_definition`

**Purpose:** Frozen WF-06 cohort/context/condition fingerprints and clone lineage.

**Key fields:**

- `experiment_run_id`
- `source_experiment_run_id` — baseline/source run when a cohort is cloned.
- `cohort_fingerprint`
- `context_fingerprint`
- `condition_fingerprint`
- `created_at`

For a paired experiment, this is where the treatment→baseline clone relationship is recorded.

## `experiment_run_batch_lease`

**Purpose:** Temporary concurrency lock for WF-06 execution.

**Key fields:**

- `experiment_run_id`
- `lease_token`
- `acquired_at`
- `expires_at`

This is operational state. A lease prevents two WF-06 executions from processing the same run concurrently.

## `experiment_run_memory_definition`

**Purpose:** Explicit memory protocol and frozen-memory provenance for a run.

**Key fields:**

- `experiment_run_id`
- `memory_protocol` — `NONE`, `ONLINE_ADAPTIVE`, or `FROZEN_PRIOR_PERIOD`.
- `memory_source_experiment_run_id` — prior-period adaptation run for frozen-memory treatment.
- `source_max_event_time`
- `memory_snapshot_fingerprint`
- `memory_snapshot_count`
- `created_at`

Use this table to verify what memory protocol **actually ran**, rather than inferring it only from `experiment_run.memory_enabled`.

## `experiment_run_memory_snapshot`

**Purpose:** Exact immutable set of memory versions available to a `FROZEN_PRIOR_PERIOD` treatment.

**Key fields:**

- `experiment_run_id`
- `memory_id`
- `memory_version`
- `source_validation_id`
- `selected_at`

This is not used as the mutable online-memory list for `ONLINE_ADAPTIVE`; it is specifically the frozen snapshot for temporal-holdout experiments.

## `experiment_run_cohort_selection`

**Purpose:** Records how an experiment cohort was selected.

**Typical contents:**

- `experiment_run_id`
- `selection_method` — `EXPLICIT_IDS`, `DATE_RANGE`, or `CLONED`.
- `event_from`, `event_until`
- `application_keys`, `listener_keys`
- `selected_count`
- `created_at`

This provides reproducible cohort-selection provenance beyond the final event membership stored in `experiment_run_event`.

---

# Evaluation tables (WF-07)

## `experiment_evaluation`

**Purpose:** Immutable top-level WF-07 evaluation snapshot.

**Typical contents:**

- `evaluation_id`
- `evaluation_name`
- `baseline_experiment_run_id`
- `treatment_experiment_run_id`
- `protocol` — `TEMPORAL_HOLDOUT_FROZEN_MEMORY` for new evaluations (historical records are retained).
- metric algorithm version and ground-truth policy.
- bootstrap settings and seed.
- dataset/input fingerprints.
- source revision.
- `parameters`, `metrics`, `paired_comparison`, `strata`, `operational`, `ground_truth_summary` JSON.
- `evaluated_event_count`
- `created_at`

Rows are intentionally immutable. A changed evaluation creates a new snapshot rather than updating the previous one.

## `experiment_evaluation_event`

**Purpose:** Immutable event-level paired evidence stored for one WF-07 evaluation.

**Typical contents:**

- `evaluation_id`
- `event_id`, `sequence_number`, `event_time`
- application/listener/rule grouping fields.
- `ground_truth_label`, source, validation IDs, votes and counts.
- baseline prediction/result ID/tokens/latency/memory IDs.
- treatment prediction/result ID/tokens/latency/memory IDs.
- treatment memory-source provenance.
- correctness flags and duplicate/generalization evidence.

This is the best table for later thesis analysis when you need the exact paired record behind an aggregate WF-07 metric.

---

# Schema administration

## `schema_migration`

**Purpose:** Records which numbered thesis database migrations have been applied.

**Key fields:**

- `version`
- `description`
- `applied_at`

A current WF-07 release requires migrations `001` through `010`. The n8n WF-06 Experiment Run Manager additionally requires migration `011`.

---

# Practical lookup queries

## Inspect one WAF event

```sql
SELECT *
FROM public.waf_event
WHERE event_id = 136;
```

## Show exact event order for an experiment run

```sql
SELECT
    ere.sequence_number,
    ere.event_id,
    we.event_time,
    we.rule_id,
    we.request_uri
FROM public.experiment_run_event ere
JOIN public.waf_event we ON we.event_id = ere.event_id
WHERE ere.experiment_run_id = 8
ORDER BY ere.sequence_number;
```

## Show predictions for one run

```sql
SELECT
    tr.triage_result_id,
    tr.experiment_run_id,
    tr.event_id,
    tr.classification,
    tr.confidence,
    tr.created_at
FROM public.triage_result tr
WHERE tr.experiment_run_id = 8
ORDER BY tr.created_at;
```

## Show analyst feedback and independent ground truth for events

```sql
SELECT
    av.analyst_validation_id,
    av.event_id,
    av.triage_result_id,
    av.validation_purpose,
    av.classification,
    av.reusable_knowledge,
    av.comment,
    av.validated_at
FROM public.analyst_validation av
WHERE av.event_id IN (136, 137)
ORDER BY av.event_id, av.validated_at;
```

## Show memory actually used by treatment predictions

```sql
SELECT
    tr.event_id,
    tr.triage_result_id,
    mr.retrieval_rank,
    mi.memory_id,
    mi.version,
    mi.fact,
    mi.source_validation_id
FROM public.triage_result tr
JOIN public.memory_retrieval mr ON mr.triage_result_id = tr.triage_result_id
JOIN public.memory_item mi ON mi.memory_id = mr.memory_id
WHERE tr.experiment_run_id = 8
ORDER BY tr.event_id, mr.retrieval_rank;
```

## Show run-creation provenance

```sql
SELECT
    er.experiment_run_id,
    er.run_name,
    request.create_action,
    request.source_experiment_run_id,
    request.memory_source_experiment_run_id,
    request.created_at
FROM public.experiment_run er
LEFT JOIN public.experiment_run_request request
    ON request.experiment_run_id = er.experiment_run_id
ORDER BY er.experiment_run_id;
```

## Show experiment protocol and clone lineage

```sql
SELECT
    er.experiment_run_id,
    er.run_name,
    er.memory_enabled,
    er.status,
    md.memory_protocol,
    bd.source_experiment_run_id,
    cs.selection_method
FROM public.experiment_run er
LEFT JOIN public.experiment_run_memory_definition md
    ON md.experiment_run_id = er.experiment_run_id
LEFT JOIN public.experiment_run_batch_definition bd
    ON bd.experiment_run_id = er.experiment_run_id
LEFT JOIN public.experiment_run_cohort_selection cs
    ON cs.experiment_run_id = er.experiment_run_id
ORDER BY er.experiment_run_id;
```

## Show stored WF-07 evaluations

```sql
SELECT
    evaluation_id,
    evaluation_name,
    baseline_experiment_run_id,
    treatment_experiment_run_id,
    protocol,
    evaluated_event_count,
    metric_algorithm_version,
    created_at
FROM public.experiment_evaluation
ORDER BY evaluation_id DESC;
```

---

## Data handling note

The database contains research evidence and potentially sensitive/pseudonymous operational data. In particular, `waf_event.raw_event`, analyst comments, context Markdown, memory facts, application/listener identifiers, and analyst identifiers should not be treated as automatically public. Use the controlled read-only diagnostics bridge in `docs/database/read-only-diagnostics.md` when inspecting database state through GitHub/ChatGPT.
