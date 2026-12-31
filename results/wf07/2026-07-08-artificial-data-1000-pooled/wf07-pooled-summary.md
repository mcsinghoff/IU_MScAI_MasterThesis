# WF-07 Pooled Final Analysis

Events: **800**  
Protocol: `TEMPORAL_HOLDOUT_FROZEN_MEMORY`  
Bootstrap: **1000** paired cluster iterations, seed `20260902`

## Primary pooled result

| Metric | Baseline | Treatment | Difference (T-B) | 95% CI |
|---|---:|---:|---:|---:|
| Strict macro-F1 | 0.670446 | 0.845499 | 0.175053 | [0.150685, 0.197474] |
| Strict accuracy | 52.00% | 71.75% | 19.75% | [0.167500, 0.225000] |
| Manual-review rate | 46.50% | 27.38% | -19.13% | [-0.220000, -0.160000] |
| Malicious recall | 100.00% | 97.73% | -2.27% | [-0.041677, -0.006803] |
| Unsafe malicious FNR | 0.00% | 0.00% | 0.00% | [0.000000, 0.000000] |
| Benign FPR | 2.44% | 1.42% | -1.02% | [-0.020165, -0.002062] |

## Paired comparison

- Both correct: **409**
- Baseline-only correct: **7**
- Treatment-only correct: **165**
- Both incorrect/abstained: **219**
- Net corrected events: **158**
- Exact McNemar two-sided p: **2.722841e-40**

## Temporal replication

| Month | n | Baseline F1 | Treatment F1 | Delta | Baseline review | Treatment review |
|---|---:|---:|---:|---:|---:|---:|
| 2026-07-01 | 400 | 0.683888 | 0.861059 | 0.177171 | 45.25% | 24.75% |
| 2026-08-01 | 400 | 0.656548 | 0.828969 | 0.172421 | 47.75% | 30.00% |

## Memory exposure (descriptive)

- Memory-hit events: **560**
- No-hit events: **240**
- Distinct memories: **18**
- Exact source-content duplicate hits: **0**

Memory-hit subgroups are descriptive because retrieval is a post-assignment mechanism.

## Reproducibility

- `results\wf07\2026-07-artificial-data-1000\wf07-evaluation-2-613cbff51fedaa524925b0e91d471cff.json`: SHA-256 `f85a0015f6c29db0246be13aa26705affb3943e0de4c267098995af2b24e042d`, evaluation ID 2
- `results\wf07\2026-08-artificial-data-1000\wf07-evaluation-3-da5160c0c74c404875d30e289c19941b.json`: SHA-256 `b53b60137f150d427ed8f5020e25a4900860e3630ea9d629722f9f17eab5979d`, evaluation ID 3

Pooled metrics are recomputed from all event rows; monthly F1 values are **not averaged**.
