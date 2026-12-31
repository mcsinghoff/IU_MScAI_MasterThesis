# Application Context

## Application key

`REPLACE_WITH_STABLE_APPLICATION_KEY`

## Purpose

Describe what the application does and who/what uses it.

## Environments and hostnames

List the environments and expected hostnames relevant to this application.

## Authentication and trust boundaries

Document authentication mechanisms, external integrations, and trust boundaries that materially affect WAF interpretation.

## Expected endpoints

List important endpoints and their intended purpose.

## Expected request parameters

Document parameters whose semantics matter for WAF triage, especially parameters that can legitimately contain code, markup, SQL-like text, URLs, shell-like syntax, encoded data, or other content likely to trigger CRS rules.

## Expected unusual payloads

Document reviewed legitimate behaviours that may look malicious to a generic WAF.

## Known scanners and automated clients

List only reviewed scanners, service accounts, automation, or technical clients relevant to this application.

## Application-specific security constraints

Document facts that constrain recommendations, for example parameters that should never receive executable content or endpoints where a broad exclusion would be unacceptable.

## Previously approved static behaviour

Add facts that were known and approved before an experiment begins. Analyst feedback learned during an experiment must not be appended here; it belongs in PostgreSQL validated memory.

## Notes

Keep this document concise enough to be included as a small application context packet when needed.
