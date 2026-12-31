# WF-07 Pooled July-August 2026 Analysis Manifest

Final pooled analysis of the artificial 1,000-event benchmark.

## Experimental design

- June 2026 source/feedback cohort: 200 events
- July 2026 held-out cohort: 400 events
- August 2026 held-out cohort: 400 events
- Pooled held-out evaluation: 800 events
- Baseline: memory disabled
- Treatment: frozen analyst-validated memory
- Memory source experiment run: 1
- Protocol: TEMPORAL_HOLDOUT_FROZEN_MEMORY
- Metric algorithm: WF07_PAIRED_STRICT_ABSTENTION_V2
- Pooled analysis algorithm: WF07_POOLED_ANALYSIS_V1

## Statistical configuration

- Bootstrap iterations: 1000
- Bootstrap seed: 20260902
- Minimum subgroup size: 20
- Bootstrap method: paired nonparametric cluster bootstrap
- Confidence level: 95%
- Paired significance test: exact two-sided McNemar test

## Primary pooled result

- Evaluated events: 800
- Baseline strict macro-F1: 0.670446
- Treatment strict macro-F1: 0.845499
- Treatment-minus-baseline strict macro-F1: 0.175053
- Exact McNemar two-sided p-value: 2.72284143949986E-40

## Source evaluations

- July: WF07-JULY-2026-R2-R3-FINAL
- August: WF07-AUGUST-2026-R4-R5-FINAL
- Source events are pooled at event level; monthly F1 scores are not averaged.

## Integrity hashes

| File | Bytes | SHA-256 |
|---|---:|---|
| `wf07-pooled-analysis.json` | 104781 | `ea15ff1d63763cfa835009f45ed59781cb71abe965a206361ddc0c8a6411401e` |
| `wf07-pooled-summary.md` | 1978 | `09967512bdcd1e3acca0c856ee3bb53d5411bd9d5d75f2edb1ca0d03ecf749b1` |

The source WF-07 evaluations persisted in PostgreSQL remain the authoritative immutable experiment records. This directory contains the deterministic pooled analysis derived from their archived event-level exports.
