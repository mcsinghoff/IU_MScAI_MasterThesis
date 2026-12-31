WITH parameters AS (
    SELECT :'record_id'::bigint AS triage_result_id
),
target AS (
    SELECT
        tr.triage_result_id,
        tr.experiment_run_id,
        er.run_name,
        er.status AS experiment_status,
        tr.event_id,
        tr.attempt_number,
        tr.memory_enabled,
        tr.classification,
        tr.confidence,
        tr.rationale,
        tr.evidence,
        tr.recommended_action,
        tr.model_provider,
        tr.model_name,
        tr.model_version,
        tr.prompt_version,
        tr.input_tokens,
        tr.output_tokens,
        tr.latency_ms,
        tr.response_metadata,
        tr.created_at
    FROM public.triage_result tr
    JOIN public.experiment_run er
      ON er.experiment_run_id = tr.experiment_run_id
    JOIN parameters p
      ON p.triage_result_id = tr.triage_result_id
),
event_data AS (
    SELECT
        e.event_id,
        e.source_event_id,
        e.source_type,
        e.import_batch,
        e.event_time,
        e.application_key,
        e.listener_key,
        e.hostname,
        e.environment,
        e.waf_mode,
        e.rule_id,
        e.rule_group,
        e.message,
        e.action,
        e.request_method,
        e.request_uri,
        e.match_variable,
        e.match_value,
        e.client_id_pseudonym,
        e.content_hash,
        e.normalized_event,
        e.imported_at
    FROM public.waf_event e
    JOIN target t ON t.event_id = e.event_id
),
context_data AS (
    SELECT COALESCE(
        jsonb_agg(
            jsonb_build_object(
                'usageRole', tcu.usage_role,
                'contextVersionId', cv.context_version_id,
                'scopeType', cv.scope_type,
                'scopeKey', cv.scope_key,
                'version', cv.version,
                'sourcePath', cv.source_path,
                'sourceCommit', cv.source_commit,
                'contentHash', cv.content_hash,
                'contentMarkdown', cv.content_markdown,
                'runtimeContext', cv.runtime_context,
                'isActiveNow', cv.is_active
            )
            ORDER BY tcu.usage_role, cv.context_version_id
        ),
        '[]'::jsonb
    ) AS value
    FROM target t
    JOIN public.triage_context_usage tcu
      ON tcu.triage_result_id = t.triage_result_id
    JOIN public.context_version cv
      ON cv.context_version_id = tcu.context_version_id
),
memory_data AS (
    SELECT COALESCE(
        jsonb_agg(
            jsonb_build_object(
                'memoryRetrievalId', mr.memory_retrieval_id,
                'memoryId', mi.memory_id,
                'retrievalRank', mr.retrieval_rank,
                'retrievalMethod', mr.retrieval_method,
                'similarityScore', mr.similarity_score,
                'retrievedAt', mr.retrieved_at,
                'status', mi.status,
                'version', mi.version,
                'applicationKey', mi.application_key,
                'listenerKey', mi.listener_key,
                'ruleId', mi.rule_id,
                'ruleFamily', mi.rule_family,
                'endpointPattern', mi.endpoint_pattern,
                'matchVariablePattern', mi.match_variable_pattern,
                'fact', mi.fact,
                'structuredMemory', mi.structured_memory,
                'sourceValidationId', mi.source_validation_id
            )
            ORDER BY mr.retrieval_rank, mr.memory_retrieval_id
        ),
        '[]'::jsonb
    ) AS value
    FROM target t
    JOIN public.memory_retrieval mr
      ON mr.triage_result_id = t.triage_result_id
    JOIN public.memory_item mi
      ON mi.memory_id = mr.memory_id
),
validation_data AS (
    SELECT COALESCE(
        jsonb_agg(
            jsonb_build_object(
                'analystValidationId', av.analyst_validation_id,
                'analystKey', av.analyst_key,
                'validationPurpose', av.validation_purpose,
                'classification', av.classification,
                'comment', av.comment,
                'reusableKnowledge', av.reusable_knowledge,
                'validatedAt', av.validated_at
            )
            ORDER BY av.analyst_validation_id
        ),
        '[]'::jsonb
    ) AS value
    FROM target t
    JOIN public.analyst_validation av
      ON av.triage_result_id = t.triage_result_id
)
SELECT jsonb_pretty(
    jsonb_build_object(
        'diagnostic', 'triage-provenance',
        'generatedAt', NOW(),
        'requestedTriageResultId', (SELECT triage_result_id FROM parameters),
        'found', EXISTS(SELECT 1 FROM target),
        'triageResult', (SELECT to_jsonb(t) FROM target t),
        'event', (SELECT to_jsonb(e) FROM event_data e),
        'contextUsage', (SELECT value FROM context_data),
        'memoryRetrievals', (SELECT value FROM memory_data),
        'analystValidations', (SELECT value FROM validation_data)
    )
);
