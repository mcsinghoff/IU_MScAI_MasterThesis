# ADR-003 — Temporal holdout for analyst-validated memory evaluation

- **Status:** Accepted for the primary thesis experiment
- **Date:** 2026-09-02
- **Scope:** Experimental evaluation of persistent analyst-validated memory

## Context

The dataset covers approximately three months of Azure Application Gateway WAF events. The artifact can persist analyst comments as structured memory and later retrieve those memories while triaging similar requests.

A tempting design is to triage all three months once, convert comments about those events into memory, and then replay the same three months with memory enabled. That design is unsuitable as the primary experiment: information derived from an evaluated event could be shown back to the model when the same event, or a near-duplicate of it, is evaluated again. The resulting performance increase would mix genuine transfer with memorization and test-set leakage.

Static organization, application, listener, CRS, and CVE knowledge is conceptually different from analyst memory. Static context is an input condition that should normally be held constant across the compared runs. Comparing a run without static context to a run with static context is a useful separate ablation, but it does not isolate the effect of persistent analyst-validated memory.

## Decision

### Primary experiment: temporal adaptation followed by a frozen-memory holdout

1. **Month 1 is the adaptation period.**
   - Events are processed chronologically.
   - Qualified analysts provide labels for operational feedback.
   - Analysts may mark a comment as reusable only when it states a stable fact that is expected to generalize, such as application behavior, an endpoint contract, an authorized scanner, or a recurring benign/malicious pattern.
   - The TP/FP label itself is not copied into the model input as a shortcut.
   - Event-specific comments that merely restate the answer are not admitted as reusable memory.

2. **The memory state is frozen at the end of Month 1.**
   - The exact validated memory IDs and versions form the treatment snapshot.
   - Organization/application/listener context and CRS/CVE knowledge are also frozen and are identical in both evaluation conditions.

3. **Months 2 and 3 are the held-out evaluation period.**
   - The exact same chronologically ordered event cohort is evaluated twice.
   - **Baseline:** memory disabled.
   - **Treatment:** the frozen Month-1 memory snapshot enabled.
   - No labels or comments originating from Months 2–3 may update the treatment memory during the primary evaluation.
   - Ground-truth labels for Months 2–3 are used only for scoring and remain separate from FEEDBACK memory.

4. **The comparison is paired by event.**
   - Model, prompt, inference configuration, event cohort, event order, static context, and CRS metadata are held constant.
   - Only the frozen memory treatment changes.

### Optional secondary experiment: online adaptation

If time and sample size permit, a secondary longitudinal experiment may process events chronologically and allow analyst feedback from event N to influence only later events. This evaluates operational online adaptation, not the cleaner frozen-memory treatment. Results must be reported separately from the primary temporal-holdout experiment.

### Separate optional ablation: static context

A context-only comparison may evaluate the value of organization/application/listener/CRS/CVE information. Both conditions in that ablation must keep analyst memory disabled. It is a different research question and must not be presented as evidence for persistent-memory effectiveness.

## Ground truth

- Final primary metrics should use one adjudicated label per held-out event where feasible.
- Individual `GROUND_TRUTH` labels are preserved for inter-rater analysis.
- `ADJUDICATION` is the preferred final scoring source.
- Ground-truth collection is blinded to the model answer where feasible to reduce anchoring.
- `NEEDS_MANUAL_REVIEW` ground truth is indeterminate and is not silently converted into TP or FP.

## Leakage controls

- No Month-2/3 feedback may become treatment memory in the primary experiment.
- No memory sourced from an event in the evaluation cohort may be retrieved under the frozen-prior-period protocol.
- The exact memory and context snapshots must be identifiable by database provenance.
- Exact and near-duplicate `content_hash` clusters are reported so recurrence can be interpreted transparently.
- Predictions used for scoring are immutable attempt-1 results created before human validation.

## Consequences for WF-06

WF-06 implements both experimental modes while keeping them explicit:

- `ONLINE_ADAPTIVE` dispatches one event, waits for FEEDBACK, synchronizes reusable memory through WF-04, and then advances;
- `FROZEN_PRIOR_PERIOD` snapshots the exact validated memory IDs and versions from a completed earlier adaptation run, requires that source period to end before the held-out cohort begins, and processes the held-out cohort without FEEDBACK gating or memory updates;
- `NONE` is the memory-disabled baseline.

Large temporal cohorts may be selected once by `[event_from, event_until)` plus optional application/listener filters. WF-06 immediately materializes the resulting event IDs and deterministic sequence into `experiment_run_event`; the treatment then clones that exact baseline cohort rather than re-querying the date range.

The primary temporal-holdout experiment therefore uses a Month-1 `ONLINE_ADAPTIVE` adaptation run, a Months-2/3 `NONE` baseline, and a Months-2/3 `FROZEN_PRIOR_PERIOD` treatment cloned from that baseline.

## Consequences for WF-07

WF-07 supports both memory protocols but treats them explicitly:

- `FROZEN_PRIOR_PERIOD` for the primary temporal holdout;
- `ONLINE_ADAPTIVE` for the optional secondary experiment.

WF-07 rejects paired evaluations with mismatched cohorts, context snapshots, or non-memory model conditions. It also reports abstentions separately rather than hiding `NEEDS_MANUAL_REVIEW` inside binary metrics.
