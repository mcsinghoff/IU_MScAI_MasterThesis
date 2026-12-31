# Design and Experimental Evaluation of an LLM-based Agent for OWASP CRS WAF Triage Using Analyst-Validated-Memory

**Merlin Cornelius Singhoff** · Master's thesis in Applied Artificial Intelligence · IU International University of Applied Sciences · 2026

[Thesis evidence index](docs/thesis-evidence/README.md) · [Classification results](results/wf07/2026-07-08-artificial-data-1000-pooled/wf07-pooled-summary.md) · [Exclusion review](docs/thesis-evidence/rq2-review-evidence.md) · [Recalculate RQ1](#recalculate-the-rq1-results)

This thesis uses Design Science Research to build and evaluate a large language model (LLM) agent for **post-detection triage**. The agent interprets individual OWASP Core Rule Set (CRS) matches exported from the Azure Application Gateway web application firewall (WAF). A single request can trigger several matches before the firewall decides whether to block it.

In [synthetic event 207](docs/thesis-evidence/illustrative-cases.md), rule `941130` matched `base64` in a PNG upload. Without memory, the agent requested manual review. With a stored fact confirming that the endpoint accepts encoded images, the same model correctly classified the upload as benign.

## How the prototype works

The [n8n workflows](n8n/workflows/) store initial predictions and supporting evidence in [PostgreSQL](infra/database/queries/README.md). Analysts record feedback separately, preserving each original decision for scoring. See Table 6 for the workflow list and Appendix A for screenshots.

| Thesis reference | Workflow responsibilities | Repository evidence |
| --- | --- | --- |
| §§3.1.4–3.1.5 · Figure B | WF-00 checks connectivity. WF-01 imports events. WF-05 loads application context. | [Architecture](docs/n8n-agent/architecture.md) · [Event schema](n8n/schemas/normalized-waf-event.schema.json) |
| §§3.1.5–3.1.6 · Figure C | WF-02 classifies an event. WF-03 collects feedback. WF-04 stores reusable knowledge. | [Prompt](n8n/prompts/waf-triage-v1.system.md) · [Memory retrieval](infra/database/queries/wf02/retrieve-validated-memories-path-v2.sql) · [Review interfaces](docs/reproduce-review-frontends.md) |
| §§3.1.8–3.1.9 · Table 8 | WF-06 runs both configurations. WF-07 pairs and scores their predictions. | [Run settings](docs/thesis-evidence/environment-and-versions.md) · [Evaluation snapshots](docs/thesis-evidence/rq1-evaluation-snapshots.json) |
| §§3.1.7 and 3.4.3 · Figure D | WF-09 runs the batch. WF-08 generates and validates exclusion proposals for expert review. | [Batch workflow](docs/workflows/wf09-rq2-exclusion-batch.md) · [Validation and Bicep generation](docs/thesis-evidence/implementation-evidence.md) |

## RQ1 · How did access to memory affect strict macro-F1?

The benchmark contains **1,000 synthetic events**. Feedback after a memory-disabled run on 200 June events yielded 18 reusable facts. Both configurations used the same model, prompt and static context to classify the same 800 held-out events. Only the treatment could retrieve matching facts. The snapshot stayed fixed across July and August, with no model retraining.

```mermaid
flowchart TD
    E["800 held-out events<br/>400 in July and 400 in August"] --> B["Baseline<br/>Memory disabled"]
    E --> T["Treatment<br/>Memory enabled"]
    M["18 facts from feedback<br/>on 200 June events"] -->|Retrieve matches| T
    B --> P["Score each pair against<br/>the same reference label"]
    T --> P
```

[Predefined scenario rules](infra/database/diagnostics/apply-synthetic-evaluation-ground-truth-v1.sql) assigned the reference labels independently of the model. In the exports, `TRUE_POSITIVE` denotes malicious activity and `FALSE_POSITIVE` denotes benign activity that triggered the WAF. Strict macro-F1 is the mean of the malicious and benign F1 scores. A referral (`NEEDS_MANUAL_REVIEW`) counts as a missed automatic classification.

| Pooled results · Tables 12–13 | Baseline | Frozen memory |
| --- | ---: | ---: |
| **Strict macro-F1** | **0.670446** | **0.845499** |
| Strict accuracy | 52.00% | 71.75% |
| Referred for manual review | 372 / 800 (46.50%) | 219 / 800 (27.38%) |
| Strict malicious recall | 308 / 308 (100%) | 301 / 308 (97.73%) |
| Malicious events classified as benign | 0 / 308 | 0 / 308 |

**Strict macro-F1 increased by 0.175053** (paired cluster bootstrap 95% CI 0.150685–0.197474). With memory, the agent correctly classified 273 of 492 benign events, up from 108. Seven malicious events shifted from correct classification to manual review. [Event 317](docs/thesis-evidence/illustrative-cases.json) illustrates this trade-off.

## RQ2 · What share of proposed exclusions passed validation and expert review?

An exclusion proposal specifies which request field a particular WAF rule would skip. The workflow generates a Bicep fragment for review and never applies it. The study selected events by their reference labels, independently of the agent's predictions. Excluding [six development cases](docs/thesis-evidence/rq2-cohort-provenance.md) left 486 of the 492 benign events.

```mermaid
flowchart TD
    C["486 eligible events"] --> P["Exclusion proposed<br/>395 events"]
    C --> N["No exclusion recommended<br/>73 events"]
    C --> I["Insufficient evidence<br/>18 events"]
```

| Expert decision · Table 19 | Proposals | Share |
| --- | ---: | ---: |
| Accepted unchanged | 366 | 92.66% |
| Accepted with editorial changes only | 4 | 1.01% |
| Rejected | 25 | 6.33% |

All 395 proposals passed the automated technical checks. A single expert accepted **370 of 395 (93.67%)** unchanged or with editorial revisions only (Wilson 95% CI 90.82%–95.68%). The reviewer agreed with all 91 decisions to withhold a proposal. [Snapshot 3](results/rq2/snapshot-3/README.md) counts those separately.

## Recalculate the RQ1 results

From the repository root, run the [pooled analysis](tools/wf07-pooled-analysis.mjs) in Bash or Git Bash with Node.js 24. It reads the [July and August exports](results/wf07/README.md) locally and requires no credentials, database or model calls.

```bash
node tools/wf07-pooled-analysis.mjs \
  --out-dir .local/pooled \
  --bootstrap-iterations 1000 --bootstrap-seed 20260902 --minimum-group-size 20 \
  results/wf07/2026-07-artificial-data-1000/*.json \
  results/wf07/2026-08-artificial-data-1000/*.json
```

Compare `.local/pooled/wf07-pooled-summary.md` with the [archived summary](results/wf07/2026-07-08-artificial-data-1000-pooled/wf07-pooled-summary.md). See the [analysis manifest](results/wf07/2026-07-08-artificial-data-1000-pooled/MANIFEST.md) for settings and the [evidence checksums](docs/thesis-evidence/SHA256SUMS) for file integrity.

## Scope and limitations

- **Inference.** The [sample events](n8n/test-data/) and [demo context](knowledge/) illustrate the input format. Repeating the original model calls requires the full inputs and memory snapshot, which are outside this repository.
- **Expert review.** The [RQ2 verification record](results/rq2/snapshot-3/VERIFICATION.md) documents the counts. Rerunning the [SQL checks](results/rq2/snapshot-3/verify-snapshot-3.sql) requires the private research database.
- **Interpretation.** The [provenance records](docs/thesis-evidence/provenance-and-limits.md) do not establish independent human approval of every memory item. Synthetic scenarios and a single reviewer limit generalization. The study measured neither analyst time savings nor the effects of deploying exclusions.

When citing this repository, include the commit SHA and the relevant [evidence IDs](docs/thesis-evidence/README.md). Code and documentation are available under the [MIT License](LICENSE).
