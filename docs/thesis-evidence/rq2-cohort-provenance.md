# RQ2 cohort selection and chronology

Source: researcher-supplied SQL results received on 12 December 2026. All timestamps below are **UTC**. The unchanged supplied rows are retained in [source-sql-results.txt](source-sql-results.txt); normalized records and full revision fingerprints are in [rq2-cohort-provenance.json](rq2-cohort-provenance.json).

## Cohort accounting

| Step | Events |
| --- | ---: |
| Reference-benign events in frozen WF-07 evaluations 2 and 3 | 492 |
| Previously used WF-08 development events excluded | 6 |
| Final frozen RQ2 cohort | 486 |

**492 − 6 = 486.** Cases were retained at event level; this exclusion is not semantic deduplication by CRS rule, selector, or application pattern.

## Prior development activity

| Event ID | Synthetic event timestamp | First recorded development output | Last recorded development output |
| --- | --- | --- | --- |
| 210 | 2026-07-01 17:38:14 | 2026-11-07 17:30:28.916863 | 2026-11-07 17:30:28.916863 |
| 265 | 2026-07-06 00:09:16 | 2026-11-07 18:09:45.775171 | 2026-11-07 18:09:45.775171 |
| 298 | 2026-07-08 13:05:42 | 2026-11-07 18:14:11.248589 | 2026-11-07 18:14:11.248589 |
| 316 | 2026-07-09 22:59:52 | 2026-11-07 18:22:33.576384 | 2026-11-07 18:22:33.576384 |
| 343 | 2026-07-12 01:16:18 | 2026-11-07 18:31:01.071033 | 2026-11-07 18:31:01.071033 |
| 357 | 2026-07-13 03:12:34 | 2026-11-07 18:53:25.696469 | 2026-11-07 18:53:25.696469 |

The supported common exclusion reason is **prior use during WF-08 development**, which exposed these examples before the final evaluation cohort was frozen. All six belong to APP-002 and CRS rule 942100 (`REQUEST-942-APPLICATION-ATTACK-SQLI`). The supplied aggregate records do not specify an individual bug or debugging purpose for each event, so no such reason is invented here.

## Frozen final batch

| Field | Recorded value |
| --- | --- |
| Batch ID | 1 |
| Batch name | `RQ2-FINAL-JULY-AUGUST-2026` |
| Excluded event IDs | 210, 265, 298, 316, 343, 357 |
| Created | 2026-11-08 10:44:07.297341 UTC |
| Started | 2026-11-08 10:44:07.297341 UTC |
| Completed | 2026-11-10 10:02:48.669881 UTC |
| Expected cases | 486 |
| OWASP ruleset version | 3.2 |

The six recorded development outputs precede creation/start of the final batch. The exclusions were therefore present in the frozen batch definition before final batch processing. These records establish that ordering; they do not establish the exact earlier time when the researcher first decided on each exclusion.

The database's immutable batch-definition mechanism is implemented in [migration 017](../../infra/database/migrations/017_wf09_rq2_exclusion_batch.sql), with cohort selection described in the [WF-09 documentation](../../docs/workflows/wf09-rq2-exclusion-batch.md).
