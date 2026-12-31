# Experimental Evaluation Specification

## Primary research question

Does persistent analyst-validated memory learned from an earlier time period improve LLM-based OWASP CRS WAF event triage on later held-out events compared with the same agent without persistent memory?

## Primary protocol: temporal holdout with frozen memory

### Adaptation period

- Month 1 of the three-month dataset.
- Predictions are persisted before analyst feedback.
- The primary adaptation implementation may therefore be a completed stateless (`memory_enabled = false`, protocol `NONE`) Month-1 run followed by post-hoc `FEEDBACK`; this source mode is recorded as `POST_HOC_FEEDBACK` when its validated reusable memory is frozen for later treatment runs.
- `ONLINE_ADAPTIVE` remains a valid alternative adaptation-source mode when Month-1 feedback/memory was created causally during the source run.
- Expert labels form ground truth; only explicitly reusable comments may become memory.
- Event-specific TP/FP labels are not copied into memory.

### Evaluation period

- Months 2 and 3.
- The exact same immutable event cohort is evaluated in both conditions.
- Memory and all other knowledge sources are frozen before evaluation starts.
- No Month-2/3 analyst feedback may influence either condition's persisted initial predictions.

### Condition A — baseline

- `memory_enabled = false`;
- same normalized events;
- same organization/application/listener context;
- same CRS and CVE knowledge snapshot;
- same model, prompt, and inference configuration;
- no analyst-derived persistent memory.

### Condition B — frozen-memory treatment

- `memory_enabled = true`;
- all non-memory conditions identical to Condition A;
- only memory versions frozen at the end of Month 1 may be retrieved;
- the immutable treatment memory definition records whether the Month-1 source was `ONLINE_ADAPTIVE` or `POST_HOC_FEEDBACK`; the source run itself is never rewritten to pretend memory was enabled when it was not.

Static context or CRS/CVE knowledge must not be added only to Condition B. Doing so would test combined context augmentation rather than isolate the effect of analyst memory.

## Experimental unit and pairing

The primary unit is one normalized WAF event. The baseline and treatment are paired by the exact same `event_id` and WF-06 sequence number.

Because exact or near-duplicate events may be dependent, WF-07 also reports:

- sensitivity results deduplicated by `content_hash` where available;
- paired cluster-bootstrap confidence intervals using `content_hash`, with `event_id` fallback.

A request/transaction-level sensitivity analysis should be added if a stable transaction identifier is available in the final dataset.

## Ground truth

Ground truth is independent from the prediction being scored.

Resolution order:

1. a conclusive latest `ADJUDICATION` label;
2. otherwise unanimous latest `GROUND_TRUTH` votes meeting the configured minimum vote count;
3. otherwise the event remains unresolved and final evaluation is blocked.

Ground-truth labels for final binary scoring are:

- `TRUE_POSITIVE` — malicious/attack event;
- `FALSE_POSITIVE` — benign event that triggered the WAF.

`NEEDS_MANUAL_REVIEW` is a valid model abstention but not a final binary ground-truth label.

Preferred human procedure:

- one qualified expert labels the full dataset if resources are limited;
- two qualified experts independently label a statistically useful subset;
- disagreements are adjudicated;
- report raw agreement and pairwise Cohen's kappa for the double-labeled subset.

## Prediction used for scoring

Only `triage_result.attempt_number = 1`, persisted before analyst feedback, is scored. Retries or later corrections never replace the initial prediction.

## Abstention handling

The model may return `NEEDS_MANUAL_REVIEW`.

WF-07 reports it separately as manual-review workload. For strict class metrics it counts as failure to automatically classify the actual class; it is not silently converted to TP or FP.

The malicious-event safety view is also reported:

- **unsafe false negative**: malicious ground truth predicted `FALSE_POSITIVE`;
- **safe-handling recall**: malicious ground truth predicted `TRUE_POSITIVE` or escalated to `NEEDS_MANUAL_REVIEW`.

## Primary metrics

- strict macro-F1 across malicious and benign classes;
- malicious-event precision;
- strict malicious-event recall;
- malicious-event unsafe false-negative rate;
- benign-event false-positive rate;
- paired confusion matrices.

## Secondary metrics

- manual-review rate and automatic coverage;
- automatic-decision accuracy;
- analyst corrections per 100 events;
- safe-handling recall;
- performance by month;
- performance by application, listener, and rule ID where sample sizes are sufficient;
- results on events with and without a treatment memory hit;
- exact-duplicate sensitivity analysis within the evaluation cohort;
- treatment-memory generalization sensitivity separating exact source duplicates from non-duplicate later events;
- input/output tokens and latency;
- optional model cost using an explicitly supplied contemporaneous price schedule.

## Paired statistical analysis

- exact McNemar test on paired strict correctness;
- paired non-parametric cluster bootstrap for confidence intervals of metric differences;
- report effect sizes and confidence intervals, not only p-values.

## Leakage controls

- preserve chronological order;
- freeze the adaptation/evaluation cutoff before analysis;
- freeze exact context, memory, CRS/CVE, model, prompt, and configuration versions;
- treatment memory sources must have timestamps, predate the evaluation-period start, and originate outside both evaluated runs in the primary protocol;
- do not expose evaluation labels/comments to either model before both predictions are persisted;
- identify exact/near-duplicate campaigns and report sensitivity analyses;
- withhold authorized-test metadata unless explicitly part of both tested conditions.

## Reproducibility fields

Each run/evaluation records:

- exact event cohort and order;
- dataset, context, condition, and memory-snapshot fingerprints;
- model provider and exact model identifier/version where available;
- prompt version and inference parameters;
- memory switch and retrieval algorithm/version;
- adaptation/evaluation time range;
- ground-truth resolution policy;
- metric algorithm version, bootstrap iterations, and seed;
- source-code/workflow revision;
- token-pricing inputs where cost is reported;
- creation timestamps.

## Failure handling

- missing paired predictions block final evaluation;
- unresolved or conflicting ground truth blocks final evaluation;
- invalid model JSON and model/API failures are counted and reported, not silently discarded;
- retries are deterministic and bounded and are never cherry-picked;
- any baseline memory retrieval blocks final evaluation;
- any treatment memory sourced at or after the evaluation start, from either evaluated run, or from an event without a timestamp blocks the primary frozen-memory evaluation.

