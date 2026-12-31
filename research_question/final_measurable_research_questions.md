# Measurable Master Thesis Research Questions

## RQ1 — Paired classification effect

**What is the paired difference in strict macro-F1 between the memory-enabled LLM-based OWASP CRS WAF triage configuration and the otherwise equivalent memory-disabled baseline?**

Primary measure: `strict_macro_f1_treatment - strict_macro_f1_baseline`.

The unsafe false-negative rate for malicious events is retained as a separate security-relevant guardrail and must be reported alongside the primary effect. It is not part of the wording of RQ1.

Supporting measures: class-specific precision, recall and F1; unsafe false-negative rate; manual-review rate; paired confusion matrices; exact McNemar test; and paired cluster-bootstrap 95% confidence intervals.

The numerical answer to RQ1 is the observed paired strict macro-F1 difference together with its 95% confidence interval. The security interpretation must additionally disclose whether the memory-enabled configuration increased the unsafe false-negative rate.

## RQ2 — Azure WAF exclusion-recommendation quality

**What percentage of Azure Application Gateway WAF exclusion recommendations generated for independently confirmed false-positive OWASP CRS events pass the predefined technical-validity and narrowness criteria and are accepted by a qualified security expert without substantive modification?**

Primary numerator: attempt-1 `RECOMMEND_EXCLUSION` outputs that pass deterministic validation, receive `PASS` on technical correctness, false-positive resolution, narrowness, security preservation and evidence support, and receive `ACCEPT_UNCHANGED` or `ACCEPT_MINOR_MODIFICATION`.

Primary denominator: all attempt-1 `RECOMMEND_EXCLUSION` outputs with at least the predefined minimum number of expert reviews.

Secondary measures: deterministic technical-pass rate, overbroad rate, security-reducing rate, appropriate non-generation rate, and a Wilson-score 95% confidence interval for the primary percentage.

Expert acceptance does not establish autonomous production safety; WF-08 never deploys a WAF policy change.
