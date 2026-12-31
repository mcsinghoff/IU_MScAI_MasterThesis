# Thesis figure plan

This plan follows the section structure of the thesis draft attached to the earlier review (`202620827_Singhoff_Merlin_4242935_Abschlussarbeit-01.docx`). Confirm section numbers against the latest Word document. Figure numbers below are working labels, not final numbering. The existing logical-progression figure in Section 1.4 can remain if it accurately represents the final thesis.

The best compact set is **seven new figures**: the two review interfaces, one architecture diagram, one experimental-design diagram, paired confusion matrices, one primary-effect plot, and one RQ2 outcome diagram. With the existing introductory figure, that gives about **eight main-text figures**. Additional figures should answer a specific question that the existing text or tables leave difficult to understand.

## Required interface screenshots

### TP/FP queue — Section 3.1.6, Analyst Feedback and Persistent Knowledge

**Purpose:** show how event evidence, an immutable initial prediction, an analyst decision, and optional reusable feedback are presented together.

**Capture:** use the deployed WF-03 queue in FEEDBACK mode, Reviewed = All, page size 10, and a specific experiment run. Show the filters and one or two legible rows. Keep the matched value/message, application, rule ID, AI decision, TP/FP/Review controls, and an expanded Comment / memory area visible. If the table is too wide, use two panels: queue overview and one evidence/comment detail. Do not reduce the entire page until the text becomes unreadable.

**Suggested caption:** “Analyst feedback interface for persisted WAF triage results. The queue presents normalized event evidence and the initial model prediction, with controls for an analyst classification and optional reusable feedback. The screenshot illustrates the implemented review facility; it does not establish independent human validation of all benchmark labels or memory items.”

If the intended illustration is specifically the *labeling capability*, use a separate GROUND_TRUTH-mode panel showing the AI output blinded. Label the modes explicitly. Avoid calling the screenshot evidence of the actual synthetic oracle-labeling process.

**Effort:** 15–30 minutes once the queue login is available; allow extra time for access recovery.

### RQ2 table — Section 3.1.7 or 3.4.3

**Purpose:** show what the reviewer could inspect and what the simplified judgment records.

**Capture:** open the generated local HTML in your desktop browser. Show the title/cohort context, request and matched value, WAF rule, proposed exclusion, and quality field. A useful close-up has one proposed exclusion and one non-generation case. In the recovered snapshot, cases 1–3 contain proposals and case 4 is an insufficient-evidence outcome. Expand the details of one case if its selector or Bicep is needed; use an appendix panel if the full detail is too long.

**Suggested caption for the recovered file:** “Local RQ2 recommendation-review interface for the frozen 486-case synthetic cohort. Request evidence, persisted recommendations, and a simplified quality judgment are displayed together. This historical interface snapshot contains the first 20 persisted reviews and illustrates the review procedure rather than the final review coverage.”

If a fresh export becomes available, change the last sentence to identify its actual export date and persisted-review coverage. For the simplified rubric, acceptance jointly attests five criteria; rejection records one selected reason. Do not imply that five independent criterion answers were collected.

**Effort:** 20–40 minutes using the recovered page; database/access troubleshooting is additional.

## Other recommended figures

| Priority | Figure and placement | What it should communicate | Data/source | Estimated work |
|---|---|---|---|---|
| Essential | Architecture and logical data flow, Section 3.1.4 at `FIGURE TBD` | WAF export → deterministic import → event/context/optional memory retrieval → OpenAI → immutable prediction. Separate feedback/memory, RQ1 evaluation, and RQ2 recommendation/review branches. Show PostgreSQL as the research record and the boundary before any operational WAF change. | `docs/architecture/agent-architecture.md`, `docs/n8n-agent/architecture.md`, workflow specifications; qualify design capabilities versus the executed experiment. | 1.5–2.5 h |
| Essential | Frozen-memory experimental design, Sections 3.1.9 or 3.3.2 | Constructed June source: 200 events → post-hoc expert-informed, batch-generated feedback → 18 frozen reusable items. Constructed July/August: the **same 800 held-out events** processed under both conditions, 400 per month. Common context/model/prompt fixed; no held-out feedback enters memory. | WF-07 manifests/pooled archive and the thesis's actual provenance description. | 45–90 min |
| Essential | Two aligned 2 × 3 confusion matrices, Section 4.2.3 | Separate malicious/benign reference rows from malicious/benign/manual-review predictions. Explain that most improvement is among benign cases, while seven malicious cases become abstentions. Use a shared scale and display counts. | `results/wf07/2026-07-08-artificial-data-1000-pooled/wf07-pooled-analysis.json`. | 30–60 min |
| Strong | Primary RQ1 effect with uncertainty, Sections 4.2.2–4.2.4 | Strict macro-F1 baseline 0.670446 and treatment 0.845499; paired difference +0.175053, bootstrap 95% CI [0.150685, 0.197474]. Give the CI to the **paired difference**, not to each score. A second panel can show manual-review rates and malicious recall with correct units. | Same pooled JSON and summary. | 30–60 min |
| Essential | RQ2 cohort and outcome flow, immediately beside the RQ2 results | 492 reference-benign held-out cases − 6 documented development cases = 486 eligible cases; split into 395 proposals and 91 non-generation outcomes. Proposals: 366 accepted unchanged, 4 minor modification, 25 rejected. State the primary acceptance denominator **395**, giving 370/395 = 93.67%. | `results/rq2/snapshot-3/README.md` and `VERIFICATION.md`; snapshot 3 was verified through researcher-supplied database output. | 45–75 min |
| Optional | Application/rule subgroup comparison, Section 4.2.6 | Show where the aggregate gain occurs, the APP-004 deterioration, and group sizes. A paired dot plot is often clearer than many bars. | Pooled JSON strata and archived per-event CSVs. | 45–75 min |
| Optional | Memory exposure and paired outcomes, Section 4.2.7 | 560 memory-hit events versus 240 without hits; 18 retrieved items. No-hit predictions were identical. Label subgroup analysis **descriptive** and avoid implying random assignment to memory-hit groups. | Pooled JSON strata and per-event CSVs. | 45–90 min |
| Optional | Recorded rejection reasons, near RQ2 discussion or appendix | Of the 25 rejected proposals: false-positive resolution 18, technical correctness 3, security preservation 3, evidence support 1, narrowness 0. Explain that these are selected main failure reasons, not exhaustive independent criterion assessments. | RQ2 snapshot-3 README and verification. | 30–60 min |
| Optional | One worked exclusion example, Section 3.1.7 or appendix | Trace matched request attribute → selector/operator → rule-scoped candidate → validation → expert judgment. Include a limitation: request path is evidence, not native Azure exclusion scope. Use a real archived synthetic case and its actual assessment. | Frozen RQ2 snapshot, retained export, and WF-08 design. | 1–1.5 h |
| Appendix only | Compact research-data relationship diagram | Event → first prediction → validation/memory; recommendation → versioned review → evaluation snapshot. Include only tables relevant to understanding provenance. | `docs/database/data-dictionary.md` and database schema. | 45–90 min |

The seven-figure main-text set above takes roughly **5–8.5 hours** to capture/draw, plus **1–2 hours** for consistent formatting, Word insertion, captions, and checking: plan about **6–10 hours** overall after access is available. These are preparation estimates, not measured durations. Adding every optional figure would make the thesis longer without necessarily making it clearer.

## Exact confusion-matrix values

Use the explicit human-readable axis labels below. `FALSE_POSITIVE` in the reference data means a *benign event that triggered the WAF*; it must not be confused with an AI classifier error.

| Condition | Reference class | Predicted malicious | Predicted benign | Manual review | Row total |
|---|---|---:|---:|---:|---:|
| Baseline | Malicious | 308 | 0 | 0 | 308 |
| Baseline | Benign | 12 | 108 | 372 | 492 |
| Frozen memory | Malicious | 301 | 0 | 7 | 308 |
| Frozen memory | Benign | 7 | 273 | 212 | 492 |

**Suggested caption:** “Pooled confusion matrices for the same 800 held-out synthetic WAF events under the memory-disabled baseline and frozen-memory treatment. Manual-review referrals are retained as a distinct prediction outcome and penalized in strict classification metrics. No malicious event was classified as benign in either condition; seven malicious events changed from an automatic malicious classification to manual review.”

## Suggested captions for the other core figures

**Architecture:** “Logical architecture of the WAF triage research artifact. Deterministic ingestion and context retrieval support structured model inference; initial predictions, feedback, memory provenance, and evaluation records remain separate. RQ2 produces advisory exclusion candidates and does not apply WAF policy changes.”

**Experimental design:** “Temporal partition of the constructed benchmark and paired frozen-memory evaluation. Two hundred source-period events support creation of 18 reusable knowledge items; the same 800 later synthetic events are evaluated with and without access to that frozen snapshot. Static context, model configuration, and prompt configuration are held constant. The source feedback was expert-informed and batch-generated; independent human review of every memory item is not established.”

**Primary effect:** “Paired effect of frozen-memory access on strict macro-F1 across 800 held-out synthetic events. The treatment-minus-baseline difference is 0.175053, with a paired cluster-bootstrap 95% confidence interval of [0.150685, 0.197474]. The interval describes the recorded benchmark analysis and does not establish generalization to production traffic.”

**RQ2 outcomes:** “Selection and outcomes of the frozen RQ2 evaluation cohort. Of 486 eligible reference-benign synthetic cases, 395 produced exclusion proposals and 91 produced no proposal. A single expert accepted 370/395 proposals unchanged or with minor modification (93.67%; Wilson 95% confidence interval 90.82%–95.68%). All 91 non-generation outcomes were judged appropriate. Deterministic technical validity and expert acceptance are distinct from operational safety after deployment.”

## Capture and insertion checklist

1. Identify the figure's one main message and mention it in the surrounding thesis text before the figure. Prefer “Figure X shows…” with the specific finding.
2. Capture screenshots as PNG at native resolution. For a wide table, maximize the browser and capture an intelligible detail rather than shrinking all 486 rows into one image. At a final width around 16 cm, approximately 1,900 pixels gives 300 pixels per inch; preserve readability at the actual printed size.
3. Use your normal browser to open the recovered local HTML. The in-app browser used during recovery rejected local `file:` URLs; the live queue additionally needs its Basic Auth login. A failed in-app opening is not evidence that the recovered page or deployed queue is broken.
4. Keep cohort/mode labels and relevant column headers in view. Crop browser chrome, local paths, personal identifiers, credentials, and irrelevant rows. Use original synthetic evidence; visibly disclose any annotation or illustrative substitution.
5. Viewing is sufficient for screenshots. Do not create labels, save new validations, reimport reviews, or regenerate recommendations solely to obtain a figure. The final snapshot and historical predictions should remain unchanged.
6. Draw architecture/process diagrams as editable vector graphics; retain the editable source and export an SVG or high-resolution PNG supported by your Word version. Keep plots reproducible from archived results. Save screenshot originals and figure sources separately from the publication exports.
7. Insert each figure **In Line with Text** where practical. In Word, use **References → Insert Caption** with the label “Figure”, then create cross-references through **References → Cross-reference**. Do not type figure numbers manually. Update the list of figures and document fields after the final ordering.
8. Use consistent terminology, readable type at final width, a restrained color palette, and labels that work in grayscale. Use the same class/condition colors across result plots. Display sample sizes, denominators, and units.
9. State the source below the caption using the thesis's established convention, for example “Source: Author's screenshot of the implemented WF-03 review queue” or “Source: Author's analysis of the archived WF-07 evaluation.” Follow the institution's existing AI-use declaration requirements for assisted diagrams; do not invent a new attribution rule.
10. Inspect the final exported thesis PDF at normal reading size. Check cropped labels, split captions, legibility, cross-references, the list of figures, and consistency with the reported numbers. Keep final results distinct from a screenshot of an earlier working review state.

For launch commands and the implementation description, see [reopening the review frontends](reproduce-review-frontends.md).
