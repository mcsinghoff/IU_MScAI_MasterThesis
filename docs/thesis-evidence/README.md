# Thesis evidence index

This directory is the compact evidence companion to the thesis. It records experimental configuration, database migration timing, RQ2 cohort selection, and three illustrative RQ1 cases. It separates evidence needed to assess the findings from long identifiers and implementation details that would interrupt the thesis narrative.

The database remains authoritative for persisted research state. The SQL outputs in this directory were supplied by the researcher on **12 December 2026**; they were not obtained through a new database connection by this documentation change. The two RQ1 parameter objects and selected event labels, predictions, and memory IDs were cross-checked against the existing immutable exports.

## Evidence register

| ID | Evidence and purpose | Files or source | Thesis location |
| --- | --- | --- | --- |
| E01 | Environment, model, prompt, and algorithm versions; distinguishes declared infrastructure from recorded experiment settings | [Environment and versions](environment-and-versions.md) | §3.1.8 |
| E02 | July/August evaluation identities, complete recorded parameters, pairing checks, frozen-memory provenance, and fingerprints | [RQ1 evaluation snapshots](rq1-evaluation-snapshots.json) | §§3.1.8, 3.1.9, 3.4.2 |
| E03 | Applied migration ledger and separation between the RQ1 and RQ2 schema phases | [Database migrations](database-migrations.csv) | §3.1.8 |
| E04 | Six prior development cases, exclusion list, cohort arithmetic, and final batch creation/start/completion dates | [RQ2 cohort chronology](rq2-cohort-provenance.md), [complete records](rq2-cohort-provenance.json) | §3.3.3 |
| E05 | Final RQ2 snapshot and the distinction between automated technical checks, reviewer acceptance, and legacy criterion fields | [RQ2 results and interpretation](rq2-review-evidence.md) | §§3.1.7, 3.4.3, 4.2.9 |
| E06 | One improved benign event, one new malicious abstention, and one persistently unresolved event, with both rationales and retrieved memory | [Case table](illustrative-cases.md), [complete selected records](illustrative-cases.json) | §4.2.7 |
| E07 | WF-08 deterministic validator, schema, rendering, and focused implementation checks | [Implementation evidence](implementation-evidence.md) | §§3.1.7, 3.6 |
| E08 | RQ1 monthly exports, pooled calculations, and manifest | [Archived analysis links](#archived-rq1-analysis) | §§3.4.2, 4.2.2–4.2.8 |

The preserved supplied output is [source-sql-results.txt](source-sql-results.txt). [verify-evidence.sql](verify-evidence.sql) contains read-only queries for later verification against the research database. It does not rerun inference, rebuild evaluations, import labels, or change reviews. See [provenance and limits](provenance-and-limits.md) before interpreting the records. [SHA256SUMS](SHA256SUMS) records the exact bytes of the evidence files in this revision.

## Essential configuration at a glance

- RQ1: 200 source-period events and 800 held-out events, with 400 in each constructed evaluation month.
- Baseline/treatment runs: July `2/3`; August `4/5`; evaluation snapshots `2/3`.
- Model: `gpt-5.5`; prompt: `waf-triage-v1`; reasoning effort and text verbosity: `medium`. The provider model-version field is `null`.
- Primary protocol: `TEMPORAL_HOLDOUT_FROZEN_MEMORY`; treatment memory protocol: `FROZEN_PRIOR_PERIOD`; source mode: `POST_HOC_FEEDBACK` from run `1`.
- Both treatment runs used the same 18-item snapshot. There were 300 July and 260 August memory-hit events.
- RQ1 evaluation snapshots were created on 19 September 2026, after migrations 001–014 had been applied. Migrations 015–017 were added in November for RQ2.
- RQ2: `492 - 6 = 486` eligible events; the six prior development events were recorded on 7 November. The final batch was created and started on 8 November and completed on 10 November 2026.
- RQ2 snapshot 3: 395 generated proposals passed automated checks; 370 of those proposals were accepted unchanged or with minor modification in the recorded review. These are separate measures.

## Archived RQ1 analysis

The links below point to the archived exports and analysis code included here.

- [July evaluation 2 and its event-level records](../../results/wf07/2026-07-artificial-data-1000/wf07-evaluation-2-613cbff51fedaa524925b0e91d471cff.json)
- [August evaluation 3 and its event-level records](../../results/wf07/2026-08-artificial-data-1000/wf07-evaluation-3-da5160c0c74c404875d30e289c19941b.json)
- [Pooled analysis directory and manifest](../../results/wf07/2026-07-08-artificial-data-1000-pooled)
- [Pooled analysis program](../../tools/wf07-pooled-analysis.mjs)

## How to cite this directory

When citing the evidence, record the repository revision and the evidence IDs above. A `sha256:` workflow fingerprint identifies a runtime artifact. The current repository revision can differ from the code used for the historical experiment.

The package supports checking recorded configuration and recalculating archived results. It does not by itself provide every input needed to recreate the original infrastructure and inference runs, nor does it demonstrate public availability of the repository.

## Checking the release

The evidence index uses local links and identifies the archived evaluation JSON files by SHA-256. The checksums in `SHA256SUMS` cover this edition of the evidence files, including its updated references. The experiment exports have their own original manifests in [results/wf07](../../results/wf07/). On systems with GNU coreutils, run `sha256sum --check SHA256SUMS` from this directory.
