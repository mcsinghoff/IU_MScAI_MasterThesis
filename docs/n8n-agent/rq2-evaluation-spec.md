# RQ2 Evaluation Specification

## Research question

What percentage of Azure Application Gateway WAF exclusion recommendations generated for independently confirmed false-positive OWASP CRS events pass the predefined technical-validity and narrowness criteria and are accepted by a qualified security expert without substantive modification?

## Unit of analysis

The immutable first WF-08 recommendation attempt for one independently confirmed false-positive event. Later attempts may support development or sensitivity analysis but are excluded from the primary metric.

## Eligibility

- the source prediction is immutable attempt 1;
- independent ground truth resolves to `FALSE_POSITIVE` through adjudication or unanimous ground-truth votes;
- `FEEDBACK` does not determine eligibility;
- recommendation generation occurs only after eligibility resolution.
- the primary evaluation snapshot is restricted to one explicitly selected `source_revision`, so development/smoke recommendations from other artifact revisions are excluded.

## Primary success criterion

A reviewed generated recommendation is successful only if it:

1. has `technical_validation_status = PASS`;
2. receives `PASS` for technical correctness;
3. receives `PASS` for resolving the false positive;
4. receives `PASS` for narrowness;
5. receives `PASS` for security preservation;
6. receives `PASS` for evidence support; and
7. is accepted unchanged or with only minor modification.

The primary result is the number of successful recommendations divided by all generated recommendations with the required number of expert reviews. A Wilson-score 95% confidence interval is reported.

The evaluation function filters recommendation attempt 1 by the selected `source_revision`; this revision is persisted in the immutable evaluation snapshot and input fingerprint.

## Secondary outcomes

- deterministic technical-validity rate;
- overbroad recommendation rate;
- potentially security-reducing recommendation rate;
- appropriate non-generation rate;
- distribution of `RECOMMEND_EXCLUSION`, `NO_EXCLUSION_RECOMMENDED` and `INSUFFICIENT_EVIDENCE`.

## Interpretation boundary

The evidence is technical and expert-assessed. It does not prove production safety. Controlled replay or policy testing would constitute a separate, stronger evidence level.
