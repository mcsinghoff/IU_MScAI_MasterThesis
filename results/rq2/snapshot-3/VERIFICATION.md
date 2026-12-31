# Verification record — final RQ2 evaluation snapshot 3

**Status:** Reproducibility checks completed and passed.
**Date of local execution:** 2026-11-28.
**Evidence source:** Researcher-supplied output of `results/rq2/snapshot-3/verify-snapshot-3.sql`, run with `psql -X -v ON_ERROR_STOP=1` against the authoritative PostgreSQL database. The assistant reviewed the supplied output and did **not** connect to PostgreSQL or independently execute these queries.

## Identity

| Check | Observed |
|---|---|
| Snapshot ID | `3` |
| Evaluation name | `WF08-RQ2-FINAL-JULY-AUGUST-2026` |
| Algorithm | `WF08_RQ2_V1` |
| Minimum reviewers | `1` |
| Source revision | `sha256:99774c862dd3ee993a8689964f0068aed509bf1c64f51a6d849f463ea162b43e` |
| Input fingerprint | `eb6fe1825a64faf6fef46209c23ba04f` |
| Snapshot created at (UTC, database output) | `2026-11-27 23:18:44.737029+00` |
| Snapshot verification | SQL transaction completed with `COMMIT` and no query error |

## Frozen cohort and snapshot reconciliation

| Metric | Observed | Required |
|---|---:|---:|
| Frozen batch cases | 486 | 486 |
| First-attempt source-revision cases | 486 | 486 |
| Batch items missing from revision | 0 | 0 |
| Revision items not in batch | 0 | 0 |
| Snapshot cases | 486 | 486 |
| Reviewed cases | 486 | 486 |
| Cases with reviewer count other than one | 0 | 0 |
| Exclusion proposals | 395 | 395 |
| Technical-pass proposals | 395 | 395 |
| No exclusion recommended | 73 | 73 |
| Insufficient evidence | 18 | 18 |
| Recomputed primary denominator | 395 | 395 |
| Recomputed primary success count | 370 | 370 |

## Aggregate statistical outputs

| Metric | Observed |
|---|---:|
| Primary success count | 370 |
| Primary denominator | 395 |
| Primary success proportion | `0.93670886075949367089` = 93.67% |
| Wilson 95% lower | `0.9082395071608393334954748329004529882511120419003618108` |
| Wilson 95% upper | `0.9567658536662569866880108347403372909591605662157201202` |
| Overbroad as recorded | 0 |
| Security-preservation FAIL as recorded | 3 |
| Non-generation denominator | 91 |
| Appropriate non-generation | 91 |

## Review disposition counts

| Recommendation status | Expert disposition | Count |
|---|---|---:|
| `INSUFFICIENT_EVIDENCE` | `APPROPRIATE_NON_GENERATION` | 18 |
| `NO_EXCLUSION_RECOMMENDED` | `APPROPRIATE_NON_GENERATION` | 73 |
| `RECOMMEND_EXCLUSION` | `ACCEPT_MINOR_MODIFICATION` | 4 |
| `RECOMMEND_EXCLUSION` | `ACCEPT_UNCHANGED` | 366 |
| `RECOMMEND_EXCLUSION` | `REJECT_TECHNICAL` | 21 |
| `RECOMMEND_EXCLUSION` | `REJECT_UNSUPPORTED` | 4 |

## Rejection reason consistency (critical)

| Check | Result |
|---|---:|
| Rejected proposals | **25** |
| Technical correctness FAIL | **3** |
| False-positive resolution FAIL | **18** |
| Narrowness FAIL | **0** |
| Security preservation FAIL | **3** |
| Evidence support FAIL | **1** |
| Rejected with **no** FAIL criterion | **0** |
| Rejected with **exactly one** FAIL criterion | **25** |
| Rejected with **multiple** FAIL criteria | **0** |

All 25 rejected proposals have exactly one recorded failed criterion, so criterion counts form mutually exclusive *recorded* categories. This follows the simplified form's single-choice rejection mapping and must not be interpreted as five separately elicited ratings. Coarse `REJECT_TECHNICAL`/`REJECT_UNSUPPORTED` dispositions are not identical to the criterion-level categories.

## Reporting restrictions

- These are expert-reviewed outcomes on an **artificial WAF event benchmark**, not an empirical production rollout.
- A single expert performed quality review. No inter-rater agreement was measured.
- The evaluation selection and acceptance rules are defined in `docs/n8n-agent/rq2-evaluation-spec.md`.
- Never commit the raw review CSV, browser backup, request payloads, sensitive identifiers, or credentials to Git.
- The original database evaluation snapshot #3 remains authoritative and immutable; this file is a user-provided aggregate audit record only.
