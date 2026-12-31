# WF-06 — Reproducible Experiment Batch

## Purpose

WF-06 orchestrates repeatable execution of WF-02 over an immutable, ordered set of WAF events. It provides the experimental control plane for three explicit memory protocols: `NONE`, `ONLINE_ADAPTIVE`, and `FROZEN_PRIOR_PERIOD`, without changing the accepted WF-03 review queue.

WF-06 is deliberately LLM-free. All inference remains inside WF-02.

## Research invariants

1. **Immutable event cohort** — exact event IDs and deterministic sequence numbers are stored before dispatch.
2. **Chronological order** — supplied event IDs are ordered by `waf_event.event_time`, then by `event_id` as a stable tie-breaker.
3. **Frozen static context** — the exact organization, application, and listener `context_version_id` values are snapshotted for the run. Later WF-05 versions do not enter an in-progress experiment.
4. **Paired experimental controls** — a cloned run receives exactly the same event cohort and context snapshot. Model provider, model name/version, prompt version, and configuration must also match. `memory_enabled` is intentionally excluded from that condition fingerprint.
5. **Sequential dispatch** — WF-02 is called through Loop Over Items with `batchSize = 1`.
6. **No adaptive look-ahead** — within a cohort, memory retrieval uses source sequence `<` current sequence. Outside WF-06, the previous event-time fallback remains available.
7. **Protocol-specific learning** — only `ONLINE_ADAPTIVE` dispatches one event per claim and waits for conclusive `FEEDBACK`; `FROZEN_PRIOR_PERIOD` never learns from the held-out period.
8. **Frozen prior-period memory** — the treatment snapshots exact Month-1 `memory_item` IDs and versions, records a deterministic fingerprint, and rejects a source period that overlaps the held-out cohort.
9. **Explicit first memory creation** — in `ONLINE_ADAPTIVE`, reusable feedback without a memory invokes WF-04 before continuing. Migration 004 handles later versions and revocation.
10. **Resumability** — progress is derived from immutable attempt-1 `triage_result` rows. A later invocation resumes with the first unfinished sequence number.
11. **Concurrency protection** — a bounded database lease prevents two WF-06 executions from dispatching the same run concurrently.
12. **Frozen source evidence** — model-condition fields and WAF events referenced by a started cohort cannot be changed. Content fields of referenced context versions are also protected; WF-05 may still deactivate an old version and create a new one without altering the frozen experiment snapshot.
13. **No automatic WAF change** — WF-06 only orchestrates triage and analyst-feedback evidence.

## Database additions

Migration `005_experiment_batch_runner.sql` adds:

- `experiment_run_event` — exact run/event membership and sequence;
- `experiment_run_context` — exact context-version snapshot;
- `experiment_run_batch_definition` — cohort, context, and non-memory condition fingerprints plus optional source-run lineage;
- `experiment_run_batch_lease` — short-lived orchestration lease;
- immutable-source guard triggers;
- `get_experiment_batch_state()`;
- `prepare_experiment_batch()`;
- `claim_experiment_batch_events()`;
- `finish_experiment_batch()`.

The read-only diagnostics role receives SELECT on the three provenance tables but not on `experiment_run_batch_lease`, which contains operational lease tokens.

Migration `007_frozen_memory_snapshot.sql` adds:

- `experiment_run_memory_definition` — explicit protocol and frozen-memory provenance;
- `experiment_run_memory_snapshot` — exact prior-period memory IDs and versions;
- `experiment_run_cohort_selection` — explicit-ID, clone, or date-range selection metadata;
- `prepare_experiment_batch_v2()` — protocol-aware preparation and large temporal cohort materialization;
- protocol-aware `get_experiment_batch_state()` and `claim_experiment_batch_events()` behavior.

For `FROZEN_PRIOR_PERIOD`, WF-02 retrieves only memory rows contained in the treatment snapshot. A later WF-04 supersession may change the historical row's lifecycle status, but it cannot rewrite the snapshotted fact/provenance used by the experiment.


## Batch states

| State | Meaning |
|---|---|
| `READY` | One or more event(s) may be dispatched. |
| `BUSY` | Another WF-06 execution owns the run lease. |
| `AWAITING_FEEDBACK` | A completed adaptive event has no FEEDBACK validation. |
| `AWAITING_DECISION` | The analyst left a completed adaptive event as `NEEDS_MANUAL_REVIEW`. |
| `AWAITING_MEMORY_INPUT` | Reusable knowledge was selected without a usable comment. |
| `SYNC_MEMORY` | WF-04 must create the first memory for one reusable validation; WF-06 handles this automatically. |
| `COMPLETED` | All cohort events and required adaptive checkpoints are complete. |
| `FAILED` / `BLOCKED_*` | The run violates an invariant and requires investigation. |

## Validate locally

```powershell
node .\n8n\tests\wf06-experiment-batch.test.mjs
node .\n8n\tests\wf06-frozen-memory-snapshot.test.mjs

.\tools\n8n-api-experiment-batch.ps1 `
  -Action ValidateExperimentBatch
```

Canonical `n8n/workflows/02-triage-one-event.json` permanently exposes both the development form trigger and the WF-06 subworkflow trigger. The same committed WF-02 definition is deployed to n8n. Its context query automatically uses `experiment_run_context` when a frozen run snapshot exists and otherwise falls back to active WF-05 context. Its memory query automatically applies `ONLINE_ADAPTIVE`, `FROZEN_PRIOR_PERIOD`, or the direct-run chronological fallback. No generated WF-02 runtime JSON exists.

## Apply migration 005

Run as `waf_triage_agent`, which owns the thesis schema:

```powershell
$env:PGPASSWORD = $env:WAF_TRIAGE_DB_PASSWORD

psql `
  --host 'db.example.invalid' `
  --username 'waf_triage_agent' `
  --dbname 'waf_triage' `
  --file '.\infra\database\migrations\005_experiment_batch_runner.sql'

Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue
```

## Synchronize n8n

```powershell
.\tools\n8n-api-experiment-batch.ps1 `
  -Action SyncExperimentBatch
```

The constrained synchronizer:

1. reads canonical `02-triage-one-event.json`, which already contains the child trigger and protocol-aware retrieval queries;
2. updates only `02 - WAF Triage - Triage One Event` from that canonical source;
3. creates or updates only `06 - WAF Triage - Experiment Batch`;
4. resolves the existing PostgreSQL, OpenAI, WF-02, and WF-04 IDs by exact name;
5. verifies both workflows by reading them back;
6. never activates or publishes either workflow.

## Recommended primary temporal-holdout experiment

1. **Month 1 adaptation:** create a memory-enabled `experiment_run`, call WF-06 with `memoryProtocol=ONLINE_ADAPTIVE` and the Month-1 date range, review events in WF-03, and create only stable reusable facts through WF-04.
2. **Months 2-3 baseline:** create a memory-disabled run, call WF-06 with `memoryProtocol=NONE` and the held-out date range. The date range is materialized once into exact event IDs/order.
3. **Months 2-3 treatment:** create a memory-enabled run with identical model/prompt/configuration, call WF-06 with `memoryProtocol=FROZEN_PRIOR_PERIOD`, `sourceExperimentRunId=<baseline>`, and `memorySourceExperimentRunId=<Month-1 adaptation>`. The treatment clones the exact baseline cohort/context and snapshots the exact validated Month-1 memory versions.
4. **Evaluation:** collect Months-2/3 ground truth independently and run WF-07. Held-out feedback is never used to mutate treatment memory.

A frozen treatment may process up to 100 events per WF-06 invocation because its memory is constant. Only `ONLINE_ADAPTIVE` is forced to one event per claim.

## Failure recovery

A lease expires automatically after two hours. A failed child execution can therefore be resumed safely after lease expiry; already-persisted attempt-1 results are skipped. Do not delete a live lease unless the corresponding n8n execution has been confirmed stopped, because doing so could permit duplicate concurrent dispatch.
