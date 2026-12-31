WITH input AS (
  SELECT
    $1::bigint AS experiment_run_id,
    $2::bigint AS current_event_id,
    $3::timestamptz AS current_event_time,
    $4::text AS application_key,
    $5::text AS rule_id,
    $6::text AS request_uri,
    COALESCE(
      NULLIF(
        btrim(
          regexp_replace(
            split_part(split_part($6::text, '#', 1), '?', 1),
            '^[A-Za-z][A-Za-z0-9+.-]*://[^/]+',
            ''
          )
        ),
        ''
      ),
      '/'
    ) AS request_path,
    $7::text AS match_variable,
    $8::text AS listener_key,
    $9::text AS rule_family
),
protocol AS (
  SELECT COALESCE(
    definition.memory_protocol,
    CASE WHEN run.memory_enabled THEN 'ONLINE_ADAPTIVE' ELSE 'NONE' END
  ) AS memory_protocol
  FROM public.experiment_run run
  JOIN input i
    ON i.experiment_run_id = run.experiment_run_id
  LEFT JOIN public.experiment_run_memory_definition definition
    ON definition.experiment_run_id = run.experiment_run_id
),
current_position AS (
  SELECT cohort.sequence_number
  FROM public.experiment_run_event cohort
  JOIN input i
    ON i.experiment_run_id = cohort.experiment_run_id
   AND i.current_event_id = cohort.event_id
),
online_eligible AS (
  SELECT
    memory.*,
    source_event.event_time AS source_event_time,
    source_position.sequence_number AS source_sequence_number,
    current_position.sequence_number AS current_sequence_number
  FROM public.memory_item memory
  JOIN public.analyst_validation validation
    ON memory.source_validation_id = validation.analyst_validation_id
  JOIN public.triage_result source_result
    ON validation.triage_result_id = source_result.triage_result_id
  JOIN public.waf_event source_event
    ON source_result.event_id = source_event.event_id
  JOIN input i ON true
  JOIN protocol p
    ON p.memory_protocol = 'ONLINE_ADAPTIVE'
  LEFT JOIN public.experiment_run_event source_position
    ON source_position.experiment_run_id = i.experiment_run_id
   AND source_position.event_id = source_event.event_id
  LEFT JOIN current_position ON true
  WHERE memory.status = 'VALIDATED'
    AND source_result.experiment_run_id = i.experiment_run_id
    AND (
      (
        current_position.sequence_number IS NOT NULL
        AND source_position.sequence_number IS NOT NULL
        AND source_position.sequence_number < current_position.sequence_number
      )
      OR
      (
        current_position.sequence_number IS NULL
        AND source_event.event_time < i.current_event_time
      )
    )
),
frozen_eligible AS (
  SELECT
    memory.*,
    source_event.event_time AS source_event_time,
    NULL::integer AS source_sequence_number,
    current_position.sequence_number AS current_sequence_number
  FROM public.experiment_run_memory_snapshot snapshot
  JOIN public.memory_item memory
    ON memory.memory_id = snapshot.memory_id
   AND memory.version = snapshot.memory_version
   AND memory.source_validation_id = snapshot.source_validation_id
  JOIN public.analyst_validation validation
    ON validation.analyst_validation_id = snapshot.source_validation_id
  JOIN public.triage_result source_result
    ON source_result.triage_result_id = validation.triage_result_id
  JOIN public.waf_event source_event
    ON source_event.event_id = source_result.event_id
  JOIN input i
    ON i.experiment_run_id = snapshot.experiment_run_id
  JOIN protocol p
    ON p.memory_protocol = 'FROZEN_PRIOR_PERIOD'
  LEFT JOIN current_position ON true
),
eligible AS (
  SELECT * FROM online_eligible
  UNION ALL
  SELECT * FROM frozen_eligible
),
ranked AS (
  SELECT
    memory.memory_id,
    1 AS rank_tier,
    CASE
      WHEN memory.endpoint_pattern IS NOT NULL THEN 'NORMALIZED_PATH_V2'
      ELSE 'STRUCTURED_PATH_V2'
    END AS retrieval_method
  FROM eligible memory
  JOIN input i ON true
  WHERE memory.application_key = i.application_key
    AND memory.rule_id = i.rule_id
    AND (memory.listener_key IS NULL OR memory.listener_key = i.listener_key)
    AND (memory.endpoint_pattern IS NOT NULL OR memory.match_variable_pattern IS NOT NULL)
    AND (memory.endpoint_pattern IS NULL OR memory.endpoint_pattern = i.request_path)
    AND (memory.match_variable_pattern IS NULL OR memory.match_variable_pattern = i.match_variable)

  UNION ALL

  SELECT memory.memory_id, 2, 'STRUCTURED_PATH_V2'
  FROM eligible memory
  JOIN input i ON true
  WHERE memory.application_key = i.application_key
    AND memory.rule_id = i.rule_id
    AND (memory.listener_key IS NULL OR memory.listener_key = i.listener_key)
    AND memory.endpoint_pattern IS NULL
    AND memory.match_variable_pattern IS NULL

  UNION ALL

  SELECT
    memory.memory_id,
    3,
    CASE
      WHEN memory.endpoint_pattern IS NOT NULL THEN 'NORMALIZED_PATH_V2'
      ELSE 'STRUCTURED_PATH_V2'
    END
  FROM eligible memory
  JOIN input i ON true
  WHERE memory.listener_key = i.listener_key
    AND memory.rule_id = i.rule_id
    AND (memory.application_key IS NULL OR memory.application_key = i.application_key)
    AND (memory.endpoint_pattern IS NULL OR memory.endpoint_pattern = i.request_path)
    AND (memory.match_variable_pattern IS NULL OR memory.match_variable_pattern = i.match_variable)

  UNION ALL

  SELECT
    memory.memory_id,
    4,
    CASE
      WHEN memory.endpoint_pattern IS NOT NULL THEN 'NORMALIZED_PATH_V2'
      ELSE 'STRUCTURED_PATH_V2'
    END
  FROM eligible memory
  JOIN input i ON true
  WHERE memory.application_key = i.application_key
    AND (memory.listener_key IS NULL OR memory.listener_key = i.listener_key)
    AND i.rule_family IS NOT NULL
    AND memory.rule_family = i.rule_family
    AND memory.rule_id IS NULL
    AND (memory.endpoint_pattern IS NULL OR memory.endpoint_pattern = i.request_path)
    AND (memory.match_variable_pattern IS NULL OR memory.match_variable_pattern = i.match_variable)
),
best AS (
  SELECT DISTINCT ON (memory_id)
    memory_id,
    rank_tier,
    retrieval_method
  FROM ranked
  ORDER BY memory_id, rank_tier
),
top5 AS (
  SELECT
    memory.memory_id,
    memory.fact,
    memory.application_key,
    memory.listener_key,
    memory.rule_id,
    memory.rule_family,
    memory.endpoint_pattern,
    memory.match_variable_pattern,
    best.rank_tier,
    best.retrieval_method,
    ROW_NUMBER() OVER (
      ORDER BY best.rank_tier, memory.memory_id
    ) AS retrieval_rank
  FROM best
  JOIN public.memory_item memory
    ON memory.memory_id = best.memory_id
  ORDER BY best.rank_tier, memory.memory_id
  LIMIT 5
)
SELECT COALESCE(
  (
    SELECT jsonb_agg(
      jsonb_build_object(
        'memoryId', memory_id,
        'fact', fact,
        'applicationKey', application_key,
        'listenerKey', listener_key,
        'ruleId', rule_id,
        'ruleFamily', rule_family,
        'endpointPattern', endpoint_pattern,
        'matchVariablePattern', match_variable_pattern,
        'retrievalMethod', retrieval_method,
        'retrievalRank', retrieval_rank
      )
      ORDER BY retrieval_rank
    )
    FROM top5
  ),
  '[]'::jsonb
) AS memories
FROM input;
