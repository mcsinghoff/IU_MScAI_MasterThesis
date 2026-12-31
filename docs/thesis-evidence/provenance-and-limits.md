# Provenance and interpretation limits

## Source hierarchy

1. Immutable research database evaluations and their frozen event records establish what was scored.
2. The archived July/August exports reproduce those evaluation records in Git.
3. Researcher-supplied SQL outputs add migration timing, development activity, batch timestamps, and selected rationales/memory text.
4. Repository declarations describe software/infrastructure configuration; they do not prove the historical live deployment.
5. The researcher's account of supplying analyst judgments describes human involvement; an import key or shared timestamp does not by itself establish the origin of a judgment.

This package was prepared on 12 December 2026 without connecting to the live database, deploying workflows, or modifying historical evaluation/review records.

## Reference labels, analyst feedback, and predictions

The initial model predictions, analyst `FEEDBACK`, and evaluation `GROUND_TRUTH`/`ADJUDICATION` are different records with different purposes. Feedback can provide reusable memory; it is not automatically used as the reference label for scoring.

The researcher states that analyst judgments were supplied through the frontend and subsequently persisted in a batch. Batch persistence does not turn a human judgment into an LLM prediction. It also does not by itself identify which judgments were selected by an already-frozen evaluation.

The existing exports for evaluations 2 and 3 contain **800 reference records with one qualifying vote each**, all carrying the stored analyst/import key `synthetic-generator-oracle-v1`. The relevant import script assigns labels using explicit scenario rules based on event fields and does not consult the model prediction being scored. This establishes the recorded assignment mechanism. It does not establish whether the author reviewed every event separately, approved scenario-level classifications, or supplied additional feedback records outside those selected reference records. Those are distinct aspects of the human labeling procedure.

Sources: [July export](../../results/wf07/2026-07-artificial-data-1000/wf07-evaluation-2-613cbff51fedaa524925b0e91d471cff.json), [August export](../../results/wf07/2026-08-artificial-data-1000/wf07-evaluation-3-da5160c0c74c404875d30e289c19941b.json), [historical scenario-label assignment script](../../infra/database/diagnostics/apply-synthetic-evaluation-ground-truth-v1.sql).

The `SINGLE_EXPERT` category is the evaluator's single-vote resolution category. It does not demonstrate a second independent analyst, blinded review, or agreement between multiple analysts. Conversely, the import key and batch timestamps do not demonstrate the absence of analyst involvement. Avoid changing either the historical records or the thesis claims merely to make these labels appear more independent.

## Development exclusions and timing

All six development events have recorded WF-08 activity on 7 November 2026. Their IDs appear in the final batch's exclusion list at creation/start on 8 November 2026, before its completion on 10 November. The supported reason is prior development exposure. These rows do not identify a unique software defect for each case or the precise time when the researcher first decided to exclude it.

The original development output lacked column headers. The repeated third value `468` is preserved as an uninterpreted source column, rather than relabeled as a count, ID, or version without evidence. It is not needed to establish the development-before-final-batch chronology.

## Frozen protocol evidence

The stored checks show matching paired cohort/context/condition fingerprints, zero baseline memory retrievals, shared 18-item snapshots, and no recorded retrieval outside the snapshot or from either evaluated run. These checks address the implemented provenance conditions; they do not establish semantic independence of constructed scenarios or exclude every form of experimental bias.

The nonzero `sourceRunNotTreatmentCount` and `sourcePositionMissingCount` values occur because the frozen memories came from the separate source run. They are not, on their own, violations of this frozen-prior-period protocol. The stored `protocolMappingValid` value is true for both evaluations.

## Review measurement and technical validity

The researcher clarifies that the originally proposed five-criterion rubric was not used for the final assessment; the review was limited to technical acceptability. The legacy database criterion fields remain part of the archived import/evaluation encoding. Their presence does not establish tested false-positive suppression, narrowness, preservation of protection, or evidential quality.

The 395/395 automated technical-pass rate and the 370/395 recorded reviewer-acceptance rate answer different questions. Neither establishes that the proposals were accepted by Azure deployment, successfully removed a false positive under replay, or preserved detection of other attacks. No such deployment or replay is evidenced here.

## Reproducibility boundary

The archived analysis can be inspected and recalculated from preserved outputs. Repeating LLM inference would require the original input/context/memory package and provider access, and may give different answers. A model-version snapshot is not recorded. Zero token-price inputs in the evaluation parameters mean no verified monetary-cost estimate was supplied; they do not mean inference was free.

This release includes the snapshot 3 report, verification record and read-only verification query alongside the RQ1 evidence. Review files and database access remain separate.
