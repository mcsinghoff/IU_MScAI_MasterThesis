# Organization Context

## Organization identifier

`ORG-001`

## Security and application landscape

- This synthetic organization provides a local example of a WAF context package.
- Internet-facing application traffic is protected by Azure Application Gateway Web Application Firewall (WAF).
- WAF inspection uses the OWASP Core Rule Set (CRS) 3.2 family represented in the thesis dataset.
- The included CSV fixtures illustrate the Log Analytics format.
- The identifiers in this demo do not map to the archived evaluation.

## WAF operating principles

- A WAF rule match or block is evidence that a CRS condition matched; it is not by itself proof that the underlying request is malicious.
- Triage decisions must distinguish true-positive attacks from benign requests that triggered CRS rules.
- WAF exclusions are recommendations only and require human analyst review before any operational implementation.
- Broad disabling of a CRS rule or rule family must not be recommended without application-specific evidence.
- Uncertain or security-relevant cases should remain reviewable rather than being silently treated as benign.

## Known organization-wide benign behaviours

No organization-wide benign payload pattern is approved as static baseline knowledge at this stage of the experiment.

## Security guardrails

- Never infer that a request is safe solely because similar traffic occurred previously.
- Never infer maliciousness solely from a WAF match or block action.
- Never recommend broad disabling of a CRS rule family without application-specific evidence.
- Proposed exclusions require human review and must not be applied automatically by the thesis artifact.
- Analyst-learned facts created during an experiment belong in PostgreSQL validated memory and must not be copied back into this static baseline during the same experiment.

## Notes

This context deliberately contains only pre-experiment organizational facts that are relevant to WAF triage. Application-specific facts belong under `knowledge/applications/`; listener-specific facts belong under `knowledge/listeners/`; analyst feedback belongs in PostgreSQL validated memory.
