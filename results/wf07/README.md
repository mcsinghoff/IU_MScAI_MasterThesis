# WF-07 Evaluation Results

This directory archives exported WF-07 research artifacts. PostgreSQL remains the authoritative immutable evaluation store; these files are reproducible export copies for thesis analysis, audit, and long-term preservation.

## Artificial 1,000-event benchmark

- `2026-07-artificial-data-1000/` — July 2026 holdout evaluation, baseline Run 2 vs treatment Run 3, n=400.
- `2026-08-artificial-data-1000/` — August 2026 holdout evaluation, baseline Run 4 vs treatment Run 5, n=400.
- `2026-07-08-artificial-data-1000-pooled/` — pooled n=800 final analysis recomputed from the July and August event-level exports.

The June 2026 200-event source cohort is the feedback/memory-source period and is not part of the held-out outcome metrics.

## Preservation

PostgreSQL `waf_triage` is the canonical immutable research store. The exported JSON is the lossless research export and the CSV is a spreadsheet-friendly event-level representation.

WF-07 JSON/CSV files under this directory are marked `-text` in the repository's `.gitattributes`, so Git must preserve their original bytes and line endings. Each evaluation subdirectory contains a `MANIFEST.md` with the expected SHA-256 hashes.

Do not edit exported WF-07 artifacts in place. A rerun with changed data, labels, code, parameters, or provenance must be archived as a new immutable result.
