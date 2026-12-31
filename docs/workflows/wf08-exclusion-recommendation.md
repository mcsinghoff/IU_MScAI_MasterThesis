# WF-08 — Azure WAF Exclusion Recommendation and RQ2 Evaluation

WF-08 is isolated from WF-00 through WF-07 and does not modify their files or runtime behavior.

## Purpose

The workflow implements the second research-question path: generation, deterministic validation, expert review and quantitative evaluation of Azure Application Gateway WAF managed-rule exclusion recommendations for independently confirmed false-positive cases.

## Generation

The generation path accepts one immutable attempt-1 triage result. PostgreSQL independently resolves the latest adjudication label or, if no adjudication exists, the configured minimum number of unanimous ground-truth labels. Only `FALSE_POSITIVE` cases proceed. `FEEDBACK` labels never establish RQ2 eligibility.

The workflow loads the exact context versions and validated memories used by the source prediction. It derives a deterministic Azure exclusion mapping from the WAF evidence: an explicit collection-and-selector `match_variable` is preferred; for canonical evaluation rows that store only the collection in `match_variable`, WF-08 may recover a syntactically safe selector from the leading `<selector>:` prefix of `match_value`. The WF-02 preliminary exclusion candidate is retained as contextual evidence but is not the source of the deterministic selector. The workflow then invokes the configured OpenAI model once with no tools and a strict output schema and validates the output outside the model.

WF-08 v1 permits only the current rule ID, current rule group, OWASP ruleset, and an exact selector or a deterministic trailing-wildcard prefix. `EqualsAny`, complete rule-group exclusions and complete ruleset exclusions are rejected. For Azure `*Values` match variables, the selector denotes the request attribute name whose value is excluded from inspection by the selected managed rule; it does not denote the literal request value. Azure exclusion selector operators apply to attribute names/selectors and cannot suppress only selected substrings (for example `SELECT` or `WITH`) within an otherwise inspected value. Request path is recorded as scope evidence but is not represented as native Azure managed-rule exclusion scope. For validation, WF-08 deterministically normalizes `request_uri` to its path component by removing query and fragment suffixes; the original request URI remains evidence. Bicep is rendered deterministically only after validation passes.

## Expert review

A Basic-Auth-protected JSON review queue returns immutable recommendations and Bicep candidates for a reviewer. A separate Basic-Auth-protected POST endpoint appends the structured review.

Expert reviews are append-only and versioned across five dimensions:

- technical correctness;
- resolution of the confirmed false positive;
- narrowness;
- preservation of security coverage;
- evidential support.

The reviewer also records an overall disposition. A new assessment is stored as a higher review version; the source recommendation is never edited.

## RQ2 evaluation

The primary analysis uses recommendation attempt 1 and the latest review per reviewer. It persists an immutable snapshot containing the predefined primary proportion, a Wilson 95% confidence interval, the overbroad count, the security-reducing count and the appropriate non-generation count. The cohort is additionally restricted to the explicitly selected `source_revision`, preventing recommendations from earlier development or smoke-test revisions from entering the final RQ2 snapshot.

## Safety boundary

WF-08 has no Azure deployment node, no Azure control-plane credential and no operation that modifies a WAF policy. The Bicep fragment is advisory and requires policy-scope review and the organization’s change-management process.

## Required placeholders before deployment

- `__POSTGRES_CREDENTIAL_ID__`
- `__OPENAI_CREDENTIAL_ID__`
- `__HTTP_BASIC_AUTH_CREDENTIAL_ID__`
- `__WF08_ARTIFACT_REVISION__`

The branch intentionally adds no live deployment helper and does not activate or publish the workflow.
