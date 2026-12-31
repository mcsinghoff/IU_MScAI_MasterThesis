# Decision 003 — Temporal holdout with frozen analyst memory

## Status

Accepted as the sole supported thesis evaluation protocol.

## Decision

Use the first chronological month as an adaptation period and the following two months as a held-out evaluation period:

1. **Month 1 — adaptation only**
   - WF-02 produces initial predictions before expert feedback is shown to the agent.
   - Experts create ground-truth labels independently from the model output where feasible.
   - Only comments explicitly reviewed as reusable organizational knowledge may become WF-04 memory.
   - Event-specific labels alone are never copied into memory.
2. **Freeze at the Month-1 cutoff**
   - Freeze exact memory-item versions, organization/application/listener context versions, CRS/CVE knowledge versions, model, prompt, and inference settings.
3. **Months 2–3 — paired holdout evaluation**
   - Run the identical chronological event cohort twice.
   - Baseline: static context and CRS/CVE knowledge, memory disabled.
   - Treatment: the same static context and CRS/CVE knowledge plus the frozen Month-1 memory bank.
   - Do not update memory from Month-2/3 labels until both conditions have persisted their initial predictions.
4. **WF-07** resolves prediction-independent ground truth and compares the two runs event by event.

## Why this is the primary protocol

Replaying the same three-month events with comments learned from those same events would leak evaluation information into the treatment. The resulting improvement could be memorization rather than generalization.

Giving organization/application/listener or CRS/CVE information only to the treatment would also change more than one independent variable. Those sources therefore belong in both conditions. A separate context-ablation experiment may compare with/without static context, but it must not be called the memory effect.

A chronological Month-1 → Months-2/3 split better represents the productive question: whether knowledge learned from earlier analyst work improves triage of later events. It also preserves possible temporal drift rather than randomly mixing future and past events.

## Implementation consequence

WF-06 already provides the correct immutable event cohort, chronological order, frozen static context, paired-run fingerprints, resumability, and concurrency controls.

Its current memory-enabled mode is specifically an **online-feedback** mode: it expects analyst feedback after every evaluated event and retrieves memory originating from the same experiment run. Event IDs for date ranges alone are therefore not sufficient for the primary frozen-memory protocol.

Before the final experiment, WF-06 needs a follow-up mode that:

- snapshots exact Month-1 memory IDs/versions at a cutoff;
- permits a treatment run to retrieve that external frozen memory snapshot;
- disables feedback gating and memory updates during the Months-2/3 test cohort;
- records the memory-snapshot fingerprint as part of experiment provenance.

WF-07 evaluates the frozen temporal holdout once the paired runs exist.

