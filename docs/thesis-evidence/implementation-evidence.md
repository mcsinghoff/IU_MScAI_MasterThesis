# Implementation evidence for exclusion validation

The source links below point to the files included in this release. They identify implementation artifacts, not independent proof of operational security.

| Evidence | Location and purpose |
| --- | --- |
| WF-08 source | [08-exclusion-recommendation-and-review.json.gz.b64](../../n8n/workflows/08-exclusion-recommendation-and-review.json.gz.b64): authoritative compressed workflow definition |
| Materialization helper | [prepare-wf08-workflow.ps1](../../tools/prepare-wf08-workflow.ps1): makes the workflow JSON inspectable |
| Output contract | [waf-exclusion-recommendation.schema.json](../../n8n/schemas/waf-exclusion-recommendation.schema.json): structured model-output schema |
| Deterministic validation stage | WF-08 Code node **Validate Recommendation and Render Bicep**: checks event-derived rule, rule group, ruleset, request attribute, selector, operator, broad exclusions, and required explanatory fields |
| Eligibility stage | WF-08 node **Validate Eligibility and Build Context**: constructs the eligible source case before inference |
| Focused implementation checks | [wf08-exclusion-recommendation.test.mjs](../../n8n/tests/wf08-exclusion-recommendation.test.mjs): source/graph/schema and workflow-code checks; not an Azure traffic-replay experiment |
| Workflow documentation | [WF-08 documentation](../../docs/workflows/wf08-exclusion-recommendation.md) |
| Frozen recommendation batch | [WF-09 documentation](../../docs/workflows/wf09-rq2-exclusion-batch.md) and [migration 017](../../infra/database/migrations/017_wf09_rq2_exclusion_batch.sql) |

The validator rejects unsupported/broad options such as `EqualsAny` and whole-group/ruleset disabling. It does not treat the request path as a native Azure exclusion scope. Required rationale/evidence/security-impact fields are checked for presence and contract conformance; this does not prove that their claims are true. A rendered Bicep fragment is a recommendation artifact. The workflow does not automatically deploy a WAF change.

The actual RQ2 execution is tied to the stored WF-08 and batch-runner fingerprints in [E04](rq2-cohort-provenance.json). An implementation link and a runtime fingerprint serve different traceability purposes and should both be retained.
