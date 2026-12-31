# WF-03 - Analyst Review

## Purpose

Collect a structured human validation of one immutable WF-02 `triage_result` without changing the model prediction that is used for evaluation.

WF-03 is intentionally LLM-free. It displays the already-persisted model result and normalized WAF evidence, accepts the analyst decision, and appends one `analyst_validation` row.

## Inputs

Development entry form:
- `triage_result_id`: positive integer; must refer to attempt 1 of a persisted WF-02 result.
- `analyst_key`: stable pseudonymous analyst identifier, 1-128 characters.
- `validation_purpose`: one of `FEEDBACK`, `GROUND_TRUTH`, `ADJUDICATION`.

## Displayed review context

The analyst review page displays at least:
- triage result ID and event ID;
- AI classification and confidence;
- AI rationale/evidence;
- recommended action and exclusion candidate when present;
- model/prompt identifiers;
- CRS rule ID/group/message;
- event time, application/listener/environment/WAF mode;
- request method/URI;
- match variable/value.

All event/model strings interpolated into Custom HTML must be HTML-escaped before rendering. Raw `raw_event` data is never loaded or displayed.

## Analyst inputs

Required:
- `analyst_classification`: `TRUE_POSITIVE`, `FALSE_POSITIVE`, or `NEEDS_MANUAL_REVIEW`.
- `reusable_knowledge`: `Yes` or `No`.

Optional:
- `comment`: free-form analyst explanation, maximum 4000 characters.

If `reusable_knowledge=Yes`, `comment` is required because WF-04 needs explicit analyst-validated source text from which to create a reusable fact.

## Persistence

WF-03 inserts exactly one new `analyst_validation` row containing:
- source event ID resolved from the persisted triage result;
- source `triage_result_id`;
- analyst key;
- validation purpose;
- analyst classification;
- optional comment;
- `reusable_knowledge` boolean;
- database-generated validation timestamp.

WF-03 never updates or deletes a `triage_result` or existing analyst validation.

The database prevents accidental duplicate validations for the same `(triage_result_id, analyst_key, validation_purpose)` combination. A distinct purpose/analyst is required for another immutable validation record.

## WF-04 hand-off

WF-03 does not create memory itself and does not call an LLM.

Its final result returns:
- `analystValidationId`;
- `triageResultId`;
- `eventId`;
- analyst classification/purpose;
- `reusableKnowledge`;
- `memoryCandidateRequested` (same boolean as `reusableKnowledge`).

WF-04 will later accept `analyst_validation_id`. Only validations with `reusable_knowledge=true` and a non-empty analyst comment are eligible to become persistent memory.

## Development flow

1. lookup form receives `triage_result_id`, `analyst_key`, and purpose;
2. validate input;
3. load the immutable triage result and normalized WAF event;
4. reject missing/non-attempt-1/duplicate review requests;
5. render a second review form with escaped evidence;
6. validate the submitted analyst label/comment/reusable-knowledge flag;
7. insert `analyst_validation`;
8. return a compact result and show the completion page.

## Research invariants

- Initial WF-02 classification remains immutable.
- No model call occurs in WF-03.
- No validated memory is written in WF-03.
- Analyst labels are not exposed to WF-02 before its initial result is persisted.
- The review UI loads only normalized research fields needed to make the validation decision.
