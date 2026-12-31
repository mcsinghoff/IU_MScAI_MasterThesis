# n8n Node Data Key Reference

## Purpose

This is the Ctrl+F reference for data keys used inside the thesis n8n workflows. If a key appears in a form field, Code node, expression, SQL result, sub-workflow input/output, prompt packet, or persisted result and its meaning is unclear, search this file for the exact key.

The reference is ordered by workflow and, inside each workflow, by the first node in which a key appears. A key is normally documented once per workflow even when later nodes reuse it.

### Naming conventions

- **snake_case** keys normally come from PostgreSQL columns/SQL aliases or the imported WAF dataset, for example `experiment_run_id` and `request_uri`.
- **camelCase** keys normally represent normalized JavaScript/n8n runtime objects, for example `experimentRunId` and `requestUri`.
- A dotted key such as `event.rule.id` means a nested JSON property.
- `null` generally means the information is intentionally unavailable/not applicable, not an empty string.
- Keys beginning with `__` are WF-01 internal transport keys and are not persisted as research-domain fields unless explicitly copied into another object.

### Generic n8n workflow-definition keys

These are n8n framework keys rather than thesis-domain data, but they occur in almost every workflow JSON.

| Key | Meaning |
|---|---|
| `name` | Human-readable workflow or node name. |
| `nodes` | Array of n8n node definitions. |
| `parameters` | Configuration of one node. |
| `id` | Stable n8n node/workflow identifier. Do not confuse node IDs with thesis database IDs. |
| `type` | n8n node implementation type, e.g. Postgres, Code, Webhook, Form. |
| `typeVersion` | Version of the n8n node implementation. |
| `position` | Canvas position only; no research meaning. |
| `credentials` | Reference to an n8n credential. Repository files contain placeholders, not secrets. |
| `connections` | Directed links between workflow nodes. |
| `main` | Main n8n data-output branch. |
| `index` | Output/input index used by n8n connections. |
| `settings` | Workflow-level n8n execution settings. |
| `executionOrder` | n8n workflow execution-order setting. |
| `timezone` | Workflow timezone, normally `Europe/Berlin`. |

---

# WF-00 - WAF Triage - Health Check

## Check WAF Triage Database

| Key | Meaning |
|---|---|
| `database_name` | PostgreSQL database currently reached by the n8n credential. Expected research DB: `waf_triage`. |
| `database_user` | PostgreSQL user used by the connection. |
| `postgres_version` | PostgreSQL server version returned by the health check. |
| `schema_version` | Highest applied `schema_migration.version`. |
| `waf_event_table_exists` | Whether `public.waf_event` exists. |
| `triage_result_table_exists` | Whether `public.triage_result` exists. |
| `analyst_validation_table_exists` | Whether `public.analyst_validation` exists. |
| `memory_item_table_exists` | Whether `public.memory_item` exists. |
| `experiment_run_table_exists` | Whether `public.experiment_run` exists. |
| `checked_at` | Database timestamp at which the health check ran. |

---

# WF-01 - WAF Triage - Import WAF Events

## Upload / Parse WAF CSV

| Key | Meaning |
|---|---|
| `$binary` | n8n binary-input object containing the uploaded CSV. |
| `binaryPropertyName` | Name of the binary property passed to the CSV parser. |

## Validate Batch - Azure Log Analytics source keys

These are source-column names that can occur in the anonymized Azure Application Gateway WAF export.

| Key | Meaning |
|---|---|
| `TimeGenerated` | Log Analytics ingestion/event timestamp used as a timestamp fallback and source identity component. |
| `timeStamp_t` | Application Gateway WAF event timestamp; preferred event-time source when present. |
| `Category` | Azure diagnostic-log category; expected `ApplicationGatewayFirewallLog`. |
| `requestUri_s` | Request URI observed by the WAF. |
| `Message` | WAF/CRS message text. |
| `instanceId_s` | Application Gateway instance identifier retained only as additional context. |
| `details_message_s` | Detailed CRS detection message, often including the inspected variable. |
| `details_file_s` | CRS/ModSecurity rule-file reference. |
| `details_line_s` | Rule-file line/detail reference; also used in the deterministic source-event identifier. |
| `engine_s` | WAF engine metadata retained as additional context. |
| `clientIp_s` | Source client field. In the research export this must already be anonymized/pseudonymized; raw IPs are rejected. |
| `ruleSetType_s` | Rule-set type; expected `OWASP CRS`. |
| `ruleSetVersion_s` | Rule-set version; thesis data currently expects `3.2`. |
| `ruleId_s` | OWASP CRS rule ID. |
| `ruleGroup_s` | CRS rule group/category emitted by Azure. |
| `action_s` | WAF action, e.g. blocked or detected. |
| `details_data_s` | Matched data/detail string used to derive `match_variable` and `match_value`. |
| `hostname_s` | Request hostname. |
| `policyId_s` | WAF policy identifier; also used to derive environment/WAF mode where possible. |
| `policyScope_s` | Azure policy scope metadata. |
| `policyScopeName_s` | Listener/scope name; becomes `listener_key`. |
| `transactionId_g` | Azure WAF transaction ID; required for imported Log Analytics rows and used in source identity. |

## Validate Batch - canonical/internal keys

| Key | Meaning |
|---|---|
| `source_event_id` | Stable source-side identity used for deduplication/idempotent import. |
| `event_time` | Canonical RFC-3339/ISO-8601 event timestamp. |
| `application_key` | Stable application identifier derived from listener/hostname where possible. |
| `listener_key` | Stable listener identifier. |
| `hostname` | Normalized host name. |
| `environment` | Derived environment, e.g. `PROD`, `DEV`, `TEST`, `UAT`. |
| `waf_mode` | `DETECTION`, `PREVENTION`, or `null`. |
| `action` | Original/normalized WAF action. |
| `rule_id` | OWASP CRS rule ID. |
| `rule_group` | CRS rule group. |
| `message` | Main WAF/CRS detection message. |
| `request_method` | HTTP method if available; currently often `null` in Log Analytics exports. |
| `request_uri` | Request URI used by triage and memory scoping. |
| `match_variable` | CRS variable that matched, e.g. `ARGS:state`. |
| `match_value` | Value/content associated with the CRS match. |
| `client_id_pseudonym` | Stable anonymized client identifier. Raw IP addresses are not allowed here. |
| `__source_schema` | Internal WF-01 marker: `AZURE_LOG_ANALYTICS` or `CANONICAL`. |
| `__raw_event` | Internal copy of the parsed source row for validation/provenance. |
| `__additional_context` | Internal compact object of useful source metadata not promoted to canonical top-level fields. |
| `ruleSetType` | Additional-context copy of `ruleSetType_s`. |
| `ruleSetVersion` | Additional-context copy of `ruleSetVersion_s`. |
| `engine` | Additional-context copy of `engine_s`. |
| `policyId` | Additional-context copy of `policyId_s`. |
| `policyScope` | Additional-context copy of `policyScope_s`. |
| `policyScopeName` | Additional-context listener/scope name. |
| `transactionId` | Additional-context/source-identity transaction ID. |
| `logTimeGenerated` | Additional-context copy of `TimeGenerated`. |
| `detailsMessage` | Additional-context detailed CRS message. |
| `detailsFile` | Additional-context rule-file reference. |
| `detailsLine` | Additional-context line/detail reference. |
| `instanceId` | Additional-context gateway instance ID. |
| `diagnostics` | In-memory array of duplicate/schema/row-validation problems; non-empty input causes import failure. |
| `type` | Within a diagnostic object: diagnostic category such as `duplicate_source_event_id` or `row_validation_error`. |
| `row` | CSV row number associated with a validation diagnostic. |
| `rows` | CSV row numbers associated with a duplicate ID diagnostic. |
| `errors` | Array of row-validation error messages. |

## Normalize Events & Build Hash Input

| Key | Meaning |
|---|---|
| `source_type` | Canonical source type persisted with the event. |
| `import_batch` | Identifier grouping events imported in the same batch. |
| `normalized_event` | Canonical JSON event used by the research workflow. |
| `raw_event` | Approved anonymized source row retained for provenance/debugging. |
| `hash_input` | Deterministic string/object representation used to calculate the event content hash. |

## Compute Content Hash / Upsert-Check WAF Event

| Key | Meaning |
|---|---|
| `content_hash` | SHA-256 content fingerprint used for duplicate/campaign and evaluation sensitivity analysis. |
| `status` | Import result for a row, normally `inserted` or `skipped-existing`. |
| `event_id` | PostgreSQL primary key of the persisted/reused WAF event. |

## Build Import Summary

| Key | Meaning |
|---|---|
| `totalParsed` | Number of CSV rows successfully parsed and validated. |
| `inserted` | Number of new `waf_event` rows inserted. |
| `skippedExisting` | Number of source events already present and therefore not inserted again. |
| `rejected` | Number rejected at the summary stage; currently zero because validation errors stop the batch earlier. |

---

# WF-02 - WAF Triage - Triage One Event

`02-triage-one-event-no-openai.json` is a development variant. Where it uses the same keys, the meanings below are identical; it replaces the live model-call portion with deterministic/mock development behavior.

## Dev Form Trigger / Validate Form Input

| Key | Meaning |
|---|---|
| `event_id` | Form/DB-style WAF event ID. |
| `experiment_run_id` | Form/DB-style experiment run ID. |
| `eventId` | Validated camelCase event ID passed through WF-02. |
| `experimentRunId` | Validated camelCase experiment run ID passed through WF-02. |

## Load Event + Run + Duplicate Check

| Key | Meaning |
|---|---|
| `event_found` | Count proving that the requested WAF event exists. |
| `run_found` | Count proving that the requested experiment run exists. |
| `event_row` | Full `waf_event` row loaded as JSON. |
| `run_row` | Full `experiment_run` row loaded as JSON. |
| `existing_triage_result_id` | Existing immutable attempt-1 result for the same run/event; non-null blocks duplicate triage. |

## Evaluate Preflight

| Key | Meaning |
|---|---|
| `preflightOk` | Whether WF-02 may continue to context retrieval/model inference. |
| `reason` | Failure explanation when `preflightOk=false`; otherwise `null`. |
| `event` | Normalized event object supplied to deterministic context building and the model. |
| `event.eventId` | Event database ID. |
| `event.eventTime` | Event timestamp. |
| `event.applicationKey` | Application scope. |
| `event.listenerKey` | Listener scope. |
| `event.hostname` | Request hostname. |
| `event.environment` | Application environment. |
| `event.wafMode` | Detection/prevention WAF mode. |
| `event.action` | WAF action. |
| `event.rule` | Nested CRS rule object. |
| `event.rule.id` | CRS rule ID. |
| `event.rule.group` | CRS rule group. |
| `event.rule.message` | CRS/WAF message. |
| `event.request` | Nested HTTP request object. |
| `event.request.method` | HTTP request method when known. |
| `event.request.uri` | Request URI. Under PATH_V2 the query string is removed only for memory matching; the original event URI stays unchanged here. |
| `event.match` | Nested `{variable,value}` matched-data object or `null`. |
| `event.match.variable` | CRS match variable. |
| `event.match.value` | CRS matched value. |
| `event.clientIdPseudonym` | Pseudonymized client identifier. |
| `experimentRun` | Frozen model/treatment configuration loaded from the experiment run. |
| `experimentRun.experimentRunId` | Run ID. |
| `experimentRun.memoryEnabled` | Primary treatment switch for persistent-memory retrieval. |
| `experimentRun.modelProvider` | Inference provider; must be `OpenAI`. |
| `experimentRun.modelName` | Frozen model identifier/name. |
| `experimentRun.modelVersion` | Optional frozen model/deployment version. |
| `experimentRun.promptVersion` | Frozen prompt version, currently `waf-triage-v1`. |
| `experimentRun.configuration` | Frozen inference-settings object. |
| `experimentRun.configuration.reasoningEffort` | OpenAI reasoning effort: `low`, `medium`, or `high`. |
| `experimentRun.configuration.textVerbosity` | OpenAI response verbosity: `low`, `medium`, or `high`. |

## Load Static Context + CRS Metadata / Assemble Deterministic Context

| Key | Meaning |
|---|---|
| `organization_context_count` | Number of eligible organization-context rows; values above one are treated as ambiguous. |
| `organization_context` | Selected organization `context_version` as JSON or `null`. |
| `application_context` | Selected application `context_version` as JSON or `null`. |
| `listener_context` | Selected listener `context_version` as JSON or `null`. |
| `crs_rule` | Exact CRS metadata row for `rule_id`, as JSON or `null`. |
| `experiment_context_snapshot_used` | Whether context came from the run's frozen context snapshot instead of current active context. |
| `organizationContext` | Normalized organization-context object used in the model packet. |
| `applicationContext` | Normalized application-context object used in the model packet. |
| `listenerContext` | Normalized listener-context object used in the model packet. |
| `crsRule` | Normalized CRS metadata object used in the model packet. |
| `contextVersionsUsed` | Array recording every static-context version actually supplied. |
| `contextVersionsUsed[].contextVersionId` | `context_version_id` used by this triage. |
| `contextVersionsUsed[].usageRole` | `ORGANIZATION`, `APPLICATION`, or `LISTENER`. |

## Memory retrieval

| Key | Meaning |
|---|---|
| `memoryProtocol` / `memory_protocol` | Run memory protocol: `NONE`, `ONLINE_ADAPTIVE`, or `FROZEN_PRIOR_PERIOD`. |
| `request_path` | PATH_V2-only deterministic URI path: origin/query/fragment removed; used for memory matching. |
| `validatedMemories` | Bounded array of analyst-validated memories supplied to this inference; maximum 5. Empty when memory is disabled or no candidate matches. |
| `validatedMemories[].memoryId` | Persistent `memory_item.memory_id`. |
| `validatedMemories[].fact` | Analyst-validated reusable fact. |
| `validatedMemories[].applicationKey` | Memory application scope. |
| `validatedMemories[].listenerKey` | Memory listener scope. |
| `validatedMemories[].ruleId` | Memory exact-rule scope. |
| `validatedMemories[].ruleFamily` | Memory broader CRS-family scope. |
| `validatedMemories[].endpointPattern` | Memory endpoint scope. Under PATH_V2 this is the normalized request path. |
| `validatedMemories[].matchVariablePattern` | Memory match-variable constraint. |
| `validatedMemories[].retrievalMethod` | Provenance of the match; PATH_V2 uses values such as `NORMALIZED_PATH_V2` / `STRUCTURED_PATH_V2`. |
| `validatedMemories[].retrievalRank` | 1-based ordering of memories supplied to the model. |
| `memoryEnabled` | Effective memory switch carried with the current inference. |

## Build Context Packet / Build OpenAI Request

| Key | Meaning |
|---|---|
| `contextPacket` | Compact object containing only the event, relevant CRS/static context, and eligible memory for one inference. |
| `systemMessage` | Frozen system/instruction message sent to OpenAI. |
| `userMessage` | Serialized event/context packet sent as the user content for model inference. |
| `inferenceStartedAt` | Local millisecond timestamp used to calculate model latency. |
| `promptVersion` | Prompt version copied from the frozen experiment run. |

## Parse / Validate model output

| Key | Meaning |
|---|---|
| `parsedModelOutput` | Parsed JSON model answer before final validation/persistence. |
| `openAiResponseId` | OpenAI response identifier retained for provenance. |
| `effectiveResponseModel` | Model identifier reported by the OpenAI response. |
| `inputTokens` | Input token count reported for the inference. |
| `outputTokens` | Output token count reported for the inference. |
| `latencyMs` | Measured model-call latency in milliseconds. |
| `classification` | Initial immutable model label: `TRUE_POSITIVE`, `FALSE_POSITIVE`, or `NEEDS_MANUAL_REVIEW`. |
| `confidence` | Model confidence in `[0,1]`. |
| `summary` | Structured concise triage summary from the model schema. |
| `rationale` | Persisted rationale/summary field used by the review UI. |
| `evidence` | Array of grounded evidence records supporting the initial classification. |
| `evidence[].source` | Evidence source: WAF event, CRS rule, static context, or validated memory. |
| `evidence[].observation` | Human-readable observation. |
| `evidence[].reference` | Stable source identifier such as rule/context/memory ID when available. |
| `uncertaintyReasons` | Array explaining residual uncertainty; empty when none. |
| `recommendedAction` | `RETAIN_PROTECTION`, `INVESTIGATE`, or `CONSIDER_EXCLUSION`. |
| `exclusionCandidate` | Optional advisory exclusion object; never deployed automatically. |
| `exclusionCandidate.ruleId` | Rule targeted by the candidate exclusion. |
| `exclusionCandidate.requestPath` | Request path scope proposed for the candidate. |
| `exclusionCandidate.matchVariable` | Match-variable scope proposed for the candidate. |
| `exclusionCandidate.rationale` | Why the proposed exclusion may be safe/useful. |
| `modelProvider` | Persisted inference provider. |
| `modelName` | Persisted model name. |
| `modelVersion` | Persisted model version/deployment identifier. |
| `responseMetadata` | JSON provenance object attached to `triage_result`. |
| `contextVersionIds` | Parallel array of context IDs inserted into `triage_context_usage`. |
| `usageRoles` | Parallel array of context roles corresponding to `contextVersionIds`. |
| `memoryIds` | Parallel array of retrieved memory IDs inserted into `memory_retrieval`. |
| `retrievalRanks` | Parallel array of ranks corresponding to `memoryIds`. |
| `retrievalMethods` | Parallel array of methods corresponding to `memoryIds`. |

## Persist / Build Final Result

| Key | Meaning |
|---|---|
| `triage_result_id` | PostgreSQL ID of the immutable initial model result. |
| `created_at` | Persistence timestamp of the triage result. |
| `context_usage_rows_inserted` | Number of context-provenance rows inserted. |
| `memory_retrieval_rows_inserted` | Number of memory-retrieval provenance rows inserted. |
| `triageResultId` | CamelCase final result ID returned to callers. |
| `memoryIdsUsed` | Memory IDs actually supplied to the inference. |

---

# WF-03 - WAF Triage - Analyst Review (development harness)

## Dev Review Lookup Form / Validate Review Request

| Key | Meaning |
|---|---|
| `triage_result_id` | Immutable initial triage result to review. |
| `analyst_key` | Stable analyst identifier used to distinguish independent human validations. |
| `validation_purpose` | `FEEDBACK`, `GROUND_TRUTH`, or `ADJUDICATION`. |
| `triageResultId` | Validated camelCase triage result ID. |
| `analystKey` | Validated camelCase analyst identifier. |
| `validationPurpose` | Validated camelCase purpose. |

## Load / Evaluate Review Context

| Key | Meaning |
|---|---|
| `review_found` | Count proving that the requested triage result exists. |
| `review_row` | Joined immutable triage result + WAF event as JSON. |
| `existing_validation_id` | Existing validation for the same result/analyst/purpose; used for duplicate protection. |
| `review` | Normalized review context object. |
| `ai_classification` | Original model classification. |
| `ai_confidence` | Original model confidence. |
| `ai_rationale` | Original model rationale. |
| `ai_evidence` | Original model evidence. |
| `ai_recommended_action` | Original model operational recommendation. |
| `response_metadata` | Persisted model/output provenance JSON. |

## Build Review Display

| Key | Meaning |
|---|---|
| `display` | UI-only object collecting AI and WAF fields for human-readable rendering. |
| `display.ai` | AI-result subsection. |
| `display.wafEvent` | WAF-event subsection. |
| `reviewHtml` | Escaped HTML representation shown to the analyst. |

## Analyst Decision Form / Validate Analyst Submission

| Key | Meaning |
|---|---|
| `analyst_classification` | Human classification submitted by the analyst. |
| `comment` | Optional analyst explanation/reusable knowledge text; max 4000 characters. |
| `reusable_knowledge` | Form value `Yes`/`No` indicating whether the comment is reusable future knowledge. |
| `classification` | Validated human classification. |
| `reusableKnowledge` | Boolean normalized form of `reusable_knowledge`. |
| `eventId` | Event linked to the reviewed triage result. |

## Insert / Build Review Result

| Key | Meaning |
|---|---|
| `analyst_validation_id` | Persisted human-validation ID. |
| `validated_at` | Database timestamp of the validation. |
| `analystValidationId` | CamelCase validation ID returned by WF-03. |
| `memoryCandidateRequested` | Whether the validation is explicitly eligible for WF-04 memory creation. |
| `validatedAt` | CamelCase validation timestamp returned to callers. |

---

# WF-03 - WAF Triage - Review Queue

The deployed review queue is generated from `03-review-queue.json` plus controlled finalizers. The keys below describe the effective runtime queue, including the post-smoke run filter and save/clear actions.

## Review Queue GET / Validate Queue Request

| Key | Meaning |
|---|---|
| `query` | Webhook query-string object. |
| `analyst_key` | Analyst identifier entered in the queue filter. |
| `validation_purpose` | `FEEDBACK`, `GROUND_TRUTH`, or `ADJUDICATION`. |
| `reviewed` | Queue filter: `PENDING`, `REVIEWED`, or `ALL`. |
| `rule_id` | Optional CRS rule-ID prefix filter. |
| `application_key` | Optional application filter. |
| `experiment_run_id` | Optional experiment-run filter; essential when reviewing one adaptive/baseline run independently. |
| `ai_classification` | Optional AI-label filter, available only in FEEDBACK mode. |
| `sort` | Queue sort key such as confidence, rule, application, or event time. |
| `page_size` | Number of queue rows per page. |
| `page` | 1-based requested page number. |
| `analystKeyInput` | Analyst key exactly as entered after validation/trim. |
| `analystKey` | Effective analyst key used by SQL/session validation. |
| `validationPurpose` | Normalized purpose. |
| `blinded` | `true` for GROUND_TRUTH/ADJUDICATION; suppresses AI output server-side. |
| `reviewedFilter` | Normalized reviewed filter. |
| `rulePrefix` | Normalized rule prefix. |
| `applicationKey` | Normalized application filter. |
| `experimentRunId` | Normalized numeric run filter or `null`. |
| `aiClassification` | Normalized AI filter or empty when unavailable/blinded. |
| `sortKey` | Normalized sort mode. |
| `pageSize` | Validated page size. |
| `pageOffset` | SQL offset derived from page/page size. |
| `ready` | Whether enough analyst setup exists to load queue rows. |

## Load Review Queue / Build Review Queue HTML

| Key | Meaning |
|---|---|
| `total_count` | Total number of rows matching the current server-side filters. |
| `queue_rows` | JSON array of the current page of review rows. |
| `experiment_run_id` | Run owning this triage row. |
| `run_name` | Human-readable experiment run name displayed with the triage ID. |
| `triage_created_at` | Timestamp of the immutable initial result. |
| `memory_enabled` | Whether that prediction was generated in the memory-enabled condition. |
| `ai_response_metadata` | Model response metadata; hidden in blinded modes. |
| `analyst_classification` | Existing analyst classification for the selected analyst/purpose. |
| `analyst_comment` | Existing analyst comment. The UI shows a compact preview and `[Show full]` expansion, while storage remains complete. |
| `reusable_knowledge` | Whether the existing FEEDBACK comment is marked reusable. |
| `reviewSessionToken` | Short-lived UUID created for queue POST actions; prevents unauthenticated/stale writes. |

## Review Queue POST / Validate Queue Review Action

| Key | Meaning |
|---|---|
| `body` | POST form/body object. |
| `triageResultId` | Triage result being validated/cleared. |
| `classification` | Human decision submitted by quick action or full save. |
| `comment` | Analyst comment. Multiline LF/TAB text is supported; unsafe control characters are rejected. |
| `reusableKnowledge` | Boolean indicating whether FEEDBACK should become a WF-04 memory candidate. |
| `submissionKind` | `QUICK_DECISION`, `SAVE_VALIDATION`, or `CLEAR_VALIDATION`. |
| `reviewSessionToken` | Token that must match a valid queue session for the same analyst/purpose. |

## Persist / Build Queue Action Response

| Key | Meaning |
|---|---|
| `session_valid` | Whether the submitted review session matched and was still valid. |
| `inserted_now` | Whether the action inserted a new validation rather than updating/reusing one. |
| `cleared_now` | Whether the action detached/cleared the active validation association. |
| `ok` | Successful queue-action response flag. |
| `memoryCandidateRequested` | Whether the saved FEEDBACK should be synchronized into persistent memory. |
| `insertedNow` | CamelCase response form of `inserted_now`. |
| `clearedNow` | CamelCase response form of `cleared_now`. |

---

# WF-04 - WAF Triage - Create Validated Memory

## Trigger / Validate Memory Request

| Key | Meaning |
|---|---|
| `analystValidationId` | Required `analyst_validation` ID selected for reusable-memory creation. |

## Load Memory Candidate

| Key | Meaning |
|---|---|
| `requested_validation_id` | Requested validation ID echoed by SQL even when no row is found. |
| `analyst_validation_id` | Actual matching validation ID. |
| `event_id` | Source event linked to the analyst validation. |
| `triage_result_id` | Source immutable attempt-1 result. |
| `analyst_key` | Analyst that supplied the reusable knowledge. |
| `validation_purpose` | Must be `FEEDBACK` for memory creation. |
| `analyst_classification` | Human classification attached to the reusable comment. |
| `reusable_knowledge` | Must be true to create/update memory. |
| `validated_at` | Validation timestamp. |
| `rule_family` | CRS rule family loaded from `crs_rule`. |
| `initial_classification` | Original model classification before feedback. |
| `attempt_number` | Must be 1; later retries cannot become the source prediction. |
| `triage_event_id` | Event ID from the triage result, checked against the validation event ID. |
| `validation_found` | Whether the requested validation exists. |
| `event_found` | Whether its source WAF event exists. |
| `triage_found` | Whether its source triage result exists. |

## Normalize Validated Memory

| Key | Meaning |
|---|---|
| `sourceValidationId` | Source analyst validation ID stored as memory provenance. |
| `sourceTriageResultId` | Source immutable model-result ID. |
| `sourceRequestUri` | PATH_V2 provenance field containing the complete original source request URI before endpoint normalization. |
| `applicationKey` | Memory application scope. |
| `listenerKey` | Memory listener scope. |
| `ruleId` | Memory exact CRS rule scope. |
| `ruleFamily` | Memory CRS-family scope. |
| `endpointPattern` | Memory endpoint scope. In PATH_V2 this is the request path with origin/query/fragment removed. |
| `matchVariablePattern` | Memory match-variable scope. |
| `analystClassification` | Human classification associated with the reusable fact. |
| `initialClassification` | Original AI classification for provenance/comparison. |
| `fact` | Analyst-provided reusable fact; this is the core memory text. |
| `structuredMemory` | Versioned structured representation of the memory and provenance. |
| `structuredMemory.schemaVersion` | Schema version of the structured-memory JSON. |
| `structuredMemory.normalization` | Retrieval/normalization policy marker; PATH_V2 uses `DETERMINISTIC_PATH_V2`. |
| `structuredMemory.sourceValidationId` | Source analyst validation. |
| `structuredMemory.sourceEventId` | Source WAF event. |
| `structuredMemory.sourceTriageResultId` | Source immutable prediction. |
| `structuredMemory.sourceAttemptNumber` | Source triage attempt; expected 1. |
| `structuredMemory.sourceRequestUri` | Complete pre-normalization URI retained for auditability. |
| `structuredMemoryJson` | JSON string of `structuredMemory` supplied to the Postgres node. |

## Create or Supersede Validated Memory / Build Memory Result

| Key | Meaning |
|---|---|
| `memory_id` | Persisted memory primary key. |
| `status` | Memory lifecycle state, normally `VALIDATED`, later possibly `SUPERSEDED`/`REVOKED`. |
| `version` | Version number for memories derived from the same source validation. |
| `source_validation_id` | Source analyst validation foreign key. |
| `supersedes_memory_id` | Previous memory version superseded by this version, if any. |
| `created_at` | Memory creation timestamp. |
| `retired_at` | Retirement timestamp for non-current versions. |
| `memory_action` | Persistence result such as `CREATED`, `SUPERSEDED_AND_CREATED`, or `EXISTING`. |
| `memoryId` | CamelCase memory ID returned by WF-04. |
| `memoryAction` | CamelCase persistence action returned by WF-04. |

---

# WF-05 - WAF Triage - Ingest Static Context

## Load Compiled Static Context

| Key | Meaning |
|---|---|
| `schemaVersion` | Version of the compiled static-context manifest. |
| `sourceCommit` | Full Git commit SHA from which the context documents were compiled. |
| `documents` | Array of organization/application/listener documents. |
| `documents[].scopeType` | `ORGANIZATION`, `APPLICATION`, or `LISTENER`. |
| `documents[].scopeKey` | Stable identifier for that context scope. |
| `documents[].sourcePath` | Git path under `knowledge/`. |
| `documents[].contentHash` | `sha256:<hex>` fingerprint of the source content. |
| `documents[].contentMarkdown` | Reviewed source Markdown. |
| `documents[].runtimeContext` | Deterministic structured representation used at runtime. |

## Validate Static Context Documents

| Key | Meaning |
|---|---|
| `scope_type` | SQL-ready scope type. |
| `scope_key` | SQL-ready scope key. |
| `source_path` | SQL-ready source path. |
| `source_commit` | SQL-ready source revision. |
| `content_hash` | SQL-ready content hash. |
| `content_markdown` | SQL-ready full source content. |
| `runtime_context` | SQL-ready structured context JSON. |
| `documentCount` | Number of documents prepared for persistence. |
| `documentsJson` | JSON string passed into the Postgres persistence query. |

## Create or Reuse Context Version / Summarize Context Ingestion

| Key | Meaning |
|---|---|
| `context_version_id` | Persisted context-version primary key. |
| `version` | Version number for one scope. |
| `is_active` | Whether this is the current active context version. |
| `context_action` | `CREATED`, `VERSION_CREATED`, `UNCHANGED`, or `DEACTIVATED_MISSING`. |
| `contextVersionId` | CamelCase context ID in the result summary. |
| `contextAction` | CamelCase action. |
| `scopeType` | CamelCase scope type. |
| `scopeKey` | CamelCase scope key. |
| `sourcePath` | CamelCase source path. |
| `contentHash` | CamelCase content hash. |
| `runtimeContext` | CamelCase structured context. |
| `isActive` | CamelCase active-state flag. |
| `createdAt` | Context creation timestamp. |
| `createdCount` | Number newly created at version 1. |
| `versionCreatedCount` | Number for which a newer version was created. |
| `unchangedCount` | Number whose active version was reused unchanged. |
| `deactivatedMissingCount` | Number deactivated because the scope disappeared from the compiled manifest. |
| `contexts` | Array of all resolved context-version results. |

---

# WF-06 - WAF Triage - Experiment Batch

## Manual Batch Form / Sub-workflow input

| Key | Meaning |
|---|---|
| `experimentRunId` | Existing experiment run to prepare/resume. |
| `memoryProtocol` | `AUTO`, `NONE`, `ONLINE_ADAPTIVE`, or `FROZEN_PRIOR_PERIOD`. |
| `eventIds` | Explicit event cohort as JSON array/comma-separated list; only when creating the cohort. |
| `eventFrom` | Inclusive ISO-8601 start of a date-range cohort. |
| `eventUntil` | Exclusive ISO-8601 end of a date-range cohort. |
| `applicationKeys` | Optional application filter for date-range selection. |
| `listenerKeys` | Optional listener filter for date-range selection. |
| `sourceExperimentRunId` | Run whose cohort/order should be cloned. |
| `memorySourceExperimentRunId` | Adaptation run whose validated memory becomes the frozen source for a frozen treatment. |
| `maxEvents` | Maximum events to process this execution; ONLINE_ADAPTIVE is intentionally reduced to one event per feedback step. |

## Normalize Batch Request

| Key | Meaning |
|---|---|
| `eventIdsJson` | Canonical JSON string of `eventIds` passed to SQL. |
| `applicationKeysJson` | Canonical JSON string of application filters. |
| `listenerKeysJson` | Canonical JSON string of listener filters. |

## Prepare / Evaluate Experiment Batch

These keys make up the batch-state object returned by the database and reused by WF-06.

| Key | Meaning |
|---|---|
| `runName` | Human-readable experiment-run name. |
| `runStatus` | Current run status, e.g. `RUNNING` or `COMPLETED`. |
| `batchState` | State-machine step such as `RUN_NEXT_EVENT`, `AWAITING_FEEDBACK`, `SYNC_MEMORY`, or `COMPLETED`. |
| `cohortSize` | Total events frozen into this run's cohort. |
| `contextCount` | Number of frozen static-context versions attached to the run. |
| `pendingCount` | Cohort events without a completed attempt-1 result. |
| `completedCount` | Cohort events with completed attempt-1 triage. |
| `conditionFingerprint` | Hash of the non-memory experimental condition. |
| `conditionFingerprintAlgorithm` | Algorithm/version used to calculate `conditionFingerprint`. |
| `cohortFingerprint` | Hash of the ordered event cohort. |
| `cohortFingerprintAlgorithm` | Algorithm/version used for the cohort fingerprint. |
| `contextFingerprint` | Hash of the ordered static-context snapshot. |
| `contextFingerprintAlgorithm` | Algorithm/version used for the context fingerprint. |
| `memorySnapshotCount` | Number of memories frozen into a `FROZEN_PRIOR_PERIOD` treatment. |
| `memorySnapshotFingerprint` | Hash of the frozen memory snapshot. |
| `memorySnapshotFingerprintAlgorithm` | Algorithm/version used for the memory snapshot hash. |
| `memorySnapshotDrift` | Whether the current memory snapshot differs from the frozen definition. |
| `batchDefinitionFound` | Whether a persistent batch definition exists for this run. |
| `batchDefinitionDrift` | Whether the resolved batch definition differs from the frozen definition. |
| `sourceExperimentRunId` | Baseline/source run used for cohort cloning. |
| `memorySourceExperimentRunId` | Source adaptation run for frozen memory, or `null`. |
| `memorySourceMaxEventTime` | Latest source-event time allowed for the frozen memory source, when applicable. |
| `nextSequenceNumber` | Sequence number of the next cohort event that may be triaged. |
| `missingFeedbackCount` | Completed online-adaptive events that still lack required FEEDBACK. |
| `unresolvedFeedbackCount` | Feedback records that cannot yet be resolved into the required state. |
| `ambiguousFeedbackCount` | Events with more than one competing FEEDBACK validation when exactly one is expected. |
| `memoryValidationId` | Reusable FEEDBACK validation currently waiting for WF-04 synchronization. |
| `missingMemoryCount` | Reusable validations that still lack an active validated `memory_item`. |
| `invalidMemoryInputCount` | Reusable-feedback records that are not valid memory inputs. |
| `staleMemoryCount` | Active memory that no longer matches the validation state/lifecycle expected by the batch. |
| `outsideCohortResultCount` | Triage results associated with the run but outside its frozen cohort; should remain zero. |
| `leaseAcquired` | Whether this execution acquired the batch-processing lease. |
| `leaseToken` | Opaque lease token required for the protected execution step when a lease is acquired. |
| `message` | Human-readable explanation of the current batch state and required next action. |

## Execute WF-02 / WF-04 and release/continue

| Key | Meaning |
|---|---|
| `sequenceNumber` | Position of an event inside the frozen run cohort. |
| `leaseReleased` | Whether the execution lease was successfully released after the protected step. |
| `triageResultId` | WF-02 result ID produced for the current event. |
| `analystValidationId` | WF-04 source validation when synchronizing reusable memory. |
| `memoryId` | WF-04 memory created/resolved during `SYNC_MEMORY`. |

---

# WF-06 - WAF Triage - Experiment Run Manager

## Experiment Run Form / Normalize Run Request

| Key | Meaning |
|---|---|
| `action` | `CREATE_BASELINE`, `CREATE_ONLINE_ADAPTIVE`, `CREATE_FROZEN_TREATMENT`, or `RESUME`. |
| `runName` | Human-readable unique run name for create actions. |
| `experimentRunId` | Existing run ID; allowed only for `RESUME`. |
| `modelName` | OpenAI model name for a new baseline/standalone adaptation run. |
| `modelVersion` | Optional exact model/deployment version. |
| `reasoningEffort` | Frozen reasoning effort: `low`, `medium`, `high`. |
| `textVerbosity` | Frozen text verbosity: `low`, `medium`, `high`. |
| `eventIds` | Explicit cohort source. |
| `eventFrom` | Date-range cohort start. |
| `eventUntil` | Date-range cohort end. |
| `applicationKeys` | Date-range application filter. |
| `listenerKeys` | Date-range listener filter. |
| `sourceExperimentRunId` | Baseline/source run whose cohort/model condition is cloned for a treatment. |
| `memorySourceExperimentRunId` | Completed adaptation run supplying frozen memory. |
| `maxEvents` | Maximum events in this invocation. |
| `runRequest` | Minimal JSON object sent to the database run resolver/creator. |

## Resolve/Create Run / Build WF-06 Request

| Key | Meaning |
|---|---|
| `run` | JSON object returned by `resolve_experiment_run_v1`. |
| `wf06Request` | Normalized input object passed to the Experiment Batch sub-workflow. |
| `wf06Request.experimentRunId` | Resolved run ID. |
| `wf06Request.memoryProtocol` | Protocol derived from the manager action. |
| `wf06Request.sourceExperimentRunId` | Cohort source when applicable. |
| `wf06Request.memorySourceExperimentRunId` | Frozen-memory source when applicable. |

---

# WF-07 - WAF Triage - Evaluation and Export

## Evaluation Form / Normalize Evaluation Request

| Key | Meaning |
|---|---|
| `evaluationName` | Human-readable evaluation identifier; a deterministic default is generated when omitted. |
| `baselineExperimentRunId` | Completed memory-disabled run. |
| `treatmentExperimentRunId` | Completed memory-enabled paired run. |
| `protocol` | `TEMPORAL_HOLDOUT_FROZEN_MEMORY` for new evaluations. |
| `minimumGroundTruthVotes` | Minimum independent unanimous GROUND_TRUTH votes used when no adjudication exists. |
| `bootstrapIterations` | Number of paired cluster-bootstrap iterations; 0 is useful for smoke tests, final thesis should use the frozen scientific setting. |
| `bootstrapSeed` | Deterministic random seed for the bootstrap. |
| `minimumGroupSize` | Minimum sample size before stratified subgroup results should be interpreted. |
| `inputCostPerMillion` | Optional input-token price used only for cost reporting. |
| `outputCostPerMillion` | Optional output-token price used only for cost reporting. |
| `costCurrency` | Currency label for optional cost calculations, e.g. `USD`. |
| `sourceRevision` | Optional explicit code/workflow revision recorded with the evaluation. |
| `artifactRevision` | Revision stamped by the constrained deployment helper; not entered by the form user. |

## Load Paired Evaluation Dataset

| Key | Meaning |
|---|---|
| `evaluation_dataset` | Database-built paired evaluation object containing run metadata, checks, and per-event pairs. |
| `groundTruthLabel` | Resolved independent binary truth for one event. |
| `baselineClassification` | Baseline attempt-1 prediction for the event. |
| `treatmentClassification` | Treatment attempt-1 prediction for the same event. |
| `contentHash` | Duplicate/campaign cluster key used for sensitivity analysis/bootstrap clustering. |

## Compute evaluation metrics

| Key | Meaning |
|---|---|
| `confusion` | Strict confusion-matrix structure including model abstentions/manual-review predictions. |
| `actualTruePositive` | Ground-truth malicious bucket in the confusion structure. |
| `actualFalsePositive` | Ground-truth benign bucket in the confusion structure. |
| `predictedTruePositive` | Count predicted malicious. |
| `predictedFalsePositive` | Count predicted benign/false-positive. |
| `predictedNeedsManualReview` | Count of abstentions/escalations. |
| `macroF1` | Mean of class-specific strict F1 values. |
| `maliciousPrecision` | Precision of `TRUE_POSITIVE` predictions. |
| `maliciousRecall` | Strict recall on malicious ground truth. |
| `unsafeFalseNegativeRate` | Malicious cases incorrectly predicted `FALSE_POSITIVE`. |
| `benignFalsePositiveRate` | Benign cases incorrectly predicted malicious. |
| `manualReviewRate` | Fraction predicted `NEEDS_MANUAL_REVIEW`. |
| `automaticCoverage` | Fraction receiving an automatic TP/FP classification rather than abstention. |
| `automaticDecisionAccuracy` | Accuracy among automatically classified cases. |
| `safeHandlingRecall` | Malicious cases either correctly detected or escalated to manual review. |
| `exactCorrect` | Number of predictions exactly equal to ground truth. |
| `inputTokens` | Aggregate/row input-token usage used for efficiency/cost reporting. |
| `outputTokens` | Aggregate/row output-token usage. |
| `latencyMs` | Inference latency used for runtime summaries. |

## Paired inference / bootstrap / persisted evaluation

| Key | Meaning |
|---|---|
| `mcnemar` | Exact McNemar paired-correctness result. |
| `bootstrap` | Cluster-bootstrap result object. |
| `bootstrapSeed` | Seed recorded in statistical output for reproducibility. |
| `metricAlgorithmVersion` | Version marker for the deterministic evaluation implementation. |
| `evaluationId` / `experimentEvaluationId` | Persisted evaluation primary key returned after storage. |
| `baselineMetrics` | Complete metric object for the memory-disabled condition. |
| `treatmentMetrics` | Complete metric object for the memory-enabled condition. |
| `metricDifferences` | Treatment-minus-baseline effect sizes. |
| `pairedEventCount` | Number of events successfully paired and scored. |
| `unresolvedGroundTruthCount` | Events lacking resolvable independent ground truth; final evaluation should block rather than silently drop these. |
| `baselineMemoryRetrievalCount` | Memory retrievals detected in the baseline; must be zero for a valid RQ1 baseline. |
| `treatmentMemoryRetrievalCount` | Number of treatment retrieval provenance rows/hits. |
| `createdAt` | Evaluation creation timestamp. |

---

# Cross-workflow research keys

These keys are especially important because they appear repeatedly across several workflows.

| Key | Meaning |
|---|---|
| `event_id` / `eventId` | One normalized WAF event. |
| `triage_result_id` / `triageResultId` | Immutable attempt-1 AI prediction record. |
| `analyst_validation_id` / `analystValidationId` | Human validation/correction record, separate from the AI result. |
| `memory_id` / `memoryId` | Persistent analyst-validated reusable memory. |
| `experiment_run_id` / `experimentRunId` | One frozen experimental condition/cohort run. |
| `context_version_id` / `contextVersionId` | Versioned static organization/application/listener context. |
| `memoryEnabled` / `memory_enabled` | Primary RQ1 treatment switch. |
| `classification` | Context-dependent TP/FP/manual-review label; check whether the surrounding object is model output or analyst validation. |
| `validationPurpose` / `validation_purpose` | Separates adaptive FEEDBACK from independent GROUND_TRUTH/ADJUDICATION. |
| `reusableKnowledge` / `reusable_knowledge` | Explicit analyst decision that a FEEDBACK comment may become persistent memory. |
| `endpointPattern` / `endpoint_pattern` | Memory endpoint scope; under PATH_V2 this is a normalized path, not the complete dynamic URI. |
| `retrievalMethod` / `retrieval_method` | How a memory was matched to an event; stored as provenance, not inferred after the fact. |
| `retrievalRank` / `retrieval_rank` | Ordering of the retrieved memory in the bounded model context. |
| `content_hash` / `contentHash` | Stable event-content fingerprint used for duplicate/campaign sensitivity and bootstrap clustering. |

## Maintenance rule

When a workflow introduces, renames, or removes a business/runtime data key, update this file in the same PR. The goal is that a key copied from an n8n node can be found here with Ctrl+F and understood without reverse-engineering the node code.

