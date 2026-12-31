BEGIN;

CREATE TABLE IF NOT EXISTS public.experiment_run_request (
    experiment_run_id bigint PRIMARY KEY
        REFERENCES public.experiment_run (experiment_run_id) ON DELETE CASCADE,
    create_action text NOT NULL
        CHECK (create_action IN ('CREATE_BASELINE', 'CREATE_ONLINE_ADAPTIVE', 'CREATE_FROZEN_TREATMENT')),
    source_experiment_run_id bigint
        REFERENCES public.experiment_run (experiment_run_id) ON DELETE RESTRICT,
    memory_source_experiment_run_id bigint
        REFERENCES public.experiment_run (experiment_run_id) ON DELETE RESTRICT,
    created_at timestamptz NOT NULL DEFAULT now(),
    CHECK (
        (create_action = 'CREATE_BASELINE'
         AND source_experiment_run_id IS NULL
         AND memory_source_experiment_run_id IS NULL)
        OR
        (create_action = 'CREATE_ONLINE_ADAPTIVE'
         AND memory_source_experiment_run_id IS NULL)
        OR
        (create_action = 'CREATE_FROZEN_TREATMENT'
         AND source_experiment_run_id IS NOT NULL
         AND memory_source_experiment_run_id IS NOT NULL)
    )
);

CREATE INDEX IF NOT EXISTS ix_experiment_run_request_source
    ON public.experiment_run_request (source_experiment_run_id)
    WHERE source_experiment_run_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS ix_experiment_run_request_memory_source
    ON public.experiment_run_request (memory_source_experiment_run_id)
    WHERE memory_source_experiment_run_id IS NOT NULL;

CREATE OR REPLACE FUNCTION public.resolve_experiment_run_v1(p_request jsonb)
RETURNS jsonb
LANGUAGE plpgsql
AS $function$
DECLARE
    v_action text := upper(btrim(COALESCE(p_request->>'action', '')));
    v_run_name text := NULLIF(btrim(COALESCE(p_request->>'runName', '')), '');
    v_experiment_run_id bigint;
    v_source_experiment_run_id bigint;
    v_memory_source_experiment_run_id bigint;
    v_model_name text := NULLIF(btrim(COALESCE(p_request->>'modelName', '')), '');
    v_model_version text := NULLIF(btrim(COALESCE(p_request->>'modelVersion', '')), '');
    v_reasoning_effort text := lower(btrim(COALESCE(p_request->>'reasoningEffort', 'medium')));
    v_text_verbosity text := lower(btrim(COALESCE(p_request->>'textVerbosity', 'medium')));
    v_expected_memory_enabled boolean;
    v_expected_protocol text;
    v_configuration jsonb;
    v_run public.experiment_run%ROWTYPE;
    v_source public.experiment_run%ROWTYPE;
    v_memory_source public.experiment_run%ROWTYPE;
    v_existing_count integer := 0;
    v_existing_source_id bigint;
    v_existing_protocol text;
    v_existing_memory_source_id bigint;
    v_existing_request public.experiment_run_request%ROWTYPE;
    v_created boolean := false;
BEGIN
    IF p_request IS NULL OR jsonb_typeof(p_request) <> 'object' THEN
        RAISE EXCEPTION 'WF-06 run management request must be a JSON object';
    END IF;

    IF v_action NOT IN (
        'CREATE_BASELINE',
        'CREATE_ONLINE_ADAPTIVE',
        'CREATE_FROZEN_TREATMENT',
        'RESUME'
    ) THEN
        RAISE EXCEPTION
            'Unsupported WF-06 run action %. Expected CREATE_BASELINE, CREATE_ONLINE_ADAPTIVE, CREATE_FROZEN_TREATMENT, or RESUME',
            COALESCE(v_action, '<null>');
    END IF;

    IF NULLIF(btrim(COALESCE(p_request->>'experimentRunId', '')), '') IS NOT NULL THEN
        IF btrim(p_request->>'experimentRunId') !~ '^[1-9][0-9]*$' THEN
            RAISE EXCEPTION 'experimentRunId must be a positive integer';
        END IF;
        v_experiment_run_id := (p_request->>'experimentRunId')::bigint;
    END IF;

    IF NULLIF(btrim(COALESCE(p_request->>'sourceExperimentRunId', '')), '') IS NOT NULL THEN
        IF btrim(p_request->>'sourceExperimentRunId') !~ '^[1-9][0-9]*$' THEN
            RAISE EXCEPTION 'sourceExperimentRunId must be a positive integer';
        END IF;
        v_source_experiment_run_id := (p_request->>'sourceExperimentRunId')::bigint;
    END IF;

    IF NULLIF(btrim(COALESCE(p_request->>'memorySourceExperimentRunId', '')), '') IS NOT NULL THEN
        IF btrim(p_request->>'memorySourceExperimentRunId') !~ '^[1-9][0-9]*$' THEN
            RAISE EXCEPTION 'memorySourceExperimentRunId must be a positive integer';
        END IF;
        v_memory_source_experiment_run_id := (p_request->>'memorySourceExperimentRunId')::bigint;
    END IF;

    IF v_action = 'RESUME' THEN
        IF v_experiment_run_id IS NULL THEN
            RAISE EXCEPTION 'RESUME requires experimentRunId';
        END IF;
        IF v_source_experiment_run_id IS NOT NULL OR v_memory_source_experiment_run_id IS NOT NULL THEN
            RAISE EXCEPTION 'RESUME does not accept source experiment run IDs';
        END IF;

        SELECT er.*
        INTO v_run
        FROM public.experiment_run er
        WHERE er.experiment_run_id = v_experiment_run_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'experimentRunId % was not found', v_experiment_run_id;
        END IF;

        SELECT request.source_experiment_run_id, request.memory_source_experiment_run_id
        INTO v_existing_source_id, v_existing_memory_source_id
        FROM public.experiment_run_request request
        WHERE request.experiment_run_id = v_run.experiment_run_id;

        IF NOT FOUND THEN
            SELECT bd.source_experiment_run_id
            INTO v_existing_source_id
            FROM public.experiment_run_batch_definition bd
            WHERE bd.experiment_run_id = v_run.experiment_run_id;
        END IF;

        SELECT md.memory_protocol, md.memory_source_experiment_run_id
        INTO v_existing_protocol, v_existing_memory_source_id
        FROM public.experiment_run_memory_definition md
        WHERE md.experiment_run_id = v_run.experiment_run_id;

        RETURN jsonb_build_object(
            'action', v_action,
            'created', false,
            'reusedByRunName', false,
            'experimentRunId', v_run.experiment_run_id,
            'runName', v_run.run_name,
            'memoryEnabled', v_run.memory_enabled,
            'modelProvider', v_run.model_provider,
            'modelName', v_run.model_name,
            'modelVersion', v_run.model_version,
            'promptVersion', v_run.prompt_version,
            'configuration', v_run.configuration,
            'status', v_run.status,
            'sourceExperimentRunId', v_existing_source_id,
            'memorySourceExperimentRunId', v_existing_memory_source_id,
            'recordedMemoryProtocol', v_existing_protocol
        );
    END IF;

    IF v_experiment_run_id IS NOT NULL THEN
        RAISE EXCEPTION '% creates a new run and therefore does not accept experimentRunId', v_action;
    END IF;

    IF v_run_name IS NULL OR length(v_run_name) > 200 THEN
        RAISE EXCEPTION 'runName must contain 1-200 non-whitespace characters for create actions';
    END IF;

    IF v_reasoning_effort NOT IN ('low', 'medium', 'high') THEN
        RAISE EXCEPTION 'reasoningEffort must be low, medium, or high';
    END IF;
    IF v_text_verbosity NOT IN ('low', 'medium', 'high') THEN
        RAISE EXCEPTION 'textVerbosity must be low, medium, or high';
    END IF;

    v_configuration := jsonb_build_object(
        'reasoningEffort', v_reasoning_effort,
        'textVerbosity', v_text_verbosity
    );

    CASE v_action
        WHEN 'CREATE_BASELINE' THEN
            v_expected_memory_enabled := false;
            v_expected_protocol := 'NONE';
            IF v_source_experiment_run_id IS NOT NULL OR v_memory_source_experiment_run_id IS NOT NULL THEN
                RAISE EXCEPTION 'CREATE_BASELINE does not accept source experiment run IDs';
            END IF;
        WHEN 'CREATE_ONLINE_ADAPTIVE' THEN
            v_expected_memory_enabled := true;
            v_expected_protocol := 'ONLINE_ADAPTIVE';
            IF v_memory_source_experiment_run_id IS NOT NULL THEN
                RAISE EXCEPTION 'CREATE_ONLINE_ADAPTIVE does not accept memorySourceExperimentRunId';
            END IF;
        WHEN 'CREATE_FROZEN_TREATMENT' THEN
            v_expected_memory_enabled := true;
            v_expected_protocol := 'FROZEN_PRIOR_PERIOD';
            IF v_source_experiment_run_id IS NULL THEN
                RAISE EXCEPTION 'CREATE_FROZEN_TREATMENT requires sourceExperimentRunId';
            END IF;
            IF v_memory_source_experiment_run_id IS NULL THEN
                RAISE EXCEPTION 'CREATE_FROZEN_TREATMENT requires memorySourceExperimentRunId';
            END IF;
    END CASE;

    IF v_source_experiment_run_id IS NOT NULL THEN
        SELECT er.*
        INTO v_source
        FROM public.experiment_run er
        WHERE er.experiment_run_id = v_source_experiment_run_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'sourceExperimentRunId % was not found', v_source_experiment_run_id;
        END IF;
        IF v_source.status <> 'COMPLETED' THEN
            RAISE EXCEPTION 'sourceExperimentRunId % must be COMPLETED before it can be cloned', v_source_experiment_run_id;
        END IF;
        IF v_source.memory_enabled THEN
            RAISE EXCEPTION 'sourceExperimentRunId % must be a memory-disabled baseline', v_source_experiment_run_id;
        END IF;
        IF v_source.model_provider <> 'OpenAI' OR v_source.prompt_version <> 'waf-triage-v1' THEN
            RAISE EXCEPTION 'sourceExperimentRunId % is not compatible with WF-02 v1', v_source_experiment_run_id;
        END IF;

        v_model_name := v_source.model_name;
        v_model_version := v_source.model_version;
        v_configuration := v_source.configuration;
    ELSE
        IF v_action = 'CREATE_FROZEN_TREATMENT' THEN
            RAISE EXCEPTION 'CREATE_FROZEN_TREATMENT requires a baseline source run';
        END IF;
        IF v_model_name IS NULL OR length(v_model_name) > 200 THEN
            RAISE EXCEPTION 'modelName must contain 1-200 non-whitespace characters when no baseline source run is supplied';
        END IF;
        IF v_model_version IS NOT NULL AND length(v_model_version) > 200 THEN
            RAISE EXCEPTION 'modelVersion must be at most 200 characters';
        END IF;
    END IF;

    IF v_action = 'CREATE_FROZEN_TREATMENT' THEN
        SELECT er.*
        INTO v_memory_source
        FROM public.experiment_run er
        WHERE er.experiment_run_id = v_memory_source_experiment_run_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'memorySourceExperimentRunId % was not found', v_memory_source_experiment_run_id;
        END IF;
        IF v_memory_source.status <> 'COMPLETED' OR NOT v_memory_source.memory_enabled THEN
            RAISE EXCEPTION 'memorySourceExperimentRunId % must be a completed memory-enabled run', v_memory_source_experiment_run_id;
        END IF;
        IF NOT EXISTS (
            SELECT 1
            FROM public.experiment_run_memory_definition md
            WHERE md.experiment_run_id = v_memory_source_experiment_run_id
              AND md.memory_protocol = 'ONLINE_ADAPTIVE'
        ) THEN
            RAISE EXCEPTION 'memorySourceExperimentRunId % must use ONLINE_ADAPTIVE', v_memory_source_experiment_run_id;
        END IF;
    END IF;

    SELECT COUNT(*)::integer
    INTO v_existing_count
    FROM public.experiment_run er
    WHERE er.run_name = v_run_name;

    IF v_existing_count > 1 THEN
        RAISE EXCEPTION 'runName % is ambiguous because multiple experiment_run rows already use it', v_run_name;
    END IF;

    IF v_existing_count = 1 THEN
        SELECT er.*
        INTO v_run
        FROM public.experiment_run er
        WHERE er.run_name = v_run_name;

        IF v_run.memory_enabled IS DISTINCT FROM v_expected_memory_enabled
           OR v_run.model_provider <> 'OpenAI'
           OR v_run.model_name IS DISTINCT FROM v_model_name
           OR v_run.model_version IS DISTINCT FROM v_model_version
           OR v_run.prompt_version <> 'waf-triage-v1'
           OR v_run.configuration IS DISTINCT FROM v_configuration THEN
            RAISE EXCEPTION 'runName % already exists with a different experimental condition', v_run_name;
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

        IF v_existing_request.create_action IS DISTINCT FROM v_action
           OR v_existing_request.source_experiment_run_id IS DISTINCT FROM v_source_experiment_run_id
           OR v_existing_request.memory_source_experiment_run_id IS DISTINCT FROM v_memory_source_experiment_run_id THEN
            RAISE EXCEPTION 'runName % already exists with different run-management provenance', v_run_name;
        END IF;

        SELECT md.memory_protocol, md.memory_source_experiment_run_id
        INTO v_existing_protocol, v_existing_memory_source_id
        FROM public.experiment_run_memory_definition md
        WHERE md.experiment_run_id = v_run.experiment_run_id;

        IF v_existing_protocol IS NOT NULL
           AND v_existing_protocol IS DISTINCT FROM v_expected_protocol THEN
            RAISE EXCEPTION 'runName % already exists with a different memory protocol', v_run_name;
        END IF;
        IF v_existing_protocol = 'FROZEN_PRIOR_PERIOD'
           AND v_existing_memory_source_id IS DISTINCT FROM v_memory_source_experiment_run_id THEN
            RAISE EXCEPTION 'runName % already exists with a different frozen-memory source run', v_run_name;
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
            v_expected_memory_enabled,
            'OpenAI',
            v_model_name,
            v_model_version,
            'waf-triage-v1',
            v_configuration,
            'PLANNED'
        )
        RETURNING * INTO v_run;

        INSERT INTO public.experiment_run_request (
            experiment_run_id,
            create_action,
            source_experiment_run_id,
            memory_source_experiment_run_id
        ) VALUES (
            v_run.experiment_run_id,
            v_action,
            v_source_experiment_run_id,
            v_memory_source_experiment_run_id
        );

        v_created := true;
    END IF;

    RETURN jsonb_build_object(
        'action', v_action,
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
        'requestedMemoryProtocol', v_expected_protocol
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.resolve_experiment_run_v1(jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.resolve_experiment_run_v1(jsonb) TO waf_triage_agent;

DO $grant_reader$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'thesis_ai_reader') THEN
        EXECUTE 'GRANT SELECT ON public.experiment_run_request TO thesis_ai_reader';
    END IF;
END;
$grant_reader$;

INSERT INTO public.schema_migration (version, description)
VALUES (11, 'Add WF-06 n8n experiment run management')
ON CONFLICT (version) DO NOTHING;

COMMIT;
