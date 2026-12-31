# Refined Research Questions – AI Agent for OWASP CRS WAF Triage

## Working Title

**Design and Experimental Evaluation of an Adaptive AI Agent for OWASP CRS WAF Triage Using Analyst Feedback**

## Recommended Primary Research Question

### RQ1 – Persistent analyst-validated memory

**Does persistent analyst-validated memory improve the macro-F1 score and reduce the false-negative rate of an LLM-based agent for OWASP CRS WAF event triage compared with the same agent without persistent memory?**


- Clearly defines the experimental variable: **memory enabled vs. memory disabled**.
- Produces quantitative results rather than only demonstrating that the artifact works.
- Fits the planned artifact very well: WAF log ingestion, context retrieval, classification, analyst correction, and persistent memory.
- The working agent is the **artifact**, but the thesis contribution comes from the **experimental evaluation of the artifact**.

Suggested classification labels should be defined before the experiment, for example:
- **True Positive** – malicious activity correctly detected by CRS.
- **False Positive** – legitimate activity incorrectly detected by CRS.
- **Needs Manual Review / Indeterminate** – insufficient evidence for a reliable automated decision.

primary metrics:
- **Macro-F1 score** – if the classes are imbalanced.
- **Recall / True Positive Rate for malicious events** – measurement, how many attacks are correctly recognized.
- **False-Negative Rate** – important from a security perspective.
- **Precision for malicious classifications** – measures how often an "attack" classification is actually correct.
- **Confusion matrix** – shows which categories are confused with each other.

Useful secondary metrics:
- Number of analyst corrections per 100 events.
- Percentage of previously corrected patterns classified correctly when they reappear.
- Percentage of cases sent to **Needs Manual Review**.

### Experimental setup

Use the same chronologically ordered three-month dataset for two conditions:

- **Condition A – No persistent memory:** the agent receives the WAF event and the predefined context, but previous analyst corrections are not retained.
- **Condition B – Persistent memory:** after an analyst validates or corrects a decision, the validated information is stored and can be retrieved for later events.

Important: score the agent's **initial decision before analyst feedback**. The correction may influence only future events. This prevents the evaluation from using the answer it is supposed to predict.

### Three months: one measurement or three?

Use **both**, but with different purposes:

- **Primary result:** one aggregated evaluation across the complete three-month experiment.
- **Secondary analysis:** report Month 1, Month 2, and Month 3 separately.

The monthly analysis is particularly valuable for the memory-based agent because it can show whether performance changes as validated organizational knowledge accumulates. It can also reveal temporal changes in traffic or attack patterns.

Do not treat the three months as three completely independent experiments if the memory persists across them. They are better understood as three consecutive phases of one longitudinal experiment.

---

## Alternative / Secondary Research Questions

### RQ2 – Effect of application context

**Does application- and organization-specific context increase the macro-F1 score of an LLM-based OWASP CRS WAF triage agent compared with log-only and CRS-documentation-only input?**

Possible experimental conditions:
- **A:** WAF event only.
- **B:** WAF event + relevant CRS documentation.
- **C:** WAF event + CRS documentation + application/organization context.

Possible contextual information:
- Application purpose and expected endpoints.
- Expected request parameters and API characteristics.
- Authentication architecture.
- Known scanners or technical service accounts.
- Expected unusual payloads.
- Previously approved application behaviour.

Primary comparison:
- Macro-F1, malicious-event recall, false-negative rate, and false-positive classification rate between A, B, and C.

This is experimentally clean, but it shifts the thesis contribution from **adaptive memory** toward **context engineering / retrieval**.

---

### RQ3 – Exclusion recommendations

**What proportion of AI-generated OWASP CRS exclusion recommendations for analyst-confirmed false positives are rated technically correct and security-preserving by qualified security analysts?**

Possible evaluation dimensions:
- Technically correct.
- Resolves the identified false positive.
- Sufficiently narrow in scope.
- Does not unnecessarily disable protection.
- Would be accepted for production use.

Possible metrics:
- Expert acceptance rate.
- Percentage rated overly broad.
- Percentage rated potentially security-reducing.
- Inter-rater agreement if more than one expert evaluates the recommendations.

This can work well as a **secondary experiment** after the classification experiment, but it adds significant evaluation effort.

---

### RQ4 – Evidence-grounded explanations

**Do evidence-grounded explanations reduce median analyst decision time without reducing analyst classification accuracy compared with AI classifications presented without explanations?**

Possible measurements:
- Median analyst decision time per event.
- Analyst classification accuracy.
- Percentage of AI recommendations accepted or corrected.
- Optional subjective trust/usefulness rating.

This requires a human-subject experiment and is therefore methodologically more complex than RQ1 or RQ2.

---

### RQ5 – Analyst workload

**Does a context-aware AI triage agent with persistent analyst-validated memory reduce the number of manual analyst corrections per 100 OWASP CRS WAF events while maintaining malicious-event recall?**

Possible measurements:
- Manual corrections per 100 events.
- Events requiring manual review per 100 events.
- Malicious-event recall.
- False-negative rate.
- Optional analyst handling time.

This question is measurable and practical, but workload is influenced by the user interface and analyst behaviour in addition to the LLM itself.

---

## Recommended Thesis Scope

For a focused master's thesis, use **RQ1 as the main research question**.

A compact research structure could be:

1. Build the WAF triage agent as the design-science artifact.
2. Establish scenario-based reference labels for the synthetic benchmark and keep adaptation events separate from evaluation.
3. Run a controlled comparison of the **same agent with and without persistent analyst-validated memory**.
4. Evaluate classification quality over the complete dataset and separately for each month.
5. Analyze whether recurring previously corrected cases benefit specifically from stored memory.

This gives the thesis one clear experimental contribution instead of trying to evaluate classification, context, exclusions, explanations, trust, and workload simultaneously.

## LLM Version and Reproducibility

The exact LLM should be fixed and documented in the **methodology**, including:
- Model/provider and exact model version or deployment version where possible.
- System prompt and agent instructions.
- Temperature and other relevant inference settings.
- Available tools and retrieval sources.
- Memory implementation and retrieval strategy.

The exact model name does **not necessarily need to appear in the research question** unless the thesis explicitly intends to make a model-specific claim. The conclusions should nevertheless state that the empirical results were obtained with the tested model and configuration.

## Suggested Final Main Question

> **Does persistent analyst-validated memory improve the macro-F1 score and reduce the false-negative rate of an LLM-based agent for OWASP CRS WAF event triage compared with the same agent without persistent memory?**

This is specific, experimentally testable, quantitatively measurable, closely aligned with the planned artifact, and narrow enough for a master's thesis.
