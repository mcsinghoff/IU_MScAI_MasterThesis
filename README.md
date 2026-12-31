# WAF event triage with analyst feedback

This repository accompanies a master's thesis in Artificial Intelligence at IU International University of Applied Sciences. It contains an n8n research prototype for interpreting OWASP Core Rule Set matches from Azure Application Gateway WAF, the database queries behind it and the evidence used to assess the results.

## Start with the evidence

| Question | What the repository contains |
| --- | --- |
| Does validated memory improve event classification? | [July and August exports and pooled analysis](results/wf07/README.md), including the predictions needed to recompute the metrics |
| How did an expert assess the proposed exclusions? | [Snapshot 3](results/rq2/snapshot-3/README.md) with the recorded review of 486 cases, [verification record](results/rq2/snapshot-3/VERIFICATION.md) and [read-only SQL](results/rq2/snapshot-3/verify-snapshot-3.sql) |
| What can be verified independently? | [Evidence index](docs/thesis-evidence/README.md), [provenance and limits](docs/thesis-evidence/provenance-and-limits.md) and [environment details](docs/thesis-evidence/environment-and-versions.md) |

The benchmark has 1,000 synthetic events. The first 200 supplied feedback for a frozen snapshot of 18 validated memory items. Both conditions processed the same 400 July and 400 August events. Over the combined 800 held-out events, strict macro-F1 was 0.670446 with memory disabled and 0.845499 with the snapshot.

## Recalculate the pooled metrics

Use Node.js 24 and run the following command from the repository root in Bash. It reads two archived exports and writes a new analysis to an ignored local directory. It needs no database, cloud credentials or model calls.

```bash
node tools/wf07-pooled-analysis.mjs --out-dir .local/pooled --bootstrap-iterations 1000 --bootstrap-seed 20260902 --minimum-group-size 20 results/wf07/2026-07-artificial-data-1000/*.json results/wf07/2026-08-artificial-data-1000/*.json
```

Compare the metrics with the [pooled manifest](results/wf07/2026-07-08-artificial-data-1000-pooled/MANIFEST.md). The original manifests record byte-level checksums for the archived exports. The [evidence checksums](docs/thesis-evidence/SHA256SUMS) cover the accompanying release documents.

## Inspect the implementation

- [Workflow definitions](n8n/workflows/) and [standalone SQL](infra/database/queries/README.md) implement the processing steps. The exclusion workflow produces proposals for human review. It does not deploy changes to a WAF.
- [Synthetic CSV examples](n8n/test-data/) and [demo context](knowledge/README.md) exercise parsing and context selection. Their identifiers and endpoints are independent of the historical evaluation. They cannot recreate the complete experiment.
- [Review interfaces](docs/reproduce-review-frontends.md) and the [figure guide](docs/thesis-figure-plan.md) describe the researcher workflow. Reopening historical reviews requires separately retained data.

The code and infrastructure examples use placeholders. Supply your own configuration in a separate environment. Keep credentials, raw traffic, review exports and local diagnostics outside version control.

## License

The repository is distributed under the [MIT License](LICENSE).
