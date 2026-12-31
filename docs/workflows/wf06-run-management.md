# WF-06 Experiment Run Management

## Purpose

`06 - WAF Triage - Experiment Run Manager` is the user-facing n8n entry point for creating or resuming thesis experiment runs without manual PostgreSQL commands.

The workflow deliberately **does not replace** `06 - WAF Triage - Experiment Batch`. It wraps the proven batch engine:

```text
WF-01 CSV import
    -> Experiment Run Manager
        -> create/resume experiment_run
        -> WF-06 Experiment Batch
            -> WF-02 triage
            -> optional WF-03/WF-04 feedback-memory loop
```

Normal experiment operation therefore remains inside n8n. Direct `psql` usage is limited to development/database administration such as applying migrations.

## Supported actions

| Action | Purpose | Run configuration | Cohort source |
|---|---|---|---|
| `CREATE_BASELINE` | Create a stateless baseline | memory disabled; protocol `NONE` | Event IDs or date range |
| `CREATE_ONLINE_ADAPTIVE` | Create an online-adaptive run | memory enabled; protocol `ONLINE_ADAPTIVE` | Event IDs/date range, or clone a completed baseline |
| `CREATE_FROZEN_TREATMENT` | Create the primary held-out treatment | memory enabled; protocol `FROZEN_PRIOR_PERIOD` | clone a completed baseline; frozen memory comes from a completed online-adaptive source run |
| `RESUME` | Continue an existing run | already frozen in the existing run | existing cohort/protocol only |

## Experimental controls

### New baseline or standalone online-adaptive run

The user supplies:

- `runName`;
- `modelName`;
- optional `modelVersion`;
- `reasoningEffort` (`low`, `medium`, `high`);
- `textVerbosity` (`low`, `medium`, `high`);
- exactly one cohort source: Event IDs or date range.

The run manager fixes:

- model provider: `OpenAI`;
- prompt version: `waf-triage-v1`;
- status: `PLANNED` at creation.

### Paired treatment cloned from a baseline

For `CREATE_ONLINE_ADAPTIVE` with `sourceExperimentRunId`, and for every `CREATE_FROZEN_TREATMENT`, the new run copies these fields from the completed memory-disabled baseline:

- model provider;
- model name;
- model version;
- prompt version;
- complete `configuration` JSON.

This prevents accidental model/prompt/configuration drift between paired baseline and treatment runs. WF-06 still independently verifies its existing condition fingerprint before materializing the cloned cohort.

### Frozen treatment

`CREATE_FROZEN_TREATMENT` additionally requires `memorySourceExperimentRunId`.

The run manager verifies that this source is:

- completed;
- memory enabled;
- recorded as `ONLINE_ADAPTIVE`.

WF-06 remains responsible for the stronger temporal-holdout and immutable memory-snapshot checks.

## Idempotent run creation

Migration `011_wf06_run_management.sql` adds:

- `public.experiment_run_request` — immutable run-creation provenance (`create_action`, baseline/source run, frozen-memory source run);
- `public.resolve_experiment_run_v1(jsonb)` — validated/idempotent create-or-resume function.

`runName` acts as the create-operation idempotency key, while `experiment_run_request` records the exact creation intent:

- if the name does not exist, a new `experiment_run` is inserted;
- if exactly one matching run already exists with the same experimental condition, that run is reused;
- if the same name exists with a different condition/source/protocol, creation fails;
- ambiguous legacy duplicate names fail rather than guessing.

This prevents an n8n retry from silently creating a second experimental run after the first database insert succeeded.

## Form fields

The user-facing form contains:

- `Action`;
- `Run name`;
- `Existing experiment run ID` for `RESUME`;
- model/configuration fields for new non-cloned runs;
- Event IDs or date range/filter fields;
- baseline/source run ID;
- frozen-memory source run ID;
- maximum events for the current invocation.

Fields that are irrelevant to the selected action are rejected rather than silently changing the experimental design.

## Typical smoke-test flow

After WF-01 imports Events `1-12`:

### 1. Baseline

Use the run manager:

```text
Action: CREATE_BASELINE
Run name: smoke-mixed-baseline
Model name: <the OpenAI model used for the thesis run>
Reasoning effort: medium
Text verbosity: medium
Event IDs: 1,2,3,4,5,6,7,8,9,10,11,12
Maximum events: 25
```

The manager creates the `experiment_run`, calls WF-06 with protocol `NONE`, and returns the generated `experimentRunId`.

### 2. Online-adaptive adaptation-source run

After the baseline is `COMPLETED`:

```text
Action: CREATE_ONLINE_ADAPTIVE
Run name: smoke-mixed-online
Baseline/source experiment run ID: <baseline run ID>
Maximum events: 25
```

Do not enter Event IDs. The online-adaptive source run clones the immutable baseline cohort/context/model condition. WF-06 processes one event and then waits for analyst `FEEDBACK`.

### 3. Resume after feedback

```text
Action: RESUME
Existing experiment run ID: <online treatment run ID>
Maximum events: 25
```

Repeat analyst feedback + `RESUME` until the online run is complete.

### 4. Evaluation

This run can supply prior-period memory to a subsequent frozen treatment. WF-07 evaluates only a held-out baseline and `FROZEN_PRIOR_PERIOD` treatment under `TEMPORAL_HOLDOUT_FROZEN_MEMORY`.

## Deployment

### Apply migration 011

Migration 011 must exist in the live `waf_triage` database before the workflow is used. It is also picked up by the repository's ordered database initialization process.

For an already initialized development database, apply the migration using the normal database-maintenance process before synchronizing the workflow.

### Validate repository artifacts

```powershell
node .\n8n\tests\wf06-run-management.test.mjs

.\tools\n8n-api-run-management.ps1 `
    -Action ValidateRunManager
```

### Synchronize to n8n

```powershell
.\tools\n8n-api-run-management.ps1 `
    -Action SyncRunManager
```

The synchronizer:

1. resolves the existing `Postgres - WAF Triage` credential;
2. resolves the existing `06 - WAF Triage - Experiment Batch` workflow by exact name;
3. injects those runtime IDs only into the n8n API payload;
4. creates or updates only the run-manager workflow;
5. reads it back and validates the deployed contract;
6. never activates/publishes it.

## Responsibility boundary

The run manager owns only **experiment-run lifecycle and user-facing setup**.

WF-06 remains authoritative for:

- cohort materialization and chronological ordering;
- context snapshotting;
- clone lineage and condition fingerprints;
- memory-protocol definitions;
- frozen memory snapshots;
- leases/resume state;
- sequential dispatch and feedback gates;
- final run completion.

WF-07 remains authoritative for immutable paired evaluation and protocol-provenance verification.

