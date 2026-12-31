# WF-03Q — Fast Analyst Review Queue

## Purpose

Provide a fast analyst-facing queue for reviewing persisted WF-02 triage results without modifying the immutable initial AI result.

The queue is LLM-free. It reads persisted triage results and normalized WAF events, accepts analyst classifications, and writes `analyst_validation` rows.

## Review modes

- `FEEDBACK`: AI classification, confidence, rationale, evidence, and recommendation are visible. Reusable-knowledge feedback may be requested.
- `GROUND_TRUTH`: AI output is blinded server-side to reduce automation/confirmation bias. Reusable knowledge is disabled.
- `ADJUDICATION`: blinded by default. Reusable knowledge is disabled.

## Queue controls

Filters include analyst key, validation purpose, pending/reviewed/all, rule ID prefix, application key, AI classification where allowed, sort order, page size, and page.

The queue supports fast TP / FP / Needs Manual Review decisions and a Comment / memory expansion for an analyst comment and optional reusable-knowledge marker in FEEDBACK mode.

`Matched value / message` is expanded by default because it is primary WAF triage evidence.

## n8n HTML sandbox compatibility

n8n 2.x returns Webhook HTML with a CSP sandbox. The queue therefore must not depend on browser `localStorage`, JavaScript-driven top-window navigation, or authenticated `fetch()` calls from the rendered page.

Sandbox-safe controls use native HTML forms:

- Apply: GET form with `target="_top"`.
- TP / FP / Review: POST forms.
- Comment / memory: native expandable `<details>` containing a POST form; no dialog JavaScript is required.
- Successful writes: HTTP 303 redirect back to the queue (POST-redirect-GET).

## Authentication model

The queue GET webhook remains protected by n8n Basic Auth.

The sandboxed HTML page cannot reliably propagate those Basic-Auth credentials to a separate POST webhook. The POST action webhook therefore uses application-level short-lived review sessions instead of browser Basic Auth.

After a Basic-Auth-protected GET request with an analyst key, PostgreSQL creates a random UUID in `review_queue_session`. The token:

- is scoped to the analyst key and validation purpose;
- expires after 30 minutes;
- is embedded as a hidden form value only in the authenticated queue page;
- is verified server-side before any `analyst_validation` row is resolved or inserted;
- updates `last_used_at` when successfully validated.

An expired, unknown, mismatched-analyst, or mismatched-purpose token cannot write an analyst validation.

The token mechanism is provided by migration `003_review_queue_session.sql` and the sandbox-safe SQL copies `load-review-queue-v2.sql` and `insert-queue-review-v2.sql` during live validation. After acceptance, this design should replace the canonical queue SQL.

## Validation rules

A review action must have:

- positive integer `triageResultId`;
- non-empty analyst key (maximum 128 characters);
- purpose in `FEEDBACK`, `GROUND_TRUTH`, `ADJUDICATION`;
- classification in `TRUE_POSITIVE`, `FALSE_POSITIVE`, `NEEDS_MANUAL_REVIEW`;
- comment at most 4000 characters;
- reusable knowledge only in FEEDBACK;
- non-empty comment when reusable knowledge is requested;
- a well-formed review-session UUID that is subsequently verified by PostgreSQL.

The database duplicate guard remains authoritative for `(triage_result_id, analyst_key, validation_purpose)`.

## Methodology invariants

- Never update or delete the initial `triage_result`.
- Only attempt number 1 is reviewed/scored.
- Ground-truth/adjudication blinding is server-side, not merely hidden in CSS/JavaScript.
- Reusable memory is only a later promotion step; the queue does not write `memory_item`.
- No OpenAI/LLM node is used in the queue.
