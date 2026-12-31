WITH ins_result AS (
  INSERT INTO triage_result (
    experiment_run_id, event_id, attempt_number, memory_enabled,
    classification, confidence, rationale, evidence, recommended_action,
    model_provider, model_name, model_version, prompt_version,
    input_tokens, output_tokens, latency_ms, response_metadata
  ) VALUES (
    $1, $2, 1, $3,
    $4, $5, $6, $7::jsonb, $8,
    $9, $10, $11, $12,
    $13, $14, $15, $16::jsonb
  )
  RETURNING triage_result_id, created_at
),
ins_context AS (
  INSERT INTO triage_context_usage (triage_result_id, context_version_id, usage_role)
  SELECT ir.triage_result_id, ctx.context_version_id, ctx.usage_role
  FROM ins_result ir
  CROSS JOIN LATERAL unnest($17::bigint[], $18::text[]) AS ctx(context_version_id, usage_role)
  RETURNING context_version_id
),
ins_memory AS (
  INSERT INTO memory_retrieval (triage_result_id, memory_id, retrieval_rank, retrieval_method)
  SELECT ir.triage_result_id, mem.memory_id, mem.retrieval_rank, mem.retrieval_method
  FROM ins_result ir
  CROSS JOIN LATERAL unnest($19::bigint[], $20::int[], $21::text[]) AS mem(memory_id, retrieval_rank, retrieval_method)
  RETURNING memory_id
)
SELECT ir.triage_result_id, ir.created_at,
       (SELECT COUNT(*) FROM ins_context) AS context_usage_rows_inserted,
       (SELECT COUNT(*) FROM ins_memory) AS memory_retrieval_rows_inserted
FROM ins_result ir;
