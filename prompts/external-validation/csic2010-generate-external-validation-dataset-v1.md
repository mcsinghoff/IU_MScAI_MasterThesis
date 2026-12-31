# Reproducibility Prompt — HTTP CSIC 2010 External-Validation Dataset

**Prompt ID:** `CSIC2010-EXTERNAL-DATASET-V1`  
**Prompt version:** `1.0.7`  
**Created:** `2026-10-14`  
**Authoring model:** `OpenAI GPT-5.6 Sol`  
**Required execution model:** `OpenAI GPT-5.6 Sol`  
**Reasoning setting:** use High or higher reasoning if exposed; record the actual setting used  
**Temperature:** `0` when exposed by the execution interface; otherwise record `not exposed`  
**Repository:** `mcsinghoff/IU_MScAI_MasterThesis`  
**Research artifact:** *Design and Experimental Evaluation of an Adaptive AI Agent for OWASP CRS WAF Triage Using Analyst Feedback*

## Status and purpose

This is the authoritative prompt for creating the HTTP CSIC 2010 external-validation dataset used by the thesis artifact.

The language model is used only to implement, execute, validate, and document a deterministic data pipeline. It is **not** a data generator and must never invent or rewrite WAF evidence, OWASP CRS rule IDs, matched values, source labels, request payloads, or ground truth.

The final research dataset must be reproducible without another LLM call once the implementation exists.

---

# Exact prompt to execute

You are operating as a coding and research-artifact agent in the GitHub repository:

```text
mcsinghoff/IU_MScAI_MasterThesis
```

Your task is to implement and execute a fully reproducible pipeline that converts the established HTTP CSIC 2010 benchmark into exactly 1,000 canonical OWASP CRS WAF events for an external-validation experiment, provided that at least 1,000 eligible native CRS events exist.

Do not directly write the final 1,000 rows yourself. Write deterministic code, execute that code, and validate its outputs.

## 1. Read and obey the repository contracts

Before changing or executing anything, read these files in this order:

1. `AGENTS.md`
2. `CLAUDE.md`
3. `systemprompt/systemprompt_notes.md`
4. `research_question/refined_master_thesis_research_questions.md`
5. `docs/n8n-agent/architecture.md`
6. `docs/n8n-agent/workflow-spec.md`
7. `docs/n8n-agent/memory-model.md`
8. `docs/n8n-agent/evaluation-spec.md`
9. `docs/n8n-agent/tasks/wf01-import-waf-events.md`
10. `n8n/schemas/normalized-waf-event.schema.json`
11. `n8n/schemas/triage-result.schema.json`
12. `n8n/test-data/waf-events-canonical-synthetic.csv`
13. `tools/tests/Test-WafTriageInputContract.ps1`

Do not redesign the thesis experiment. Do not silently change WF-01, WF-02, WF-06, WF-07, the database schema, runtime triage prompt, evaluation labels, memory semantics, or scoring rules.

If an existing contract prevents the external dataset from being imported, report the exact incompatibility and stop before changing the research artifact.

## 2. Record the prompt execution environment

At the beginning of the run, create a machine-readable prompt-run record containing:

```json
{
  "promptId": "CSIC2010-EXTERNAL-DATASET-V1",
  "promptVersion": "1.0.7",
  "promptPath": "prompts/external-validation/csic2010-generate-external-validation-dataset-v1.md",
  "provider": "OpenAI",
  "requestedModel": "GPT-5.6 Sol",
  "actualModelId": "<exact model identifier exposed by the runtime>",
  "reasoningSetting": "<exact exposed setting or not-exposed>",
  "temperature": "<numeric value or not-exposed>",
  "startedAtUtc": "<RFC3339 timestamp>",
  "repositoryCommitBefore": "<full Git commit SHA>"
}
```

Calculate SHA-256 over the exact UTF-8 bytes of this prompt file and store it as `promptSha256`. If the runtime does not expose an exact model snapshot, record that limitation. Never substitute an assumed model identifier.

Every additional prompt or agent instruction materially used to implement or modify the dataset pipeline must be committed below:

```text
prompts/external-validation/csic2010/
```

and listed in the final manifest with its SHA-256. Hidden, ephemeral, or unrecorded data-generation prompts are not permitted. Ideally, this single prompt is sufficient.

## 3. Source dataset and frozen provenance

Use **HTTP DATASET CSIC 2010**.

Original researchers:

- Carmen Torrano Giménez
- Alejandro Pérez Villegas
- Gonzalo Álvarez Marañón

Dataset DOI:

```text
10.23721/100/1478804
```

Primary preservation source:

```text
https://github.com/msudol/Web-Application-Attack-Datasets/tree/424c6e1c1951570473d9d6c0227eaaac6fdd6d02/OriginalDataSets/csic_2010
```

Frozen source objects from that preservation repository:

| File | Git blob SHA | Expected bytes |
|---|---|---:|
| `README.md` | `926a47bb9471a7ee644863762fd0d1f513671e6d` | 895 |
| `anomalousTrafficTest.txt` | `73ab06e06dc7271ea2d5ab8e8202610a9d83d490` | 15,734,523 |
| `normalTrafficTest.txt` | `7f703d46f640fe7032f4e3a12b8fb18ab8f469f6` | 20,151,204 |
| `normalTrafficTraining.txt` | `6e3e4c991748f32f845b515cf4f53bb536a85163` | 20,148,988 |
| `dataset_cisc_train_test.tar.gz` | `1fe3a0ebb8dfada4a001a20be4131adb6247e3dc` | 5,932,054 |

Frozen preservation commit:

```text
424c6e1c1951570473d9d6c0227eaaac6fdd6d02
```

Verified SHA-256 values for the two experiment input files:

| File | SHA-256 |
|---|---|
| `normalTrafficTest.txt` | `f05dfc312d5d14fd1ed8371de27a9e4deab3dc09265f5d7f9df2643df8385089` |
| `anomalousTrafficTest.txt` | `12fa4f0d496ceb859bb2652abf7f0f0ed8c59e1d9ce501b8a9a0ef38a625c046` |

Documented split:

- `normalTrafficTraining.txt`: 36,000 normal requests
- `normalTrafficTest.txt`: 36,000 normal requests
- `anomalousTrafficTest.txt`: 25,065 anomalous requests

For this external-validation experiment use only:

```text
normalTrafficTest.txt
anomalousTrafficTest.txt
```

Do not use `normalTrafficTraining.txt` as part of the 1,000-event benchmark.

Accept source files from a user-supplied local source directory. Optionally implement a download command using the pinned preservation source, but never make an unverified network download part of an otherwise successful build.

Before parsing:

1. verify each filename and byte size;
2. calculate its Git blob SHA using the standard Git object algorithm;
3. require the expected blob SHA above;
4. calculate SHA-256 over the raw bytes;
5. write both hashes to the build manifest;
6. abort on any mismatch unless the user explicitly authorizes a new dataset version.

Never rewrite the source files in place. Do not commit the raw CSIC files to the thesis repository. Keep them in an external source directory or approved research file store and identify them by immutable hashes.

## 4. Ground-truth interpretation

The source labels are independent request-level benchmark labels:

- a request from `normalTrafficTest.txt` has source label `NORMAL`;
- a request from `anomalousTrafficTest.txt` has source label `ANOMALOUS`.

For eligible WAF rule events, use the following proxy mapping:

- `ANOMALOUS` source request + native retained CRS rule hit → `TRUE_POSITIVE`;
- `NORMAL` source request + native retained CRS rule hit → `FALSE_POSITIVE`.

Record the ground-truth basis as:

```text
CSIC_SOURCE_LABEL_PROXY
```

Do not claim that these labels are equivalent to contemporary expert adjudication. The CSIC anomalous class can include malicious attacks, application-specific parameter tampering, and unintentionally invalid requests. This limitation must be stated in the manifest and thesis notes.

A request producing no retained native CRS rule event is not an event for this WAF-triage dataset. Do not fabricate a WAF alert for it. Report replay coverage and no-hit counts separately. Do not insert no-hit requests into WF-07 as false negatives because the thesis unit is a WAF alert, not every inbound HTTP request.

Do not ask an LLM to relabel source requests.

## 5. Freeze the replay environment

The CSIC source contains HTTP requests, not WAF logs. Generate WAF evidence only by deterministic replay through a pinned local WAF runtime.

Freeze these settings before looking at outcome distributions:

- OWASP Core Rule Set: `v3.2.3`, commit `83677561ea7c999c93591bd8839fc67e5bb23187`
- ModSecurity: `v2.9.6`, commit `dfba4fd24a4e790bb4156e9347d5ec947101080d` (annotated tag object `3478926fe40134b0fe17c38192f9cfa4484b5f98`); do not substitute another engine version without explicit approval
- Web server: Apache in an isolated local Docker environment
- CRS paranoia level: `1`
- rule engine mode: `DetectionOnly`
- inbound anomaly threshold: the unmodified CRS 3.2.3 default
- outbound rules: not required for request-side event creation
- custom exclusions: none
- organization-specific rules: none
- application-specific rules: none
- local replay backend: static/catch-all response only
- replay client: official Python image pinned to `python@sha256:e31e5f8101202ad5f862e07eeb3d79e3c1f611b45291573e9b0a5bda65857e7e`
- WAF and replay client share only a Docker `--internal` bridge network; the WAF publishes no host port
- WAF origin identity: `http://localhost:8080`, matching the CSIC absolute-form request targets and `Host` header so Apache processes them as origin requests without rewriting the preserved HTTP bytes
- Apache HTTP protocol compatibility: `HttpProtocolOptions Unsafe LenientMethods Allow0.9`; this is frozen specifically to accept the legacy CSIC wire syntax without changing source request bytes. Record the source CRLF/LF header-terminator profile in verification and the final manifest.
- external egress from the WAF/replay network: disabled

Use immutable container image digests and source commit SHAs in the final build. Do not rely on floating tags in the final reproducible run.

Write to the manifest:

- operating-system and architecture information;
- Docker/Podman version;
- full WAF container image digest;
- pinned replay-client image digest;
- ModSecurity exact version and source commit where available;
- CRS tag and full commit SHA;
- every active replay setting;
- complete enabled/disabled rule-file list;
- configuration-file hashes.

Do not upgrade to CRS 3.3 or CRS 4.x for this dataset version. This benchmark is aligned deliberately with the thesis artifact's frozen OWASP CRS 3.2 context.

## 6. Security boundary for malicious requests

Replay only into the isolated local test environment created for this build.

Execute the deterministic Python replay process in a container attached to the same Docker `--internal` network as the WAF. Do not depend on host-port publishing for the scientific replay path.

Never replay CSIC requests against:

- the public Internet;
- Azure Application Gateway;
- customer infrastructure;
- the thesis n8n endpoint;
- a developer workstation service other than the dedicated isolated replay target;
- any production, test, development, or personal application.

The replay backend must not execute shell commands, query a database, call external services, evaluate templates, or persist uploaded content. Treat all source requests as hostile bytes.

## 7. Deterministic, byte-preserving source parser

Implement a parser for the original CSIC request files.

For each request preserve, as far as transport permits:

- HTTP method;
- exact request target/path/query;
- HTTP version;
- header names and values;
- request body;
- original percent encoding;
- original delimiters, quoting, slashes, SQL fragments and XSS fragments.

Do not URL-decode and re-encode payloads. Do not normalize attack strings. Do not repair or mutate a request merely to make CRS trigger.

Assign each source request a deterministic ID based on source identity and ordinal, for example:

```text
csic2010|normal-test|00000001
csic2010|anomalous-test|00000001
```

Also calculate:

```text
request_sha256 = SHA-256(exact preserved source request bytes)
```

If the source parser cannot unambiguously delimit or reconstruct a request, mark it as a parser failure and retain diagnostic evidence. Never guess boundaries.

Connection-level changes required for local replay, such as destination address, are permitted only outside the application data. Preserve the original `Host` header when technically safe. If it must be substituted, record both original and replay values in provenance and do not expose the transport substitution as attack evidence.

## 8. Native CRS evidence only

Parse the native ModSecurity audit/error output for every replayed request.

For every native rule hit retain at least:

- CSIC request ID;
- source filename and source label;
- replay transaction ID;
- native hit order within the transaction;

Apache/ModSecurity native runtime transaction identifiers (for example `UNIQUE_ID`) are operational correlation data and are not stable across replays. Use them only to join native runtime log lines to their source request. In all scientific CSV outputs, write the deterministic transaction identifier `csic-tx|<source-key>|<zero-padded-request-ordinal>`. Keep native runtime transaction identifiers only under the output `runtime/` directory and exclude runtime artifacts from byte-identical scientific checksum comparisons.
- CRS rule ID;
- rule message;
- rule file / rule group;
- matched variable when available;
- native matched-data value when available;
- severity and tags when available;
- raw audit reference or deterministic audit-record hash;
- parse status for each evidence field.

The `match_variable`, `match_value`, rule ID, message, and rule group must come from native ModSecurity/CRS output. If a value cannot be recovered reliably, store null and record the parse limitation. Never infer or compose a plausible value.

In particular, never invent Azure-style `found within` text. Preserve native matched-data evidence exactly and map only the actual extracted variable/value into the canonical fields.

## 9. Eligible rule events

Keep atomic request-side OWASP CRS detection events whose rule IDs begin with `9`.

Exclude pure evaluation/correlation/summary events, including:

- `REQUEST-949-BLOCKING-EVALUATION`;
- `RESPONSE-959-BLOCKING-EVALUATION`;
- `RESPONSE-980-CORRELATION`;
- anomaly-score-only summary rules whose sole role is to aggregate earlier matches;
- locally generated transport or health-check rules.

Keep the underlying detection events from rule families such as protocol enforcement, LFI, RFI, RCE, XSS, SQL injection, session fixation, scanners, and other request-side CRS families.

Preserve every native eligible hit in an intermediate all-hits file.

For the final 1,000-row canonical dataset retain at most one representative eligible event per original CSIC request, to prevent one request with many correlated rule hits from dominating the sample.

Select the representative deterministically:

1. retain rule `920450` in the all-native-hit evidence but exclude it from representative-candidate eligibility;
2. order the remaining eligible native hits by their original ModSecurity audit order;
3. choose the first eligible non-summary hit;
4. do not use an LLM or severity preference to choose a rule.

### Pilot-informed pre-final protocol revision

Prompt v1.0.6 smoke testing showed that rule `920450` ("HTTP header is restricted by policy") fired on essentially every sampled request because the historical CSIC corpus carries the `Accept-Charset` header. Under the original first-hit rule, 49 of 50 representative events became `920450`, masking genuine later SQLi, XSS, and RCE detections. Before any final 1,000-event dataset was generated, dataset protocol v1.0.7 therefore froze `920450` as a representative-only corpus-artifact exclusion. The WAF configuration and source request bytes remain unchanged, and every `920450` native hit remains preserved in the all-hits evidence.

Smoke-mode requests are selected deterministically across each complete source class by frozen SHA-256 rank using seed `csic2010-smoke-v2`, rather than taking the first N source-file records.

## 10. Candidate-set report before sampling

Before selecting the final cohort, produce a candidate report containing at least:

- normal source requests parsed;
- anomalous source requests parsed;
- requests successfully replayed by source label;
- parser failures by source label and reason;
- replay failures by source label and reason;
- requests with at least one eligible CRS hit by source label;
- requests with no eligible CRS hit by source label;
- total eligible all-hit events;
- total representative candidate events;
- candidate `TRUE_POSITIVE` count;
- candidate `FALSE_POSITIVE` count;
- counts by rule ID, rule group and HTTP method;
- match-variable extraction success rate;
- match-value extraction success rate;
- exact-request duplicate counts;
- replay coverage for both source labels.

Abort if failures are silently dropped or counts do not reconcile.

## 11. Deterministic final sampling

Target exactly 1,000 representative events.

Use:

```text
sampling_seed = 20261006
sampling_algorithm = SHA256_RANK_V1
```

The preferred full-cohort class distribution is aligned with the existing 1,000-event thesis design:

- 615 `FALSE_POSITIVE` events;
- 385 `TRUE_POSITIVE` events.

This yields the preferred held-out evaluation distribution already used by the synthetic experiment:

- 492 `FALSE_POSITIVE` evaluation events;
- 308 `TRUE_POSITIVE` evaluation events.

Use the preferred distribution only if the native candidate set contains enough unique source requests from both classes.

Never duplicate, oversample, synthesize, mutate, or relabel requests to reach a class target.

Rank candidates within each source class by ascending hexadecimal value of:

```text
SHA-256(
  UTF8("20261006") || 0x00 ||
  UTF8(source_file) || 0x00 ||
  UTF8(csic_request_id) || 0x00 ||
  UTF8(rule_id) || 0x00 ||
  request_sha256_bytes
)
```

If the preferred 615/385 distribution is impossible but at least 1,000 total representative candidates exist:

1. select every available event needed from the smaller class without replacement;
2. fill the remaining positions from the larger class by the same cryptographic rank;
3. report the resulting class distribution prominently;
4. retain exactly 1,000 total rows;
5. do not alter CRS settings after seeing class availability.

If fewer than 1,000 eligible representative events exist, stop and report the maximum reproducible count. Do not fabricate the remainder.

## 12. Duplicate and dependence controls

Calculate both:

- exact request hash over preserved source bytes;
- canonical event content hash using the repository's existing WF-01 contract.

Exact duplicate request groups must not cross adaptation and evaluation cohorts.

Report:

- exact duplicate groups;
- near-duplicate indicators where deterministically available;
- events per content hash;
- events per original request;
- events per rule ID.

Do not delete duplicates merely because they exist. Preserve the full candidate evidence and make the final sampling/grouping rule explicit. WF-07 can then perform content-hash sensitivity analysis.

## 13. Adaptation and held-out evaluation cohorts

After selecting the final 1,000 events, partition them into:

- 200 adaptation events;
- 800 held-out evaluation events.

These are benchmark partitions, not historical months. CSIC 2010 has no trustworthy event timestamps for a temporal thesis split. Name the cohorts:

```text
EXTERNAL_BENCHMARK_ADAPTATION
EXTERNAL_BENCHMARK_EVALUATION
```

Preferred class counts when the 615/385 target was achieved:

| Cohort | FALSE_POSITIVE | TRUE_POSITIVE | Total |
|---|---:|---:|---:|
| Adaptation | 123 | 77 | 200 |
| Evaluation | 492 | 308 | 800 |

Use a second deterministic rank:

```text
SHA-256(
  UTF8("cohort-v1") || 0x00 ||
  UTF8("20261006") || 0x00 ||
  UTF8(source_file) || 0x00 ||
  UTF8(csic_request_id) || 0x00 ||
  UTF8(rule_id) || 0x00 ||
  request_sha256_bytes
)
```

Assign exact-duplicate request groups atomically. If group preservation makes exact 200/800 sizes impossible, use the nearest feasible split and stop for explicit user approval before marking the dataset final.

Do not automatically create analyst comments or reusable memory statements from source labels. The adaptation cohort supplies earlier labeled examples; any persistent memory used in the thesis must still follow the repository's analyst-validation and provenance rules.

## 14. Synthetic ordering timestamps

The source files do not provide trustworthy capture timestamps. The canonical importer requires a valid event time.

Generate deterministic synthetic ordering timestamps only for pipeline compatibility:

- adaptation base: `2010-01-01T00:00:00Z`;
- evaluation base: `2010-02-01T00:00:00Z`.

Within each cohort, sort by cohort rank and add one second per event.

Record:

```text
event_time_origin = SYNTHETIC_ORDERING_FOR_PIPELINE_COMPATIBILITY
```

Never describe these values as actual capture times, chronological learning order, or evidence of temporal drift.

## 15. Canonical model-input CSV

Create a UTF-8 CSV with BOM, semicolon delimiter, RFC 4180-compatible quoting, and exactly these columns in this exact order:

```text
source_event_id
 event_time
 application_key
 listener_key
 hostname
 environment
 waf_mode
 action
 rule_id
 rule_group
 message
 request_method
 request_uri
 match_variable
 match_value
 client_id_pseudonym
```

The actual header line must contain no leading spaces:

```csv
source_event_id;event_time;application_key;listener_key;hostname;environment;waf_mode;action;rule_id;rule_group;message;request_method;request_uri;match_variable;match_value;client_id_pseudonym
```

Map fields as follows:

| Canonical field | Deterministic source |
|---|---|
| `source_event_id` | `csic2010|<normal-test-or-anomalous-test>|<zero-padded-request-ordinal>|<rule_id>` |
| `event_time` | deterministic synthetic ordering timestamp |
| `application_key` | `EXT-CSIC-2010` |
| `listener_key` | `EXT-CSIC-2010-LOCAL-REPLAY` |
| `hostname` | original parsed Host header; if unavailable, `csic2010.example.invalid` with provenance flag |
| `environment` | `TEST` |
| `waf_mode` | `DETECTION` |
| `action` | `Matched` |
| `rule_id` | native CRS rule ID |
| `rule_group` | native CRS rule file/group |
| `message` | native CRS rule message |
| `request_method` | original CSIC method |
| `request_uri` | original request target/path/query, preserving encoding |
| `match_variable` | native parsed ModSecurity match variable or empty/null |
| `match_value` | native parsed matched-data value or empty/null |
| `client_id_pseudonym` | empty unless a stable non-IP pseudonym can be derived without exposing a raw address |

Do not add source labels, ground truth, cohort names, request hashes, or replay metadata to the model-input CSV.

The output must be accepted by the current semicolon-configured WF-01 canonical schema without changing WF-01.

## 16. Separate ground-truth and provenance files

Create a separate ground-truth CSV with at least:

```text
source_event_id
csic_request_id
source_file
source_label
ground_truth_label
ground_truth_basis
cohort
request_sha256
sampling_rank_sha256
cohort_rank_sha256
rule_id
transaction_id
native_hit_order
```

Map labels only by the frozen source-label proxy defined above.

This ground-truth file is evaluation metadata. It must never be supplied to the model, embedded in the canonical event, placed in static context, or exposed through memory retrieval during prediction.

## 17. Required output layout

Create deterministic tooling under:

```text
tools/external-validation/csic2010/
```

Create research outputs under:

```text
results/external-validation/csic2010-v1/
```

At minimum, produce:

1. `csic2010-waf-events-canonical-1000-v1.csv`
2. `csic2010-external-validation-ground-truth-v1.csv`
3. `csic2010-replay-all-native-rule-hits-v1.csv`
4. `csic2010-representative-candidates-v1.csv`
5. `csic2010-candidate-summary-v1.json`
6. `PROMPT-RUN.json`
7. `MANIFEST.md`
8. `CHECKSUMS.sha256`

`PROMPT-RUN.json`, raw Apache/ModSecurity logs, and the native runtime transaction map are operational provenance. Retain them, but exclude them from `CHECKSUMS.sha256` and from byte-identical scientific-output comparison because they contain intentionally runtime-dependent metadata such as execution time or native correlation identifiers.

Do not commit large generated datasets automatically unless repository policy and the user explicitly permit it. Commit the deterministic tools, tests, prompt, small manifests, and documentation. The manifest must state where the generated data is stored.

## 18. Required tooling

Prefer Python for exact byte handling and audit-log parsing, with PowerShell wrappers where useful for the user's environment.

Implement clear, testable stages:

1. source acquisition or local-source discovery;
2. source integrity verification;
3. CSIC request parsing;
4. isolated WAF environment preparation;
5. deterministic replay;
6. ModSecurity audit parsing;
7. eligible-rule filtering;
8. representative-hit selection;
9. candidate reporting;
10. deterministic sampling;
11. duplicate-aware cohort assignment;
12. canonical CSV generation;
13. ground-truth/provenance generation;
14. manifest and checksum generation;
15. contract validation;
16. clean rebuild reproducibility test.

Provide one documented entry command, for example:

```powershell
./tools/external-validation/csic2010/Build-Csic2010ExternalDataset.ps1 `
  -SourceDirectory 'C:\ResearchData\HTTP-CSIC-2010' `
  -OutputDirectory './results/external-validation/csic2010-v1'
```

The command must fail closed on integrity, replay, parsing, count, or validation errors.

## 19. Automated validation gates

Before marking the dataset final, automatically verify all of the following:

- exactly 1,000 canonical rows, unless the protocol explicitly stopped for insufficient candidates;
- exactly one corresponding ground-truth row per canonical row;
- unique non-empty `source_event_id` values;
- exact 16-column header and column order;
- UTF-8 encoding and semicolon-delimited round-trip correctness;
- valid RFC 3339 event timestamps;
- every rule ID begins with `9`;
- no excluded 949/959/980 summary/correlation events remain;
- no raw client IPv4 or IPv6 addresses occur;
- every `TRUE_POSITIVE` originates from `anomalousTrafficTest.txt`;
- every `FALSE_POSITIVE` originates from `normalTrafficTest.txt`;
- no ground-truth or cohort columns occur in the model-input CSV;
- no event exists without a traceable native audit hit;
- no rule ID, message, match variable or matched value was produced by an LLM;
- every request URI is non-empty;
- no exact request duplicate group crosses adaptation/evaluation boundaries;
- adaptation/evaluation counts satisfy the frozen assignment rule;
- WF-01's canonical input-contract test passes;
- CSV fields containing semicolons, commas, quotes, CR/LF, Unicode and percent-encoded content survive a parse/write/parse round trip;
- every generated output has a SHA-256 entry;
- every used prompt has a SHA-256 entry;
- all stage counts reconcile.

Run the complete build twice from clean output directories with identical source files and frozen images. Compare output bytes and SHA-256 hashes. Any differing deterministic research-data file is a build failure.

Fields that are intentionally time-dependent, such as a build start timestamp, must be isolated from byte-identical scientific outputs and explicitly excluded from the reproducibility comparison, or set from a frozen build epoch.

## 20. Manifest requirements

`MANIFEST.md` must include:

- dataset title, authors, DOI and source URLs;
- source Git blob SHAs, byte sizes and calculated SHA-256 hashes;
- source license/usage notes and any unresolved licensing limitation;
- exact repository commit used to build;
- prompt ID, version, path and SHA-256;
- actual execution model metadata;
- every additional used prompt and hash;
- exact parser/tool versions;
- exact container digests;
- ModSecurity and CRS versions/commits;
- all replay settings;
- sampling seed and formulas;
- requested and achieved class distributions;
- adaptation/evaluation counts;
- parser and replay failure counts;
- hit/no-hit coverage by source class;
- rule and rule-group distributions;
- duplicate statistics;
- match parsing success rates;
- output file hashes and byte sizes;
- statement that event timestamps are synthetic ordering metadata;
- statement that ground truth is a CSIC source-label proxy;
- statement that no LLM generated or changed event evidence or labels;
- exact command required to reproduce the build.

## 21. LLM prohibition boundary

The model may:

- inspect repository contracts;
- write deterministic implementation code;
- write tests;
- execute the deterministic pipeline;
- analyze validation failures;
- document exact results.

The model must not:

- directly compose the final rows from prose;
- invent CRS alerts, IDs, messages, variables or values;
- invent Azure `found within` strings;
- rewrite payloads to increase CRS coverage;
- synthesize duplicate requests;
- manually balance classes;
- infer labels contrary to the frozen source mapping;
- expose ground truth to the triage model;
- change CRS settings after inspecting outcome distributions;
- create memory statements presented as analyst-validated knowledge;
- deploy or activate n8n workflows;
- modify live Azure infrastructure;
- commit credentials or raw customer WAF data.

## 22. Completion report

When the implementation and build are complete, report only:

1. source files verified, with Git blob SHA, byte size and SHA-256;
2. exact ModSecurity/CRS/container versions and digests;
3. repository files created or modified;
4. exact prompt/model execution metadata;
5. candidate and replay coverage statistics;
6. final class distribution;
7. adaptation/evaluation distribution;
8. validation-test results;
9. clean-rebuild reproducibility result;
10. final output hashes;
11. deviations from this protocol;
12. unresolved issues requiring explicit approval.

Do not claim success unless the second clean build produces byte-identical scientific outputs and all validation gates pass.

---

## Reproducibility principle

The prompt itself is versioned because it directs implementation, but the final dataset must not depend on stochastic model judgment. Its scientific identity is defined by the immutable source files, replay runtime, deterministic code, fixed configuration, cryptographic sampling rules, committed prompt, repository commit and generated checksums.