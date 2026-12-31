# Analyst-Validated Memory Model

## Research role

Persistent memory is the primary independent variable for RQ1. The design must therefore make memory availability explicit, reproducible, and auditable.

## Definition

A persistent memory is a concise reusable fact derived from analyst-validated feedback and stored separately from chat history and model predictions.

Examples:

```json
{
  "applicationKey": "preview-app",
  "listenerKey": "preview-listener",
  "ruleId": "942450",
  "endpointPattern": "/api/demo/render",
  "matchVariablePattern": "ARGS:examples.*",
  "fact": "Example document text can contain SQL syntax and programming code."
}
```

## What is not persistent memory

Do not use the following as reusable memory without explicit analyst validation:
- the model's own previous prediction;
- model-generated speculation;
- full analyst/model chat transcripts;
- unvalidated exclusion recommendations;
- raw request bodies or secrets;
- one-off event labels that contain no reusable knowledge.

## Lifecycle

```text
initial model prediction
        |
        v
analyst validation/correction
        |
        v
reusable knowledge?
   /            \
 no              yes
 |                |
stop       normalize candidate
                  |
                  v
           persist VALIDATED memory
                  |
                  v
           available to future cases
```

Memory may later become `SUPERSEDED` or `REVOKED`; historical records must not be physically overwritten because experiment reproducibility requires provenance.

## Retrieval

Version 1 is deterministic and structured.

### Candidate filtering

Prefer, in order:
1. same application + same rule + same endpoint/match-variable pattern;
2. same application + same rule;
3. same listener + same rule;
4. same application + same rule family;
5. other explicitly approved broader memories.

Cross-application memory should not be retrieved by default because application-specific false-positive behavior may not generalize safely.

### Ranking

Suggested version-1 ranking:
- exact application match: required for application-scoped memory;
- exact rule ID match outranks rule-family match;
- exact listener match outranks application-only match;
- endpoint/match-variable matches increase rank;
- newer superseding memory replaces older active memory;
- only `VALIDATED` and active records are eligible.

Return a small bounded set, initially maximum 5 memories per event. This bound may be tuned before the experiment but must then be frozen and documented.

## Experimental switches

At minimum:

```text
MEMORY_ENABLED=false|true
```

Recommended implementation semantics:

- `false`: no memory query is performed and no memory text is inserted into the prompt;
- `true`: memory retrieval follows the frozen retrieval algorithm.

For the primary comparison, both conditions receive the same static organization/application context and CRS metadata.

A separate internal switch may be useful during development:

```text
MEMORY_WRITE_ENABLED=false|true
```

This is operational, not the primary experimental variable. It allows recording analyst feedback without necessarily making it available to subsequent inference.

## Provenance

Every memory records:
- source analyst validation;
- source event indirectly through that validation;
- creation timestamp;
- version/status;
- applicable application/listener/rule/endpoint/match-variable metadata.

Every retrieval records:
- triage result;
- memory ID;
- retrieval rank;
- retrieval method (`EXACT`, `STRUCTURED`, later optionally `VECTOR`);
- optional similarity score if vector retrieval is introduced.

## Embeddings

Embeddings are not required in version 1. If deterministic matching later proves insufficient, a migration may add a pgvector column and semantic fallback. That change must be documented as an artifact version change and must not be introduced halfway through the final experiment.
