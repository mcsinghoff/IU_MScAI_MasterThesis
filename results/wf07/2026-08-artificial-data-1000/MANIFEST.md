# WF-07 August 2026 Evaluation Artifact Manifest

Canonical evaluation: **WF07-AUGUST-2026-R4-R5-FINAL**

Expected immutable export files in this directory:

- `wf07-evaluation-3-da5160c0c74c404875d30e289c19941b.json`
- `wf07-evaluation-3-da5160c0c74c404875d30e289c19941b-events.csv`

## Evaluation identity

- Evaluation ID: `3`
- Baseline experiment run: `4`
- Treatment experiment run: `5`
- Evaluated events: `400`
- Protocol: `TEMPORAL_HOLDOUT_FROZEN_MEMORY`
- Metric algorithm: `WF07_PAIRED_STRICT_ABSTENTION_V2`
- Input fingerprint: `da5160c0c74c404875d30e289c19941b`
- Dataset fingerprint: `3e22028c64bdd5638cb19a44d568060a`
- Created at: `2026-09-19T07:33:32.767418+00:00`
- Source/artifact revision: `sha256:334024b6a8a4bc0a8a0b10e3b4a0dbfc0880f31a04fe6b4945211f3ec7732857`

## Frozen-memory provenance

- Memory source experiment run: `1`
- Memory source mode: `POST_HOC_FEEDBACK`
- Frozen memory item count: `18`
- Frozen memory snapshot fingerprint: `aa5c16237b4a67540985c624de8d15c9`
- Treatment memory-hit events: `260`
- Exact source-content duplicate hit events: `0`

## Integrity hashes

| File | Bytes | SHA-256 |
|---|---:|---|
| `wf07-evaluation-3-da5160c0c74c404875d30e289c19941b.json` | 884301 | `b53b60137f150d427ed8f5020e25a4900860e3630ea9d629722f9f17eab5979d` |
| `wf07-evaluation-3-da5160c0c74c404875d30e289c19941b-events.csv` | 199052 | `96453ea017f1c347bf626da0180163c540188898658f256cb31d507fe2adbbfc` |

PostgreSQL `waf_triage` is the authoritative immutable research store.
These files are archival exports and must not be edited in place.
