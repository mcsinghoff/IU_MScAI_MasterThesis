# HTTP CSIC 2010 External-Validation Replay Harness

This directory implements the deterministic external-validation data pipeline defined by:

`prompts/external-validation/csic2010-generate-external-validation-dataset-v1.md`

The raw HTTP CSIC 2010 files are deliberately **not** stored in Git. The expected local source directory is:

```text
$HOME\ResearchData\HTTP-CSIC-2010
```

Required experiment inputs:

- `normalTrafficTest.txt`
- `anomalousTrafficTest.txt`

The wrapper verifies exact byte count, Git blob SHA-1 and SHA-256 before parsing or replaying anything.

## Frozen WAF runtime

- ModSecurity 2.9.6
- official dated base image `owasp/modsecurity:2.9.6-202210230310`, resolved to an immutable RepoDigest at build time
- OWASP CRS 3.2.3, commit `83677561ea7c999c93591bd8839fc67e5bb23187`
- paranoia level 1
- `DetectionOnly`
- no custom or application-specific exclusions
- static local Apache sink, no application backend
- Docker internal network for the replay container

Apache's runtime `UNIQUE_ID` is used only to correlate native ModSecurity error-log lines to the replayed source request. It is not placed in deterministic scientific outputs. Scientific transaction IDs are derived from the immutable CSIC request identity.

## Commands

Run from the repository root in PowerShell 7.

### 1. Verify source parsing

```powershell
./tools/external-validation/csic2010/Build-Csic2010ExternalDataset.ps1 -Mode Verify
```

Expected source-request counts:

- normal: 36,000
- anomalous: 25,065

The command fails closed if the parser cannot reproduce those exact request counts.

### 2. Smoke test

```powershell
./tools/external-validation/csic2010/Build-Csic2010ExternalDataset.ps1 `
  -Mode Smoke `
  -SmokeRequestsPerClass 25
```

This replays 25 frozen normal and 25 frozen anomalous requests only to verify the local Docker/ModSecurity/CRS/log-parser plumbing. It does not create the final research cohort.

### 3. Full replay

```powershell
./tools/external-validation/csic2010/Build-Csic2010ExternalDataset.ps1 -Mode Full
```

The full run parses and replays all 61,065 test requests, derives native CRS evidence, selects at most one representative non-summary CRS hit per source request, and creates the deterministic 1,000-event cohort if at least 1,000 eligible representative events exist.

Outputs are written below:

```text
results/external-validation/csic2010-v1/
```

The raw Apache/ModSecurity log and native runtime transaction map live under the `runtime/` subdirectory. They contain runtime identifiers and timestamps and are operational provenance, not byte-stable scientific outputs.

## Deterministic scientific outputs

The full build creates:

- `csic2010-waf-events-canonical-1000-v1.csv`
- `csic2010-external-validation-ground-truth-v1.csv`
- `csic2010-replay-all-native-rule-hits-v1.csv`
- `csic2010-representative-candidates-v1.csv`
- `csic2010-candidate-summary-v1.json`
- `PROMPT-RUN.json` (operational provenance; excluded from deterministic scientific checksums)
- `MANIFEST.md`
- `CHECKSUMS.sha256`

The canonical CSV contains no source labels, ground truth, cohort assignment or native runtime transaction ID.

## Safety

The replay container has no application backend and is attached to a Docker `--internal` network. The test requests are sent only to `127.0.0.1` on the explicitly published replay port. Do not change the replay destination to an Internet, Azure, customer, development or production endpoint.