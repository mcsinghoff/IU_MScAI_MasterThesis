# WF-07 — Evaluation and Export

## Purpose

WF-07 produces immutable, research-ready paired evaluation results and downloadable JSON/CSV files from PostgreSQL. The release uses nine n8n nodes and database migrations 001-010. It never reads n8n execution history, invokes an LLM, changes a prediction, creates memory, or modifies analyst labels.

It compares two completed WF-06 runs over the same frozen event cohort:

- a baseline run with `memory_enabled = false` and WF-06 `memory_protocol = NONE`;
- a treatment run with `memory_enabled = true` and `FROZEN_PRIOR_PERIOD` for the temporal-holdout experiment.

The treatment must clone the baseline cohort. Cohort order, frozen static context, model, prompt, and non-memory configuration must match.

## Inputs

| Input | Required | Meaning |
|---|---:|---|
| `evaluationName` | No | Human-readable immutable evaluation name. |
| `baselineExperimentRunId` | Yes | Completed WF-06 `NONE` run. |
| `treatmentExperimentRunId` | Yes | Completed memory-enabled clone of the baseline. |
| `protocol` | Yes | `TEMPORAL_HOLDOUT_FROZEN_MEMORY` only. |
| `minimumGroundTruthVotes` | Yes | Minimum unanimous independent expert votes when no adjudication exists. |
| `bootstrapIterations` | Yes | Paired cluster-bootstrap iterations, from 0 to 5000. |
| `bootstrapSeed` | Yes | Deterministic random seed for reproducibility. |
| `minimumGroupSize` | Yes | Minimum size used when interpreting strata. |
| `inputCostPerMillion` | No | Input-token price; supply both prices or neither. |
| `outputCostPerMillion` | No | Output-token price; supply both prices or neither. |
| `costCurrency` | No | Currency label for optional cost estimates. |
| `sourceRevision` | No | Optional human-supplied Git revision; defaults to the deployment artifact fingerprint. The independent artifact fingerprint is always recorded in parameters. |

WF-07 can be started from its form or as a sub-workflow.

## Ground truth

WF-07 scores only binary ground truth:

- `TRUE_POSITIVE`;
- `FALSE_POSITIVE`.

For each event it resolves ground truth in this order:

1. one consistent latest `ADJUDICATION` label;
2. otherwise, at least `minimumGroundTruthVotes` unanimous latest independent `GROUND_TRUTH` labels.

`FEEDBACK` is never used as scoring ground truth. Missing, conflicting, or `NEEDS_MANUAL_REVIEW` labels block final evaluation instead of silently changing the denominator.

## Independent protocol provenance

Migration `009_wf07_protocol_provenance.sql` adds `build_paired_evaluation_dataset_v2()`. The function calls the migration-006 paired dataset builder and appends independent evidence from the explicit WF-06 protocol structures introduced by migration 007.

WF-07 therefore verifies what actually ran instead of inferring the protocol only from `memory_enabled` or timestamps.

### Common checks

- baseline memory definition exists and is `NONE`;
- treatment memory definition exists;
- selected WF-07 protocol maps to the actual WF-06 treatment protocol;
- every treatment memory retrieval has a source triage result;
- every target retrieval can be mapped to the frozen cohort sequence;
- baseline contains no memory retrieval records.

### `TEMPORAL_HOLDOUT_FROZEN_MEMORY`

The treatment must use WF-06 `FROZEN_PRIOR_PERIOD`.

WF-07 verifies:

- the declared Month-1 source run exists, is completed, is memory-enabled, and used `ONLINE_ADAPTIVE`;
- the recorded source cutoff still equals the source cohort's actual maximum event time;
- the immutable snapshot is non-empty;
- actual snapshot count and fingerprint match the recorded definition;
- snapshot memory ID, version, and source-validation metadata remain consistent;
- every snapshot item originates from the declared Month-1 run;
- every snapshot source event has a timestamp and predates the held-out evaluation period;
- no snapshot item originates from either evaluated run;
- every memory actually retrieved during treatment belongs to the immutable snapshot;
- retrieved memory version/provenance matches the snapshot;
- no retrieved memory originates from another run.

Month-2/3 feedback is scoring data only and cannot enter the treatment memory snapshot.

## Pairing and completeness gates

WF-07 persists no final evaluation unless all gates pass:

- both runs exist and are `COMPLETED`;
- baseline and treatment memory settings are correct;
- treatment was cloned from the selected baseline;
- cohort, context, and non-memory condition fingerprints match;
- sequence/event membership matches exactly;
- both runs contain exactly one attempt-1 prediction for every cohort event;
- no attempt-1 prediction exists outside the cohort;
- every event has resolved binary ground truth;
- all protocol-specific provenance checks pass.

When a gate fails, WF-07 returns a detailed readiness report, including protocol evidence, and writes no evaluation snapshot.

## Metrics

WF-07 calculates:

- a 2 × 3 confusion matrix for each condition: binary ground truth by TP/FP/manual-review prediction;
- strict macro-F1;
- malicious precision, strict recall, F1, unsafe false-negative rate, and safe-handling recall;
- benign precision, recall, F1, and false-positive rate;
- manual-review rate, automatic coverage, automatic-decision accuracy, and corrections per 100 events;
- exact two-sided McNemar test on paired strict correctness;
- deterministic paired cluster-bootstrap 95% confidence intervals;
- per-month, application, listener, and CRS-rule summaries;
- treatment memory-hit versus no-hit summaries;
- exact-duplicate sensitivity based on `content_hash`;
- treatment-memory generalization sensitivity for exact source duplicates versus non-duplicates;
- ground-truth reliability, including pairwise Cohen's kappa where analysts overlap;
- token, latency, and optional cost summaries.

`NEEDS_MANUAL_REVIEW` remains an explicit abstention. It is reported separately and counts as incorrect for strict class metrics.

### Metric algorithm V2

`WF07_PAIRED_STRICT_ABSTENTION_V2` fixes the never-predicted-class edge case:

- malicious F1 = `2*TP / (2*TP + FP + FN + malicious_abstentions)`;
- benign F1 = `2*TN / (2*TN + FN + FP + benign_abstentions)`.

A supported class with no correct automatic decisions has F1 **0**, even when
its precision is undefined. F1 is null only when its count-based denominator is
zero. The fixed two-class macro-F1 is null when either class F1 is undefined;
undefined classes are never silently excluded from the average. Historical V1
snapshots are not modified. A V2 evaluation gets its own input fingerprint.
The duplicate-sensitivity subset retains the last chronological event per exact
content hash in both conditions. Bootstrap intervals report the number of valid
resamples; small or single-class strata require careful interpretation.

McNemar's event-pair test assumes independent pairs; the clustered bootstrap and
duplicate sensitivity address a different aspect of dependence. Do not describe
a small p-value by itself as proof that memory caused an operational improvement.

## Persistence

Migration `006_paired_evaluation.sql` provides:

- `experiment_evaluation` — immutable evaluation configuration and metric snapshot;
- `experiment_evaluation_event` — immutable per-event paired predictions and resolved ground truth;
- `build_paired_evaluation_dataset()`;
- `persist_paired_evaluation()`;
- update/delete guards.

Migration `009_wf07_protocol_provenance.sql` adds:

- `build_paired_evaluation_dataset_v2()`;
- explicit WF-06 protocol mapping evidence;
- frozen-snapshot count/fingerprint/membership evidence;
- frozen source-run and cutoff evidence;
- online same-run and earlier-sequence evidence.

Migration `010_wf07_release_integrity.sql` adds:

- `build_paired_evaluation_dataset_v3()` with explicit counts for initial
  predictions outside each frozen cohort;
- `persist_paired_evaluation_v2()` which independently rechecks actual protocol,
  snapshot and retrieval evidence **in PostgreSQL**, then delegates to the
  original pairing, ground-truth, exact-row, immutability and idempotency checks;
- stored summary/event-row read-back for export, including idempotent reruns.

Checked persistence takes short SHARE locks on the source tables while it
revalidates and writes. Bootstrap computation happens before these locks. Run
final evaluation off-peak: concurrent source writes can briefly wait, and a
10-second lock timeout aborts the evaluation safely. No prediction, label,
context or memory is modified by WF-07.

Protocol evidence is included in the persisted evaluation parameters. The input fingerprint makes an identical rerun idempotent; changed data, labels, parameters, protocol evidence, or source revision creates a new immutable evaluation.

## Exports

The final **Build Persisted Evaluation Result** node returns two binary files:

- `evaluationJson`: lossless JSON containing the stored summary, parameters,
  provenance, metrics and paired event rows;
- `pairedEventsCsv`: comma-delimited, quoted CSV with a UTF-8 BOM and CRLF lines.

File names contain the persisted evaluation ID and input fingerprint. Repeating
an identical snapshot produces identical export bytes, regardless of CREATED or
EXISTING status. CSV text that could be interpreted as a spreadsheet formula is
prefixed with an apostrophe; the original value remains unchanged in JSON.
Neither export contains original WAF payloads. Treat pseudonymous application,
listener and analyst references as research data, not automatically public data.
Save the files from the node's binary output before n8n execution pruning removes
the binary files. The PostgreSQL evaluation snapshot remains authoritative.

## Validate locally (PowerShell 7 and Node.js)

```powershell
node .\n8n\tests\wf07-evaluation.test.mjs
if ($LASTEXITCODE -ne 0) { throw 'WF-07 tests failed.' }
.\tools\tests\wf07-deployment.test.ps1
.\tools\tests\wf07-database.test.ps1
.\infra\database\queries\verify-sync.ps1
.\tools\n8n-api-evaluation.ps1 -Action ValidateEvaluation
```

Local validation reports its scope explicitly. It does **not** claim that the
Azure database is migrated or that an n8n workflow is deployed/inactive.
`--metrics-only` runs the JS/metric/export tests without PowerShell; CI always
runs full validation. The PostgreSQL integration fixture is destructive to an
empty test schema and must **never** be run against the Azure thesis database.
CI additionally exercises the real PostgreSQL-to-metrics-to-persistence-to-export
path, protocol rejection, outside-cohort detection, immutable reruns and permissions.

## Database deployment

Migration 018 retires the secondary evaluation protocol for new evaluations without modifying existing evaluation snapshots. Apply it through the normal database-maintenance process after migration 014 (and any already-deployed later migrations). The WF-07 form and execution input reject any other protocol even before the database migration is applied. `ONLINE_ADAPTIVE` remains supported as a prior-period memory source.

`psql` is required. The helper discovers it on PATH or in standard Windows
PostgreSQL installation folders. Supply `-PsqlPath` when installed elsewhere.
It uses `WAF_TRIAGE_DB_PASSWORD` or `PGPASSWORD` if already set; otherwise it asks
for the existing `waf_triage_agent` password without echoing it.

```powershell
.\tools\wf07-database.ps1 -Action Inspect
.\tools\wf07-database.ps1 -Action Migrate -WhatIf
.\tools\wf07-database.ps1 -Action Migrate
.\tools\wf07-database.ps1 -Action Inspect
```

Expected: `RequiredSchemaVersion: 10`, no missing versions, all ObjectChecks
present/executable, and `Ready: True`. This is deployment readiness, **not** proof
that an experiment pair has enough predictions or independent ground truth.

The migration helper assumes base migrations 001-005 are present. It applies
**only missing** migrations 006-010 in order, checks every psql exit code and
stops on error. Each migration commits independently; repeat the command to
resume after an error. It never recreates the database, rotates a password,
replays an applied migration or imports test data. A recorded migration with
missing/inaccessible objects is reported as schema drift and requires review.
Do not use the generic full database initializer to deploy this incremental release.

## n8n deployment

The existing environment variables `N8N_BASE_URL`/`N8N_API_KEY` are supported.
Otherwise the helper reads the Container App URL and API key from the selected
Azure subscription/Key Vault through Azure CLI. Supply `-KeyVaultName` explicitly
when the resource group contains more than one vault. Never paste secrets into
source files or commit them. HTTPS is mandatory and redirects are refused.

```powershell
.\tools\n8n-api-evaluation.ps1 -Action InspectEvaluation
.\tools\n8n-api-evaluation.ps1 -Action SyncEvaluation -WhatIf
.\tools\n8n-api-evaluation.ps1 -Action SyncEvaluation
.\tools\n8n-api-evaluation.ps1 -Action InspectEvaluation
```

Only `07 - WAF Triage - Evaluation and Export` can be changed. The helper
paginates workflow/credential listings, refuses ambiguous matches and active
workflows, stamps a deterministic SHA-256 artifact revision, and verifies the
complete requested code/graph/credential/settings content after writing.
Unchanged content is a no-op. PUT explicitly uses `publishIfActive=false`.
A network-failed write is not automatically retried: inspect first to avoid
duplicate workflows. No action activates or publishes WF-07 or alters WF-00-06.

Expected after synchronization: `MatchesRepository: True`, `Active: False`.
The API helper reports `DatabaseChecked: False` because the independent database
preflight above is required. Unpublish an already active WF-07 manually before
updating it; the helper deliberately does not make that operational decision.

## First manual smoke test

A single completed baseline is insufficient. Use a completed baseline/treatment
pair with identical frozen cohort/context/model settings and independent
GROUND_TRUTH or ADJUDICATION labels for every event. Select `TEMPORAL_HOLDOUT_FROZEN_MEMORY` for a `FROZEN_PRIOR_PERIOD` treatment with a completed prior-period adaptation run and a valid immutable memory snapshot.

Run the form manually in the n8n editor without publishing it. For the first
smoke test set `bootstrapIterations=0`; for the final research evaluation use
and report the preregistered number of iterations and seed.

A successful run returns `readyForFinalEvaluation=true`, an evaluation ID and
two binary exports. An unresolved pair returns a readiness report and persists
nothing. Repeat an identical successful request: it should return `EXISTING`
and the same ID. An optional different display name does not rename an existing
snapshot; the response always uses the name actually stored in PostgreSQL.

