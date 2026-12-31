# Environment and version evidence

## Recorded experiment configuration

The RQ1 values below come from the researcher's SQL output, cross-checked against the archived evaluation snapshots. See [E02](rq1-evaluation-snapshots.json) for full parameters and fingerprints.

| Component | Recorded value | Evidence and interpretation |
| --- | --- | --- |
| Provider | OpenAI | Both baseline and treatment snapshots |
| RQ1 model identifier | `gpt-5.5` | Recorded name; a dated provider snapshot was not recorded |
| RQ1 model version | `null` | Do not invent a version or claim future API calls will reproduce the same responses |
| RQ1 prompt | `waf-triage-v1` | Same in all four held-out runs |
| Reasoning effort | `medium` | Frozen run configuration |
| Text verbosity | `medium` | Frozen run configuration |
| Sampling settings | Not established by these outputs | Do not infer a temperature of zero |
| Evaluation protocol | `TEMPORAL_HOLDOUT_FROZEN_MEMORY` | Evaluations 2 and 3 |
| Baseline memory protocol | `NONE` | Baseline retrieval count zero |
| Treatment memory protocol | `FROZEN_PRIOR_PERIOD` | 18-item snapshot, shared across July/August |
| Memory source | Run 1, `POST_HOC_FEEDBACK` | Completed memory-disabled source run; 208 feedback records, 18 reusable items |
| Memory snapshot fingerprint | `aa5c16237b4a67540985c624de8d15c9` | Recorded and actual fingerprints agree in both evaluations |
| Common-context fingerprint | `28071c318618beaecb4c6ee7e8f744e9` | Equal within both run pairs |
| Condition fingerprint | `d3649606b2e072a37f9cfd8b65f78f54` | Equal within both run pairs |
| Metric algorithm | `WF07_PAIRED_STRICT_ABSTENTION_V2` | Stored evaluation field |
| Protocol validation algorithm | `WF07_PROTOCOL_PROVENANCE_V2` | Stored protocol evidence |
| Pooled analysis algorithm | `WF07_POOLED_ANALYSIS_V1` | Existing pooled manifest |
| Bootstrap | 1,000 iterations, seed `20260902` | Recorded analysis configuration; not an inference seed |
| Database schema during RQ1 snapshot creation | Migrations 001–014 applied | Migration 014: 18 September; snapshots: 19 September 2026 |
| Database schema for final RQ2 batch | Migrations 001–017 applied | Migration 017 applied 8 November before batch creation |
| RQ2 ruleset version | `3.2` | Frozen batch definition |
| RQ2 WF-08 source revision | `sha256:99774c862dd3ee993a8689964f0068aed509bf1c64f51a6d849f463ea162b43e` | Frozen batch definition |
| RQ2 batch-runner revision | `sha256:6853c0bbd021be954f20ff86c18bfd6dd0cadffb13241f7f3f493fb3fb8bdd4c` | Frozen batch definition |

The 208 feedback records are not 208 unique source events; the source cohort contained 200 events. The `singleExpertCount` field is a resolver category, not an audit of human authorship or blinding. See [provenance and limits](provenance-and-limits.md).

## Declared Azure infrastructure

The table below records the infrastructure declared in Bicep. It is not a live Azure inventory or evidence of the exact software image running during the September experiment. The supplied SQL migration ledger establishes database migration timing, not n8n image history or the PostgreSQL server's patch release.

Sources: [main Bicep](../../infra/infrastructure/main.bicep), [environment parameters](../../infra/infrastructure/parameters/infrastructure.bicepparam), and [resource modules](../../infra/infrastructure/modules).

| Resource | Name or declared pattern | Purpose and configuration |
| --- | --- | --- |
| Deployment resource group | `N8N_INFRASTRUCTURE` | Research deployment target documented by the repository |
| Region | North Europe | Regional resource location |
| Container Apps environment | `cae-n8n-thesis-neu` | Runtime environment with Microsoft-managed networking |
| Container App | `ca-n8n-infrastructure` | n8n; declared image `docker.io/n8nio/n8n:2.18.5`; 0.5 vCPU; 1 GiB; 0–1 replicas |
| PostgreSQL Flexible Server | `psql-n8n-infrastructure-<suffix>` | Declared PostgreSQL 16; `Standard_B1ms`; 32 GiB; seven-day backups; HA disabled |
| Logical databases | `n8n`, `waf_triage` | n8n application state and separate research records |
| Key Vault | `kv-n8n-<suffix>` | Encryption key and database credentials; secrets are not reproduced here |
| User-assigned managed identity | `id-n8n-infrastructure-neu` | Access to required secrets |
| Storage account | `stn8n<suffix>` | `StorageV2`, `Standard_LRS` |
| Azure Files share | `n8ndata` | 5 GiB quota; mounted at `/home/node/.n8n` |
| Log Analytics workspace | `log-n8n-infrastructure-neu` | 30-day retention; declared 0.1 GiB/day ingestion cap |
| Container Apps initialization job | `job-waf-db-init-infrastructure` | `postgres:16-alpine`; 0.25 vCPU; 0.5 GiB; database bootstrap |

The initialization job alone does not establish that all later migrations were applied; the [database ledger](database-migrations.csv) supplies that evidence. The HTML review surfaces are served by the workflow/browser tooling and do not require a separate Azure Static Web App in this declared architecture. Runtime inference uses the OpenAI API; this infrastructure does not declare an Azure OpenAI model deployment. The upstream Azure WAF is the research scenario's source/control target, not a resource created by this n8n infrastructure definition.
