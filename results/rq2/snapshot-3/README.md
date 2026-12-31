# RQ2 final expert assessment — evaluation snapshot 3

> Research evidence package prepared from the user-reported outputs of the immutable PostgreSQL evaluation, **not** from a database connection by this documentation change. Do not treat this Markdown document as the authoritative source of data; `waf_triage.public.exclusion_recommendation_evaluation` remains authoritative.

## Identity and provenance

| Field | Value |
|---|---|
| Research question | RQ2 — Azure WAF exclusion recommendation quality |
| Frozen WF-09 batch | `RQ2-FINAL-JULY-AUGUST-2026` |
| WF-07 evaluation IDs | `2,3` |
| Excluded development event IDs | `210,265,298,316,343,357` |
| WF-08 source revision | `sha256:99774c862dd3ee993a8689964f0068aed509bf1c64f51a6d849f463ea162b43e` |
| Database evaluation snapshot ID | `3` |
| Evaluation algorithm | `WF08_RQ2_V1` |
| Minimum reviewers per case | `1` |
| Final generated recommendation attempt | `1` |
| New review CSV | `RQ2_Recommendation_Table_466_reviews.csv` (held locally, NOT checked in) |
| New review CSV SHA-256 | `6271269E28C46D61508A543688B641E9E7AFBC260524510D44EA4ED5D1E667C0` |
| Prior recorded reviews | `20` |
| Newly imported reviews | `466` |
| Review coverage | `486/486` |
| Database provenance check | `466` review comments matched the exact new-review CSV hash |
| Evaluation creation status | `CREATED` |

The repository's WF-07 archive identifies the parent July/August evaluation as part of the **artificial 1,000-event benchmark**. These results must not be presented as live/production WAF exclusions or a representative random sample of independently occurring production incidents. The unit is a frozen event-level recommendation, not an independent campaign or policy deployment.

## Verified user-provided aggregate output

| Measure | Count / value |
|---|---:|
| Frozen eligible cases | 486 |
| Generated exclusions (`RECOMMEND_EXCLUSION`) | 395 |
| `NO_EXCLUSION_RECOMMENDED` | 73 |
| `INSUFFICIENT_EVIDENCE` | 18 |
| Deterministic technical PASS among generated | 395 / 395 (100%) |
| Expert accepted unchanged | 366 |
| Expert accepted minor modification | 4 |
| Primary successes | 370 / 395 |
| **Primary success proportion** | **93.6709%** |
| **95% Wilson score interval** | **[90.82395%, 95.67659%]** |
| Rejected proposals | 25 / 395 (6.3291%) |
| Overbroad as recorded | 0 / 395 |
| Security-preservation FAIL as recorded | 3 / 395 |
| Appropriate non-generation | 91 / 91 |

### Disposition counts (single-reviewer snapshot)

| Recommendation status | Review disposition | Count |
|---|---|---:|
| `RECOMMEND_EXCLUSION` | `ACCEPT_UNCHANGED` | 366 |
| `RECOMMEND_EXCLUSION` | `ACCEPT_MINOR_MODIFICATION` | 4 |
| `RECOMMEND_EXCLUSION` | `REJECT_TECHNICAL` | 21 |
| `RECOMMEND_EXCLUSION` | `REJECT_UNSUPPORTED` | 4 |
| `NO_EXCLUSION_RECOMMENDED` | `APPROPRIATE_NON_GENERATION` | 73 |
| `INSUFFICIENT_EVIDENCE` | `APPROPRIATE_NON_GENERATION` | 18 |

### Recorded criterion-level FAIL counts among the 25 rejected proposals

| Criterion | Cases recorded FAIL |
|---|---:|
| Resolves the false-positive match | 18 |
| Technical correctness | 3 |
| Security preservation | 3 |
| Evidence support | 1 |
| Narrowness | 0 |

**Overlap check completed (2026-11-28):** the researcher executed `verify-snapshot-3.sql` against the authoritative database and supplied the output. All **25** rejected recommendations had **exactly one** recorded FAIL criterion; **0** had no failure flag and **0** had multiple flags. Thus the five criterion-level categories are mutually exclusive **as recorded by the simplified single-reviewer form**. Database labels `REJECT_TECHNICAL` and `REJECT_UNSUPPORTED` each aggregate multiple UI reasons, so disposition counts must not be mistaken for criterion-level counts. The verification record is archived in `VERIFICATION.md`.

## Evaluation semantics and limitations

- Predefined primary numerator: deterministic PASS and five `PASS` expert criteria and disposition `ACCEPT_UNCHANGED` or `ACCEPT_MINOR_MODIFICATION`. Primary denominator: all generated recommendations meeting the minimum reviewer count, here 395. Source: `docs/n8n-agent/rq2-evaluation-spec.md` and migration `016_wf08_evaluation_revision_cohort.sql`.
- Expert assessments used a **single reviewer** and simplified dropdown. `CORRECT`/`MINOR_CHANGE` were mechanically expanded to five PASS values; an incorrect choice set one corresponding FAIL and other fields to NOT_ASSESSABLE. These are **not five independently collected rubric answers**. No inter-rater reliability can be estimated from these review records.
- Prior `FALSE_POSITIVE` ground truth should be traced to its **independent source adjudication/ground-truth votes**. Recommendation review, which displayed the output, is *not* an independent re-labeling of the underlying request.
- A 95% Wilson binomial interval is the evaluator's prescribed descriptive interval. Its nominal coverage relies on sampling/independence assumptions that may not hold for repeated CRS rule/selector/application patterns; the frozen event cohort was intentionally not deduplicated.
- Zero `overbroadCount` means **none was marked overbroad** in these expert reviews; it does not demonstrate zero overbroad proposals in production.
- All 91 non-generation decisions were *judged appropriate by this reviewer*; these are not independently replay-proven negatives.
- Technical pass validates allowed Azure managed-rule exclusion structure; it does not test behavior against real traffic or prove a deployed change is secure. No WAF exclusions were applied.
- The snapshot is source-revision-filtered but not batch-ID-filtered by the evaluation function. Its observed 486 first-attempt revision records matched the verified 486-item batch. Recheck this alignment before any reproduction.
- The 466-row review CSV and backup may hold request details; retain privately with hash and access controls, not in Git.

## Reproduction and follow-up

1. Preserve the user-downloaded 466-review CSV and browser JSON backup **outside Git**, along with the SHA-256 hash above; do not reimport.
2. Execute `verify-snapshot-3.sql` **read-only** against `waf_triage` (e.g. `psql -X -v ON_ERROR_STOP=1 -h "$server" -U waf_triage_agent -d waf_triage -f .\results\rq2\snapshot-3\verify-snapshot-3.sql`). It prints the snapshot identity, aggregated metrics, reviewer coverage, and rejection-overlap consistency.
3. The 2026-11-28 executed verification is summarized in `VERIFICATION.md`. For additional independent reproduction, rerun the read-only verification script and compare outputs. Do not rerun WF-08/WF-09 or alter append-only reviews.
4. For wording of Results, Discussion and Threats to Validity, see `results-and-discussion-draft.md`; it is a draft, not a finalized thesis manuscript.

## Related source of truth

- `research_question/final_measurable_research_questions.md`
- `docs/n8n-agent/rq2-evaluation-spec.md`
- `docs/workflows/wf08-exclusion-recommendation.md`
- `docs/workflows/wf09-rq2-exclusion-batch.md`
- `infra/database/migrations/015_wf08_exclusion_recommendation.sql`
- `infra/database/migrations/016_wf08_evaluation_revision_cohort.sql`
- `results/wf07/README.md`
