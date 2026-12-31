BEGIN;

-- Migration 013 aligns the frozen-memory implementation with the primary
-- temporal-holdout protocol documented for the thesis. A Month-1 source run
-- may now be either:
--   1. ONLINE_ADAPTIVE: memory was enabled while the source run executed; or
--   2. POST_HOC_FEEDBACK: the source run was memory-disabled, completed first,
--      and only afterwards received FEEDBACK from which validated reusable
--      memories were created.
--
-- Existing experiment rows are not rewritten. In particular, a post-hoc
-- source remains truthfully recorded as memory_enabled=false / protocol NONE.

DO $prerequisites$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM generate_series(1, 12) AS required(version)
        WHERE NOT EXISTS (
            SELECT 1
            FROM public.schema_migration migration
            WHERE migration.version = required.version
        )
    ) THEN
        RAISE EXCEPTION 'Migration 013 requires migrations 001 through 012';
    END IF;
END;
$prerequisites$;

ALTER TABLE public.experiment_run_memory_definition
    ADD COLUMN IF NOT EXISTS memory_source_mode text;

DO $constraint$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_constraint constraint_row
        JOIN pg_catalog.pg_class table_row
          ON table_row.oid = constraint_row.conrelid
        JOIN pg_catalog.pg_namespace namespace_row
          ON namespace_row.oid = table_row.relnamespace
        WHERE namespace_row.nspname = 'public'
          AND table_row.relname = 'experiment_run_memory_definition'
          AND constraint_row.conname = 'experiment_run_memory_definition_source_mode_check'
    ) THEN
        ALTER TABLE public.experiment_run_memory_definition
            ADD CONSTRAINT experiment_run_memory_definition_source_mode_check
            CHECK (
                memory_source_mode IS NULL
                OR memory_source_mode IN ('ONLINE_ADAPTIVE', 'POST_HOC_FEEDBACK')
            );
    END IF;
END;
$constraint$;

CREATE OR REPLACE FUNCTION public.resolve_memory_source_mode_v1(
    p_source_experiment_run_id bigint
)
RETURNS text
LANGUAGE plpgsql
STABLE
SET search_path = pg_catalog, public
AS $function$
DECLARE
    v_status text;
    v_memory_enabled boolean;
    v_completed_at timestamptz;
    v_memory_protocol text;
    v_feedback_count integer := 0;
    v_feedback_before_completion_count integer := 0;
    v_reusable_memory_count integer := 0;
BEGIN
    IF p_source_experiment_run_id IS NULL OR p_source_experiment_run_id <= 0 THEN
        RAISE EXCEPTION 'memory source experiment run ID must be a positive integer';
    END IF;

    SELECT
        run.status,
        run.memory_enabled,
        run.completed_at,
        definition.memory_protocol
    INTO
        v_status,
        v_memory_enabled,
        v_completed_at,
        v_memory_protocol
    FROM public.experiment_run run
    LEFT JOIN public.experiment_run_memory_definition definition
      ON definition.experiment_run_id = run.experiment_run_id
    WHERE run.experiment_run_id = p_source_experiment_run_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'memory source experiment_run_id % was not found',
            p_source_experiment_run_id;
    END IF;

    IF v_status <> 'COMPLETED' THEN
        RAISE EXCEPTION 'memory source experiment_run_id % must be COMPLETED',
            p_source_experiment_run_id;
    END IF;

    IF v_memory_enabled THEN
        IF v_memory_protocol IS DISTINCT FROM 'ONLINE_ADAPTIVE' THEN
            RAISE EXCEPTION
                'memory-enabled source experiment_run_id % must use ONLINE_ADAPTIVE',
                p_source_experiment_run_id;
        END IF;
        RETURN 'ONLINE_ADAPTIVE';
    END IF;

    IF v_memory_protocol IS DISTINCT FROM 'NONE' THEN
        RAISE EXCEPTION
            'memory-disabled post-hoc source experiment_run_id % must use memory protocol NONE',
            p_source_experiment_run_id;
    END IF;

    IF v_completed_at IS NULL THEN
        RAISE EXCEPTION
            'post-hoc source experiment_run_id % must have completed_at recorded',
            p_source_experiment_run_id;
    END IF;

    SELECT
        COUNT(*)::integer,
        COUNT(*) FILTER (
            WHERE validation.validated_at < v_completed_at
        )::integer
    INTO
        v_feedback_count,
        v_feedback_before_completion_count
    FROM public.analyst_validation validation
    JOIN public.triage_result result
      ON result.triage_result_id = validation.triage_result_id
    WHERE result.experiment_run_id = p_source_experiment_run_id
      AND result.attempt_number = 1
      AND validation.validation_purpose = 'FEEDBACK';

    IF v_feedback_count <= 0 THEN
        RAISE EXCEPTION
            'post-hoc source experiment_run_id % contains no FEEDBACK validations',
            p_source_experiment_run_id;
    END IF;

    IF v_feedback_before_completion_count > 0 THEN
        RAISE EXCEPTION
            'post-hoc source experiment_run_id % contains FEEDBACK recorded before run completion',
            p_source_experiment_run_id;
    END IF;

    SELECT COUNT(*)::integer
    INTO v_reusable_memory_count
    FROM public.memory_item memory
    JOIN public.analyst_validation validation
      ON validation.analyst_validation_id = memory.source_validation_id
    JOIN public.triage_result result
      ON result.triage_result_id = validation.triage_result_id
    WHERE result.experiment_run_id = p_source_experiment_run_id
      AND result.attempt_number = 1
      AND validation.validation_purpose = 'FEEDBACK'
      AND validation.reusable_knowledge = true
      AND btrim(COALESCE(validation.comment, '')) <> ''
      AND memory.status = 'VALIDATED';

    IF v_reusable_memory_count <= 0 THEN
        RAISE EXCEPTION
            'post-hoc source experiment_run_id % contains no validated reusable memory',
            p_source_experiment_run_id;
    END IF;

    RETURN 'POST_HOC_FEEDBACK';
END;
$function$;

REVOKE ALL ON FUNCTION public.resolve_memory_source_mode_v1(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.resolve_memory_source_mode_v1(bigint) TO waf_triage_agent;

-- Preserve migration-011 behavior for baseline, online-adaptive, and resume
-- requests. Only CREATE_FROZEN_TREATMENT with a POST_HOC_FEEDBACK source needs
-- the new creation path.
DO $rename_resolver$
BEGIN
    IF to_regprocedure('public.resolve_experiment_run_v1_pre013(jsonb)') IS NULL THEN
        ALTER FUNCTION public.resolve_experiment_run_v1(jsonb)
            RENAME TO resolve_experiment_run_v1_pre013;
    END IF;
END;
$rename_resolver$;

CREATE OR REPLACE FUNCTION public.resolve_experiment_run_v1(p_request jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = pg_catalog, public
AS $function$
DECLARE
    v_action text := upper(btrim(COALESCE(p_request->>'action', '')));
    v_run_name text := NULLIF(btrim(COALESCE(p_request->>'runName', '')), '');
    v_source_experiment_run_id bigint;
    v_memory_source_experiment_run_id bigint;
    v_source public.experiment_run%ROWTYPE;
    v_run public.experiment_run%ROWTYPE;
    v_existing_request public.experiment_run_request%ROWTYPE;
    v_source_mode text;
    v_existing_count integer := 0;
    v_created boolean := false;
    v_result jsonb;
BEGIN
    IF p_request IS NULL OR jsonb_typeof(p_request) <> 'object' THEN
        RAISE EXCEPTION 'WF-06 run management request must be a JSON object';
    END IF;

    IF v_action <> 'CREATE_FROZEN_TREATMENT' THEN
        RETURN public.resolve_experiment_run_v1_pre013(p_request);
    END IF;

    IF NULLIF(btrim(COALESCE(p_request->>'experimentRunId', '')), '') IS NOT NULL THEN
        RAISE EXCEPTION 'CREATE_FROZEN_TREATMENT creates a new run and does not accept experimentRunId';
    END IF;

    IF v_run_name IS NULL OR length(v_run_name) > 200 THEN
        RAISE EXCEPTION 'runName must contain 1-200 non-whitespace characters for create actions';
    END IF;

    IF btrim(COALESCE(p_request->>'sourceExperimentRunId', '')) !~ '^[1-9][0-9]*$' THEN
        RAISE EXCEPTION 'sourceExperimentRunId must be a positive integer';
    END IF;
    v_source_experiment_run_id := (p_request->>'sourceExperimentRunId')::bigint;

    IF btrim(COALESCE(p_request->>'memorySourceExperimentRunId', '')) !~ '^[1-9][0-9]*$' THEN
        RAISE EXCEPTION 'memorySourceExperimentRunId must be a positive integer';
    END IF;
    v_memory_source_experiment_run_id :=
        (p_request->>'memorySourceExperimentRunId')::bigint;

    SELECT source_run.*
    INTO v_source
    FROM public.experiment_run source_run
    WHERE source_run.experiment_run_id = v_source_experiment_run_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'sourceExperimentRunId % was not found',
            v_source_experiment_run_id;
    END IF;
    IF v_source.status <> 'COMPLETED' THEN
        RAISE EXCEPTION 'sourceExperimentRunId % must be COMPLETED before it can be cloned',
            v_source_experiment_run_id;
    END IF;
    IF v_source.memory_enabled THEN
        RAISE EXCEPTION 'sourceExperimentRunId % must be a memory-disabled baseline',
            v_source_experiment_run_id;
    END IF;
    IF v_source.model_provider <> 'OpenAI'
       OR v_source.prompt_version <> 'waf-triage-v1' THEN
        RAISE EXCEPTION 'sourceExperimentRunId % is not compatible with WF-02 v1',
            v_source_experiment_run_id;
    END IF;

    v_source_mode := public.resolve_memory_source_mode_v1(
        v_memory_source_experiment_run_id
    );

    -- The pre-013 resolver already handles the established online-adaptive
    -- source mode. Delegate to retain its exact legacy behavior.
    IF v_source_mode = 'ONLINE_ADAPTIVE' THEN
        v_result := public.resolve_experiment_run_v1_pre013(p_request);
        RETURN v_result || jsonb_build_object('memorySourceMode', v_source_mode);
    END IF;

    SELECT COUNT(*)::integer
    INTO v_existing_count
    FROM public.experiment_run existing_run
    WHERE existing_run.run_name = v_run_name;

    IF v_existing_count > 1 THEN
        RAISE EXCEPTION 'runName % is ambiguous because multiple experiment_run rows already use it',
            v_run_name;
    END IF;

    IF v_existing_count = 1 THEN
        SELECT existing_run.*
        INTO v_run
        FROM public.experiment_run existing_run
        WHERE existing_run.run_name = v_run_name;

        IF v_run.memory_enabled IS DISTINCT FROM true
           OR v_run.model_provider IS DISTINCT FROM v_source.model_provider
           OR v_run.model_name IS DISTINCT FROM v_source.model_name
           OR v_run.model_version IS DISTINCT FROM v_source.model_version
           OR v_run.prompt_version IS DISTINCT FROM v_source.prompt_version
           OR v_run.configuration IS DISTINCT FROM v_source.configuration THEN
            RAISE EXCEPTION 'runName % already exists with a different experimental condition',
                v_run_name;
        END IF;

        SELECT request.*
        INTO v_existing_request
        FROM public.experiment_run_request request
        WHERE request.experiment_run_id = v_run.experiment_run_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION
                'runName % belongs to a legacy run without run-management provenance; use RESUME with its run ID or choose a new runName',
                v_run_name;
        END IF;

        IF v_existing_request.create_action IS DISTINCT FROM 'CREATE_FROZEN_TREATMENT'
           OR v_existing_request.source_experiment_run_id
              IS DISTINCT FROM v_source_experiment_run_id
           OR v_existing_request.memory_source_experiment_run_id
              IS DISTINCT FROM v_memory_source_experiment_run_id THEN
            RAISE EXCEPTION 'runName % already exists with different run-management provenance',
                v_run_name;
        END IF;
    ELSE
        INSERT INTO public.experiment_run (
            run_name,
            memory_enabled,
            model_provider,
            model_name,
            model_version,
            prompt_version,
            configuration,
            status
        )
        VALUES (
            v_run_name,
            true,
            v_source.model_provider,
            v_source.model_name,
            v_source.model_version,
            v_source.prompt_version,
            v_source.configuration,
            'PLANNED'
        )
        RETURNING * INTO v_run;

        INSERT INTO public.experiment_run_request (
            experiment_run_id,
            create_action,
            source_experiment_run_id,
            memory_source_experiment_run_id
        )
        VALUES (
            v_run.experiment_run_id,
            'CREATE_FROZEN_TREATMENT',
            v_source_experiment_run_id,
            v_memory_source_experiment_run_id
        );

        v_created := true;
    END IF;

    RETURN jsonb_build_object(
        'action', 'CREATE_FROZEN_TREATMENT',
        'created', v_created,
        'reusedByRunName', NOT v_created,
        'experimentRunId', v_run.experiment_run_id,
        'runName', v_run.run_name,
        'memoryEnabled', v_run.memory_enabled,
        'modelProvider', v_run.model_provider,
        'modelName', v_run.model_name,
        'modelVersion', v_run.model_version,
        'promptVersion', v_run.prompt_version,
        'configuration', v_run.configuration,
        'status', v_run.status,
        'sourceExperimentRunId', v_source_experiment_run_id,
        'memorySourceExperimentRunId', v_memory_source_experiment_run_id,
        'memorySourceMode', v_source_mode,
        'requestedMemoryProtocol', 'FROZEN_PRIOR_PERIOD'
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.resolve_experiment_run_v1(jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.resolve_experiment_run_v1(jsonb) TO waf_triage_agent;

-- Preserve the migration-007 implementation. The wrapper materializes an
-- immutable snapshot for either accepted source mode before delegating to the
-- original function. Because the definition already exists, the pre-013
-- function follows its existing validation/resume path without rewriting the
-- source run's experimental condition.
DO $rename_prepare$
BEGIN
    IF to_regprocedure(
        'public.prepare_experiment_batch_v2_pre013(bigint,jsonb,bigint,integer,text,bigint,timestamptz,timestamptz,jsonb,jsonb,integer)'
    ) IS NULL THEN
        ALTER FUNCTION public.prepare_experiment_batch_v2(
            bigint, jsonb, bigint, integer, text, bigint,
            timestamptz, timestamptz, jsonb, jsonb, integer
        ) RENAME TO prepare_experiment_batch_v2_pre013;
    END IF;
END;
$rename_prepare$;

CREATE OR REPLACE FUNCTION public.prepare_experiment_batch_v2(
    p_experiment_run_id bigint,
    p_event_ids jsonb DEFAULT '[]'::jsonb,
    p_source_experiment_run_id bigint DEFAULT NULL,
    p_max_events integer DEFAULT 25,
    p_memory_protocol text DEFAULT NULL,
    p_memory_source_experiment_run_id bigint DEFAULT NULL,
    p_event_from timestamptz DEFAULT NULL,
    p_event_until timestamptz DEFAULT NULL,
    p_application_keys jsonb DEFAULT '[]'::jsonb,
    p_listener_keys jsonb DEFAULT '[]'::jsonb,
    p_lease_seconds integer DEFAULT 7200
)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = pg_catalog, public
AS $function$
DECLARE
    v_protocol text;
    v_run public.experiment_run%ROWTYPE;
    v_existing_definition public.experiment_run_memory_definition%ROWTYPE;
    v_source_mode text;
    v_source_max_event_time timestamptz;
    v_target_min_event_time timestamptz;
    v_snapshot_count integer := 0;
    v_snapshot_fingerprint text := md5('');
    v_result jsonb;
BEGIN
    IF p_experiment_run_id IS NULL OR p_experiment_run_id <= 0 THEN
        RAISE EXCEPTION 'experiment_run_id must be a positive integer';
    END IF;

    PERFORM pg_advisory_xact_lock(
        hashtextextended('wf06-batch-v2:' || p_experiment_run_id::text, 0)
    );

    SELECT run.*
    INTO v_run
    FROM public.experiment_run run
    WHERE run.experiment_run_id = p_experiment_run_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'experiment_run_id % was not found', p_experiment_run_id;
    END IF;

    SELECT definition.*
    INTO v_existing_definition
    FROM public.experiment_run_memory_definition definition
    WHERE definition.experiment_run_id = p_experiment_run_id;

    v_protocol := upper(NULLIF(btrim(COALESCE(p_memory_protocol, '')), ''));
    IF v_protocol = 'AUTO' THEN
        v_protocol := NULL;
    END IF;
    IF v_protocol IS NULL THEN
        v_protocol := CASE
            WHEN v_existing_definition.experiment_run_id IS NOT NULL
                THEN v_existing_definition.memory_protocol
            WHEN v_run.memory_enabled THEN 'ONLINE_ADAPTIVE'
            ELSE 'NONE'
        END;
    END IF;

    IF v_protocol = 'FROZEN_PRIOR_PERIOD'
       AND v_existing_definition.experiment_run_id IS NULL THEN
        IF v_run.status <> 'PLANNED' THEN
            RAISE EXCEPTION
                'a frozen memory snapshot may be created only while experiment_run.status=PLANNED';
        END IF;
        IF p_source_experiment_run_id IS NULL THEN
            RAISE EXCEPTION 'frozen treatment requires a baseline cohort clone';
        END IF;
        IF p_memory_source_experiment_run_id IS NULL THEN
            RAISE EXCEPTION 'memory_source_experiment_run_id is required for FROZEN_PRIOR_PERIOD';
        END IF;

        v_source_mode := public.resolve_memory_source_mode_v1(
            p_memory_source_experiment_run_id
        );

        SELECT MAX(event.event_time)
        INTO v_source_max_event_time
        FROM public.experiment_run_event source_cohort
        JOIN public.waf_event event
          ON event.event_id = source_cohort.event_id
        WHERE source_cohort.experiment_run_id = p_memory_source_experiment_run_id;

        IF v_source_max_event_time IS NULL THEN
            RAISE EXCEPTION 'memory source run has no causally ordered WF-06 cohort';
        END IF;

        SELECT MIN(event.event_time)
        INTO v_target_min_event_time
        FROM public.experiment_run_event baseline_cohort
        JOIN public.waf_event event
          ON event.event_id = baseline_cohort.event_id
        WHERE baseline_cohort.experiment_run_id = p_source_experiment_run_id;

        IF v_target_min_event_time IS NULL THEN
            RAISE EXCEPTION 'baseline run has no causally ordered WF-06 cohort';
        END IF;
        IF v_source_max_event_time >= v_target_min_event_time THEN
            RAISE EXCEPTION 'memory source period must end before the held-out baseline cohort begins';
        END IF;

        WITH candidate AS (
            SELECT
                memory.memory_id,
                memory.version,
                memory.source_validation_id
            FROM public.memory_item memory
            JOIN public.analyst_validation validation
              ON validation.analyst_validation_id = memory.source_validation_id
            JOIN public.triage_result result
              ON result.triage_result_id = validation.triage_result_id
            WHERE result.experiment_run_id = p_memory_source_experiment_run_id
              AND result.attempt_number = 1
              AND validation.validation_purpose = 'FEEDBACK'
              AND validation.reusable_knowledge = true
              AND btrim(COALESCE(validation.comment, '')) <> ''
              AND memory.status = 'VALIDATED'
        )
        SELECT
            COUNT(*)::integer,
            md5(COALESCE(string_agg(
                candidate.memory_id::text || ':' ||
                candidate.version::text || ':' ||
                candidate.source_validation_id::text,
                ',' ORDER BY candidate.memory_id
            ), ''))
        INTO v_snapshot_count, v_snapshot_fingerprint
        FROM candidate;

        IF v_snapshot_count <= 0 THEN
            RAISE EXCEPTION 'memory source run contains no validated reusable memory to snapshot';
        END IF;

        INSERT INTO public.experiment_run_memory_definition (
            experiment_run_id,
            memory_protocol,
            memory_source_experiment_run_id,
            source_max_event_time,
            memory_snapshot_fingerprint,
            memory_snapshot_count,
            memory_source_mode
        )
        VALUES (
            p_experiment_run_id,
            'FROZEN_PRIOR_PERIOD',
            p_memory_source_experiment_run_id,
            v_source_max_event_time,
            v_snapshot_fingerprint,
            v_snapshot_count,
            v_source_mode
        );

        INSERT INTO public.experiment_run_memory_snapshot (
            experiment_run_id,
            memory_id,
            memory_version,
            source_validation_id
        )
        SELECT
            p_experiment_run_id,
            memory.memory_id,
            memory.version,
            memory.source_validation_id
        FROM public.memory_item memory
        JOIN public.analyst_validation validation
          ON validation.analyst_validation_id = memory.source_validation_id
        JOIN public.triage_result result
          ON result.triage_result_id = validation.triage_result_id
        WHERE result.experiment_run_id = p_memory_source_experiment_run_id
          AND result.attempt_number = 1
          AND validation.validation_purpose = 'FEEDBACK'
          AND validation.reusable_knowledge = true
          AND btrim(COALESCE(validation.comment, '')) <> ''
          AND memory.status = 'VALIDATED'
        ORDER BY memory.memory_id;
    END IF;

    v_result := public.prepare_experiment_batch_v2_pre013(
        p_experiment_run_id,
        p_event_ids,
        p_source_experiment_run_id,
        p_max_events,
        p_memory_protocol,
        p_memory_source_experiment_run_id,
        p_event_from,
        p_event_until,
        p_application_keys,
        p_listener_keys,
        p_lease_seconds
    );

    SELECT definition.memory_source_mode
    INTO v_source_mode
    FROM public.experiment_run_memory_definition definition
    WHERE definition.experiment_run_id = p_experiment_run_id;

    RETURN v_result || jsonb_build_object(
        'memorySourceMode', v_source_mode
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.prepare_experiment_batch_v2(
    bigint, jsonb, bigint, integer, text, bigint,
    timestamptz, timestamptz, jsonb, jsonb, integer
) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.prepare_experiment_batch_v2(
    bigint, jsonb, bigint, integer, text, bigint,
    timestamptz, timestamptz, jsonb, jsonb, integer
) TO waf_triage_agent;

-- Expose source mode in the batch-state JSON without changing any pre-013
-- readiness semantics.
DO $rename_state$
BEGIN
    IF to_regprocedure('public.get_experiment_batch_state_pre013(bigint)') IS NULL THEN
        ALTER FUNCTION public.get_experiment_batch_state(bigint)
            RENAME TO get_experiment_batch_state_pre013;
    END IF;
END;
$rename_state$;

CREATE OR REPLACE FUNCTION public.get_experiment_batch_state(
    p_experiment_run_id bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = pg_catalog, public
AS $function$
DECLARE
    v_state jsonb;
    v_source_mode text;
BEGIN
    v_state := public.get_experiment_batch_state_pre013(p_experiment_run_id);

    SELECT definition.memory_source_mode
    INTO v_source_mode
    FROM public.experiment_run_memory_definition definition
    WHERE definition.experiment_run_id = p_experiment_run_id;

    RETURN v_state || jsonb_build_object('memorySourceMode', v_source_mode);
END;
$function$;

REVOKE ALL ON FUNCTION public.get_experiment_batch_state(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_experiment_batch_state(bigint) TO waf_triage_agent;

INSERT INTO public.schema_migration (version, description)
VALUES (
    13,
    'Allow frozen prior-period memory sourced from completed stateless runs with post-hoc FEEDBACK'
)
ON CONFLICT (version) DO NOTHING;

COMMIT;
