# Listener Context

## Listener key

`HttpsListener-APP-902-PROD`

## Application key

`APP-902`

## Hostname and environment

- The synthetic host is `demo-prod-902.example.invalid`.
- The environment label `PROD` exercises the parser in local tests.
- The listener is protected by Azure Application Gateway WAF using the OWASP CRS 3.2 family represented in the thesis dataset.
- The exact WAF enforcement mode is not asserted here because it has not been established as reviewed static baseline knowledge for this listener.

## Routing and exposed paths

No listener-specific routing rule or exposed-path semantics are approved as static baseline knowledge yet. Observed request paths remain event evidence and must not automatically be treated as expected application behaviour.

## Listener-specific expected behaviour

No listener-specific payload pattern, client source, or WAF-triggering behaviour is currently approved as benign static baseline knowledge.

## Listener-specific security constraints

- Production traffic must not be classified as benign solely because an equivalent request has been observed previously.
- A proposed exclusion affecting this production listener requires human review and application-specific justification.
- Broad exclusions that weaken protection for unrelated routes, parameters, or CRS rules must not be recommended without explicit evidence.

## Notes

This listener context is deliberately minimal to avoid experimental leakage. Analyst conclusions learned during review of WAF events belong in PostgreSQL validated memory rather than this file.
