# WF-09 — Frozen RQ2 Exclusion Evaluation Batch

## Purpose

WF-09 executes the final RQ2 recommendation-generation cohort reproducibly and resumably by calling WF-08 once per eligible event. It does not contain an LLM node itself and cannot modify Azure WAF.

The frozen primary cohort is defined from the final WF-07 event-level evaluations:

- WF-07 evaluation IDs: `2,3`;
- ground-truth label: `FALSE_POSITIVE`;
- source prediction: each row's `treatment_triage_result_id`;
- source prediction attempt: immutable attempt `1`;
- treatment-run relationship: the triage result must belong to the evaluation's recorded treatment run;
- development exclusions: event IDs `210,265,298,316,343,357`;
- verified expected cohort size: `486`.

## Why repeated rule/selector patterns are not filtered

RQ2's unit of analysis is one immutable attempt-1 WF-08 output for one independently confirmed false-positive event. Consequently, two events that both match rule `942100` on `messages.0.content` remain two observations. Their application/listener context, request evidence, retrieved memory, model output, and expert assessment may differ.

WF-09 deliberately performs **no semantic deduplication by rule ID, selector, content hash, or preliminary recommendation**. Such deduplication would change the finite event population and could bias the observed recommendation-quality percentage.

Exact retries are handled separately and safely:

1. before claiming work, WF-09 reconciles any exact existing recommendation with the same `source_triage_result_id`, attempt `1`, and frozen `source_revision`, and marks that item complete without calling WF-08;
2. the frozen WF-09 item is processed only once after completion;
3. an expired claim can be retried;
4. if a crash occurs after WF-08 persistence but before WF-09 completion, the next preparation reconciles the exact recommendation; WF-08 would also return `EXISTING` rather than making another model call;
5. rule/selector similarity across different events never triggers this exact-retry shortcut.

## Database model

Migration `017_wf09_rq2_exclusion_batch.sql` adds:

- `rq2_exclusion_batch` — immutable cohort definition, source revision, fingerprints, lease and progress;
- `rq2_exclusion_batch_item` — frozen ordered event/result membership and operational claim/completion state;
- `wf09_prepare_rq2_batch()` — validates and materializes the exact cohort, checks the expected size, and acquires a bounded lease;
- `wf09_claim_rq2_batch_items()` — claims a sequential chunk of 1–25 pending items;
- `wf09_complete_rq2_batch_item()` — verifies the returned WF-08 recommendation belongs to the frozen source result and exact source revision;
- `wf09_finalize_rq2_batch()` — releases the lease and marks the batch `READY` or `COMPLETED`;
- `wf09_get_rq2_batch_state()` — returns reproducible progress diagnostics.

The cohort identity and item identity are trigger-protected against mutation. Operational status fields remain updateable through the constrained functions.

## Workflow path

```text
RQ2 Batch Form / subworkflow trigger
        ↓
Normalize and validate frozen definition
        ↓
Prepare materialized cohort + acquire lease
        ↓
Claim next bounded chunk
        ↓
Loop one item at a time
        ↓
Execute WF-08 and wait
        ↓
Validate CREATED/EXISTING result and exact source revision
        ↓
Complete frozen item
        ↓
Finalize lease; READY if work remains, COMPLETED if all 486 are done
```

A default chunk contains 20 events. With typical WF-08 latency, this keeps each parent execution bounded while requiring repeated invocations of the same immutable batch definition until completion.

## Required source revision

WF-09 requires the exact deployed WF-08 artifact revision, formatted as:

```text
sha256:<64 hexadecimal characters>
```

Obtain it from:

```powershell
.\tools\n8n-api.ps1 `
    -Action InspectExclusionRecommendation `
    -ResourceGroupName 'N8N_INFRASTRUCTURE' `
    -ContainerAppName 'ca-n8n-infrastructure'
```

The same revision is supplied to every WF-08 child call and later to the revision-filtered RQ2 evaluation from migration 016.

## Apply migration 017

```powershell
$server = 'db.example.invalid'

psql -X `
    --host $server `
    --port 5432 `
    --username 'waf_triage_agent' `
    --dbname 'waf_triage' `
    --set ON_ERROR_STOP=1 `
    --file .\infra\database\migrations\017_wf09_rq2_exclusion_batch.sql
```

Verify:

```sql
SELECT version, description
FROM public.schema_migration
WHERE version = 17;
```

## Source artifact

The exact workflow JSON is stored as the gzip/base64 artifact `n8n/workflows/09-rq2-exclusion-evaluation-batch.json.gz.b64`. The constrained helper decodes it in memory before validation or deployment, preserving n8n's nested array structures.

## Validate and synchronize

```powershell
node .\n8n\tests\wf09-rq2-batch.test.mjs

.\tools\n8n-api.ps1 -Action ValidateRq2Batch

.\tools\n8n-api.ps1 `
    -Action SyncRq2Batch `
    -ResourceGroupName 'N8N_INFRASTRUCTURE' `
    -ContainerAppName 'ca-n8n-infrastructure'

.\tools\n8n-api.ps1 `
    -Action InspectRq2Batch `
    -ResourceGroupName 'N8N_INFRASTRUCTURE' `
    -ContainerAppName 'ca-n8n-infrastructure'
```

The synchronizer resolves the existing PostgreSQL credential and exact deployed WF-08 workflow, creates/updates only inactive WF-09, reads it back, and never activates either workflow.

## Run the final cohort

Use the same values on every invocation:

```text
Batch name:                 RQ2-FINAL-JULY-AUGUST-2026
Evaluation IDs:             2,3
WF-08 source revision:      sha256:<ArtifactSha256 from WF-08 inspect>
Development event IDs:      210,265,298,316,343,357
Expected cohort size:       486
Events this execution:      20 (or 1–25)
Lease minutes:              60
OWASP ruleset version:      3.2
```

Repeat the form with the same immutable definition until `batchState = COMPLETED`. A crash does not require deleting recommendations or batch rows: after lease expiry, run the same batch again. WF-08 idempotency prevents duplicate model calls for an already persisted source result.

## Safety boundary

WF-09 has:

- no OpenAI node;
- no HTTP Request node;
- no Azure credential or control-plane node;
- no production WAF mutation;
- no semantic deduplication that changes the RQ2 unit of analysis.

It only freezes the event-level cohort and orchestrates the already constrained WF-08 child workflow.
