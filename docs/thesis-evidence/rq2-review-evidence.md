# RQ2 review evidence

## Snapshot identity

The snapshot 3 evidence is included in this repository.

- [Snapshot README](../../results/rq2/snapshot-3/README.md)
- [Executed verification record](../../results/rq2/snapshot-3/VERIFICATION.md)
- [Read-only snapshot verification SQL](../../results/rq2/snapshot-3/verify-snapshot-3.sql)

| Field | Value |
| --- | --- |
| Evaluation snapshot | `3` |
| Name | `WF08-RQ2-FINAL-JULY-AUGUST-2026` |
| Algorithm | `WF08_RQ2_V1` |
| Required reviewers per case | `1` |
| Created at, UTC | `2026-11-27 23:18:44.737029+00` |
| Input fingerprint | `eb6fe1825a64faf6fef46209c23ba04f` |
| Original verification date | 28 November 2026 |
| Source revision | `sha256:99774c862dd3ee993a8689964f0068aed509bf1c64f51a6d849f463ea162b43e` |

## Recorded outcomes

| Measure | Count | Interpretation |
| --- | ---: | --- |
| Frozen eligible events | 486 | After six prior development cases were excluded |
| Generated proposals | 395 | Denominator for proposal technical validity and acceptance |
| No exclusion recommended | 73 | Separate workflow outcome |
| Insufficient evidence | 18 | Separate workflow outcome |
| Automated technical validation passed | 395/395 | 100% passed the implemented deterministic checks |
| Accepted unchanged in review | 366/395 | Recorded human disposition |
| Accepted with minor modification | 4/395 | Recorded human disposition |
| Accepted subtotal | 370/395 | 93.67% recorded reviewer acceptance |
| Rejected proposals | 25/395 | 6.33% recorded reviewer rejection |
| Appropriate non-generation as recorded | 91/91 | Reviewer disposition; not an operational effectiveness test |
| 95% Wilson interval for acceptance | 90.82%–95.68% | Descriptive interval for 370/395; repeated scenarios may violate independence assumptions |

The final review combined 20 previously recorded reviews and 466 additional browser-table reviews. The imported CSV hash recorded in the historical verification is `6271269E28C46D61508A543688B641E9E7AFBC260524510D44EA4ED5D1E667C0`. The CSV itself is not in this package.

## Clarification of the measured construct

The researcher clarifies that the originally proposed five-criterion rubric was not used for the final assessment; the review was limited to technical acceptability. The historical evaluator and import code still use the corresponding criterion fields, and the historical documentation describes that encoding. Those field names must not be interpreted as measured dimensions or as evidence of deployment/replay tests.

The published thesis should therefore identify **automated technical validity** and **recorded acceptance in the technical review** separately. The stored acceptance count is unchanged; this clarification narrows its interpretation. It does not recalculate or overwrite the immutable snapshot.

The historical rejection-reason categories may be described as recorded interface choices if needed. They must not be presented as demonstrated rates of failed false-positive suppression or weakened attack protection. For example, a stored rejection reason about false-positive resolution does not establish a measured replay failure.
