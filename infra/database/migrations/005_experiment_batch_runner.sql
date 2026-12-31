BEGIN;

CREATE TABLE IF NOT EXISTS public.experiment_run_event (
    experiment_run_id bigint NOT NULL
        REFERENCES public.experiment_run (experiment_run_id) ON DELETE CASCADE,
    event_id bigint NOT NULL
        REFERENCES public.waf_event (event_id) ON DELETE RESTRICT,
    sequence_number integer NOT NULL CHECK (sequence_number > 0),
    selected_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (experiment_run_id, event_id),
    UNIQUE (experiment_run_id, sequence_number)
);

CREATE INDEX IF NOT EXISTS ix_experiment_run_event_event
    ON public.experiment_run_event (event_id, experiment_run_id);

CREATE TABLE IF NOT EXISTS public.experiment_run_context (
    experiment_run_id bigint NOT NULL
        REFERENCES public.experiment_run (experiment_run_id) ON DELETE CASCADE,
    usage_role text NOT NULL
        CHECK (usage_role IN ('ORGANIZATION', 'APPLICATION', 'LISTENER')),
    scope_key text NOT NULL,
    context_version_id bigint NOT NULL
        REFERENCES public.context_version (context_version_id) ON DELETE RESTRICT,
    selected_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (experiment_run_id, usage_role, scope_key),
    UNIQUE (experiment_run_id, context_version_id)
);

CREATE INDEX IF NOT EXISTS ix_experiment_run_context_version
    ON public.experiment_run_context (context_version_id, experiment_run_id);

CREATE TABLE IF NOT EXISTS public.experiment_run_batch_definition (
    experiment_run_id bigint PRIMARY KEY
        REFERENCES public.experiment_run (experiment_run_id) ON DELETE CASCADE,
    source_experiment_run_id bigint
        REFERENCES public.experiment_run (experiment_run_id) ON DELETE RESTRICT,
    cohort_fingerprint text NOT NULL,
    context_fingerprint text NOT NULL,
    condition_fingerprint text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    CHECK (source_experiment_run_id IS NULL
           OR source_experiment_run_id <> experiment_run_id)
);

CREATE INDEX IF NOT EXISTS ix_experiment_run_batch_definition_source
    ON public.experiment_run_batch_definition (source_experiment_run_id)
    WHERE source_experiment_run_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS public.experiment_run_batch_lease (
    experiment_run_id bigint PRIMARY KEY
        REFERENCES public.experiment_run (experiment_run_id) ON DELETE CASCADE,
    lease_token uuid NOT NULL DEFAULT gen_random_uuid(),
    acquired_at timestamptz NOT NULL DEFAULT now(),
    expires_at timestamptz NOT NULL,
    CHECK (expires_at > acquired_at)
);

CREATE INDEX IF NOT EXISTS ix_experiment_run_batch_lease_expiry
    ON public.experiment_run_batch_lease (expires_at);

CREATE OR REPLACE FUNCTION public.guard_experiment_run_member_mutation()
RETURNS trigger
LANGUAGE plpgsql
AS $function$
DECLARE
    v_old_run_id bigint;
    v_new_run_id bigint;
BEGIN
    IF TG_OP IN ('UPDATE', 'DELETE') THEN
        v_old_run_id := OLD.experiment_run_id;
    END IF;
    IF TG_OP IN ('INSERT', 'UPDATE') THEN
        v_new_run_id := NEW.experiment_run_id;
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.experiment_run er
        WHERE er.experiment_run_id IN (
            COALESCE(v_old_run_id, -1),
            COALESCE(v_new_run_id, -1)
        )
          AND (
              er.status <> 'PLANNED'
              OR EXISTS (
                  SELECT 1
                  FROM public.triage_result tr
                  WHERE tr.experiment_run_id = er.experiment_run_id
              )
          )
    ) THEN
        RAISE EXCEPTION
            'WF-06 experiment membership is immutable after the run starts or any triage result exists';
    END IF;

    IF TG_OP = 'DELETE' THEN
        RETURN OLD;
    END IF;
    RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION public.guard_experiment_run_member_mutation() FROM PUBLIC;

DROP TRIGGER IF EXISTS trg_guard_experiment_run_event_mutation
ON public.experiment_run_event;
CREATE TRIGGER trg_guard_experiment_run_event_mutation
BEFORE INSERT OR UPDATE OR DELETE
ON public.experiment_run_event
FOR EACH ROW
EXECUTE FUNCTION public.guard_experiment_run_member_mutation();

DROP TRIGGER IF EXISTS trg_guard_experiment_run_context_mutation
ON public.experiment_run_context;
CREATE TRIGGER trg_guard_experiment_run_context_mutation
BEFORE INSERT OR UPDATE OR DELETE
ON public.experiment_run_context
FOR EACH ROW
EXECUTE FUNCTION public.guard_experiment_run_member_mutation();

DROP TRIGGER IF EXISTS trg_guard_experiment_batch_definition_mutation
ON public.experiment_run_batch_definition;
CREATE TRIGGER trg_guard_experiment_batch_definition_mutation
BEFORE INSERT OR UPDATE OR DELETE
ON public.experiment_run_batch_definition
FOR EACH ROW
EXECUTE FUNCTION public.guard_experiment_run_member_mutation();

CREATE OR REPLACE FUNCTION public.validate_experiment_run_context_mapping()
RETURNS trigger
LANGUAGE plpgsql
AS $function$
DECLARE
    v_scope_type text;
    v_scope_key text;
BEGIN
    SELECT cv.scope_type, cv.scope_key
    INTO v_scope_type, v_scope_key
    FROM public.context_version cv
    WHERE cv.context_version_id = NEW.context_version_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION
            'context_version_id % does not exist',
            NEW.context_version_id;
    END IF;

    IF v_scope_type IS DISTINCT FROM NEW.usage_role
       OR v_scope_key IS DISTINCT FROM NEW.scope_key THEN
        RAISE EXCEPTION
            'experiment_run_context mapping does not match context_version scope';
    END IF;

    RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION public.validate_experiment_run_context_mapping() FROM PUBLIC;

DROP TRIGGER IF EXISTS trg_validate_experiment_run_context_mapping
ON public.experiment_run_context;
CREATE TRIGGER trg_validate_experiment_run_context_mapping
BEFORE INSERT OR UPDATE
ON public.experiment_run_context
FOR EACH ROW
EXECUTE FUNCTION public.validate_experiment_run_context_mapping();

CREATE OR REPLACE FUNCTION public.guard_experiment_run_definition_update()
RETURNS trigger
LANGUAGE plpgsql
AS $function$
BEGIN
    IF (
        OLD.memory_enabled IS DISTINCT FROM NEW.memory_enabled
        OR OLD.model_provider IS DISTINCT FROM NEW.model_provider
        OR OLD.model_name IS DISTINCT FROM NEW.model_name
        OR OLD.model_version IS DISTINCT FROM NEW.model_version
        OR OLD.prompt_version IS DISTINCT FROM NEW.prompt_version
        OR OLD.configuration IS DISTINCT FROM NEW.configuration
    ) AND (
        EXISTS (
            SELECT 1
            FROM public.experiment_run_event ere
            WHERE ere.experiment_run_id = OLD.experiment_run_id
        )
        OR EXISTS (
            SELECT 1
            FROM public.triage_result tr
            WHERE tr.experiment_run_id = OLD.experiment_run_id
        )
    ) THEN
        RAISE EXCEPTION
            'WF-06 experimental condition is immutable after cohort materialization';
    END IF;

    RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION public.guard_experiment_run_definition_update() FROM PUBLIC;

DROP TRIGGER IF EXISTS trg_guard_experiment_run_definition_update
ON public.experiment_run;
CREATE TRIGGER trg_guard_experiment_run_definition_update
BEFORE UPDATE OF
    memory_enabled,
    model_provider,
    model_name,
    model_version,
    prompt_version,
    configuration
ON public.experiment_run
FOR EACH ROW
EXECUTE FUNCTION public.guard_experiment_run_definition_update();

CREATE OR REPLACE FUNCTION public.guard_frozen_waf_event_mutation()
RETURNS trigger
LANGUAGE plpgsql
AS $function$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM public.experiment_run_event ere
        JOIN public.experiment_run er
          ON er.experiment_run_id = ere.experiment_run_id
        WHERE ere.event_id = OLD.event_id
          AND (
              er.status <> 'PLANNED'
              OR EXISTS (
                  SELECT 1
                  FROM public.triage_result tr
                  WHERE tr.experiment_run_id = er.experiment_run_id
              )
          )
    ) THEN
        RAISE EXCEPTION
            'waf_event % is frozen by a materialized WF-06 experiment cohort',
            OLD.event_id;
    END IF;

    IF TG_OP = 'DELETE' THEN
        RETURN OLD;
    END IF;
    RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION public.guard_frozen_waf_event_mutation() FROM PUBLIC;

DROP TRIGGER IF EXISTS trg_guard_frozen_waf_event_mutation
ON public.waf_event;
CREATE TRIGGER trg_guard_frozen_waf_event_mutation
BEFORE UPDATE OR DELETE
ON public.waf_event
FOR EACH ROW
EXECUTE FUNCTION public.guard_frozen_waf_event_mutation();

CREATE OR REPLACE FUNCTION public.guard_frozen_context_version_mutation()
RETURNS trigger
LANGUAGE plpgsql
AS $function$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM public.experiment_run_context erc
        JOIN public.experiment_run er
          ON er.experiment_run_id = erc.experiment_run_id
        WHERE erc.context_version_id = OLD.context_version_id
          AND (
              er.status <> 'PLANNED'
              OR EXISTS (
                  SELECT 1
                  FROM public.triage_result tr
                  WHERE tr.experiment_run_id = er.experiment_run_id
              )
          )
    ) THEN
        RAISE EXCEPTION
            'context_version % content is frozen by a materialized WF-06 experiment snapshot',
            OLD.context_version_id;
    END IF;

    IF TG_OP = 'DELETE' THEN
        RETURN OLD;
    END IF;
    RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION public.guard_frozen_context_version_mutation() FROM PUBLIC;

DROP TRIGGER IF EXISTS trg_guard_frozen_context_version_mutation
ON public.context_version;
CREATE TRIGGER trg_guard_frozen_context_version_mutation
BEFORE UPDATE OF
    scope_type,
    scope_key,
    version,
    source_path,
    source_commit,
    content_hash,
    content_markdown,
    runtime_context
OR DELETE
ON public.context_version
FOR EACH ROW
EXECUTE FUNCTION public.guard_frozen_context_version_mutation();

CREATE OR REPLACE FUNCTION public.get_experiment_batch_state(
    p_experiment_run_id bigint
)
RETURNS jsonb
LANGUAGE plpgsql
AS $function$
DECLARE
    v_run public.experiment_run%ROWTYPE;
    v_definition public.experiment_run_batch_definition%ROWTYPE;
    v_definition_found boolean := false;
    v_cohort_size integer := 0;
    v_context_count integer := 0;
    v_completed_count integer := 0;
    v_pending_count integer := 0;
    v_next_sequence integer;
    v_current_cohort_fingerprint text;
    v_current_context_fingerprint text;
    v_current_condition_fingerprint text;
    v_definition_drift boolean := false;
    v_outside_cohort_count integer := 0;
    v_missing_feedback_count integer := 0;
    v_ambiguous_feedback_count integer := 0;
    v_unresolved_feedback_count integer := 0;
    v_invalid_memory_input_count integer := 0;
    v_missing_memory_count integer := 0;
    v_stale_memory_count integer := 0;
    v_memory_validation_id bigint;
    v_state text;
    v_message text;
BEGIN
    IF p_experiment_run_id IS NULL OR p_experiment_run_id <= 0 THEN
        RAISE EXCEPTION 'experiment_run_id must be a positive integer';
    END IF;

    SELECT er.*
    INTO v_run
    FROM public.experiment_run er
    WHERE er.experiment_run_id = p_experiment_run_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'experiment_run_id % was not found', p_experiment_run_id;
    END IF;

    SELECT
        COUNT(*)::integer,
        md5(COALESCE(string_agg(
            ere.sequence_number::text || ':' || ere.event_id::text,
            ',' ORDER BY ere.sequence_number
        ), ''))
    INTO v_cohort_size, v_current_cohort_fingerprint
    FROM public.experiment_run_event ere
    WHERE ere.experiment_run_id = p_experiment_run_id;

    SELECT
        COUNT(*)::integer,
        md5(COALESCE(string_agg(
            erc.usage_role || ':' || erc.scope_key || ':' || erc.context_version_id::text,
            ',' ORDER BY erc.usage_role, erc.scope_key
        ), ''))
    INTO v_context_count, v_current_context_fingerprint
    FROM public.experiment_run_context erc
    WHERE erc.experiment_run_id = p_experiment_run_id;

    v_current_condition_fingerprint := md5(jsonb_build_object(
        'modelProvider', v_run.model_provider,
        'modelName', v_run.model_name,
        'modelVersion', v_run.model_version,
        'promptVersion', v_run.prompt_version,
        'configuration', v_run.configuration
    )::text);

    SELECT definition.*
    INTO v_definition
    FROM public.experiment_run_batch_definition definition
    WHERE definition.experiment_run_id = p_experiment_run_id;
    v_definition_found := FOUND;

    IF v_definition_found THEN
        v_definition_drift :=
            v_definition.cohort_fingerprint IS DISTINCT FROM v_current_cohort_fingerprint
            OR v_definition.context_fingerprint IS DISTINCT FROM v_current_context_fingerprint
            OR v_definition.condition_fingerprint IS DISTINCT FROM v_current_condition_fingerprint;
    END IF;

    SELECT
        COUNT(*) FILTER (WHERE tr.triage_result_id IS NOT NULL)::integer,
        COUNT(*) FILTER (WHERE tr.triage_result_id IS NULL)::integer,
        MIN(ere.sequence_number) FILTER (WHERE tr.triage_result_id IS NULL)
    INTO v_completed_count, v_pending_count, v_next_sequence
    FROM public.experiment_run_event ere
    LEFT JOIN public.triage_result tr
      ON tr.experiment_run_id = ere.experiment_run_id
     AND tr.event_id = ere.event_id
     AND tr.attempt_number = 1
    WHERE ere.experiment_run_id = p_experiment_run_id;

    SELECT COUNT(*)::integer
    INTO v_outside_cohort_count
    FROM public.triage_result tr
    WHERE tr.experiment_run_id = p_experiment_run_id
      AND tr.attempt_number = 1
      AND NOT EXISTS (
          SELECT 1
          FROM public.experiment_run_event ere
          WHERE ere.experiment_run_id = tr.experiment_run_id
            AND ere.event_id = tr.event_id
      );

    IF v_run.memory_enabled THEN
        WITH completed AS (
            SELECT tr.triage_result_id
            FROM public.experiment_run_event ere
            JOIN public.triage_result tr
              ON tr.experiment_run_id = ere.experiment_run_id
             AND tr.event_id = ere.event_id
             AND tr.attempt_number = 1
            WHERE ere.experiment_run_id = p_experiment_run_id
        ),
        feedback AS (
            SELECT
                completed.triage_result_id,
                COUNT(av.analyst_validation_id)::integer AS feedback_count,
                MIN(av.analyst_validation_id) AS analyst_validation_id,
                MIN(av.classification) AS classification,
                bool_or(COALESCE(av.reusable_knowledge, false)) AS reusable_knowledge,
                MIN(btrim(COALESCE(av.comment, ''))) AS normalized_comment
            FROM completed
            LEFT JOIN public.analyst_validation av
              ON av.triage_result_id = completed.triage_result_id
             AND av.validation_purpose = 'FEEDBACK'
            GROUP BY completed.triage_result_id
        ),
        evaluated AS (
            SELECT
                feedback.*,
                EXISTS (
                    SELECT 1
                    FROM public.memory_item mi
                    WHERE mi.source_validation_id = feedback.analyst_validation_id
                      AND mi.status = 'VALIDATED'
                ) AS active_memory_exists,
                EXISTS (
                    SELECT 1
                    FROM public.memory_item mi
                    WHERE mi.source_validation_id = feedback.analyst_validation_id
                      AND mi.status = 'VALIDATED'
                      AND (
                          mi.fact IS DISTINCT FROM feedback.normalized_comment
                          OR mi.structured_memory->>'analystClassification'
                             IS DISTINCT FROM feedback.classification
                      )
                ) AS active_memory_is_stale
            FROM feedback
        )
        SELECT
            COUNT(*) FILTER (WHERE feedback_count = 0)::integer,
            COUNT(*) FILTER (WHERE feedback_count > 1)::integer,
            COUNT(*) FILTER (
                WHERE feedback_count = 1
                  AND classification = 'NEEDS_MANUAL_REVIEW'
            )::integer,
            COUNT(*) FILTER (
                WHERE feedback_count = 1
                  AND reusable_knowledge
                  AND normalized_comment = ''
            )::integer,
            COUNT(*) FILTER (
                WHERE feedback_count = 1
                  AND reusable_knowledge
                  AND normalized_comment <> ''
                  AND NOT active_memory_exists
            )::integer,
            COUNT(*) FILTER (
                WHERE feedback_count = 1
                  AND reusable_knowledge
                  AND active_memory_is_stale
            )::integer,
            MIN(analyst_validation_id) FILTER (
                WHERE feedback_count = 1
                  AND reusable_knowledge
                  AND normalized_comment <> ''
                  AND NOT active_memory_exists
            )
        INTO
            v_missing_feedback_count,
            v_ambiguous_feedback_count,
            v_unresolved_feedback_count,
            v_invalid_memory_input_count,
            v_missing_memory_count,
            v_stale_memory_count,
            v_memory_validation_id
        FROM evaluated;
    END IF;

    IF v_run.status = 'FAILED' THEN
        v_state := 'FAILED';
        v_message := 'The experiment run is marked FAILED.';
    ELSIF v_cohort_size = 0 THEN
        v_state := 'COHORT_REQUIRED';
        v_message := 'The experiment run has no immutable WF-06 event cohort.';
    ELSIF NOT v_definition_found THEN
        v_state := 'BLOCKED_BATCH_DEFINITION_MISSING';
        v_message := 'The experiment cohort has no frozen WF-06 batch definition.';
    ELSIF v_definition_drift THEN
        v_state := 'BLOCKED_BATCH_DEFINITION_DRIFT';
        v_message := 'The frozen cohort, context snapshot, or model condition no longer matches its recorded fingerprint.';
    ELSIF v_outside_cohort_count > 0 THEN
        v_state := 'BLOCKED_OUTSIDE_COHORT_RESULTS';
        v_message := format('%s attempt-1 triage result(s) exist outside the immutable cohort.', v_outside_cohort_count);
    ELSIF v_run.status = 'COMPLETED'
          AND (
              v_pending_count > 0
              OR (v_run.memory_enabled AND (
                  v_missing_feedback_count > 0
                  OR v_ambiguous_feedback_count > 0
                  OR v_unresolved_feedback_count > 0
                  OR v_invalid_memory_input_count > 0
                  OR v_missing_memory_count > 0
                  OR v_stale_memory_count > 0
              ))
          ) THEN
        v_state := 'BLOCKED_RUN_STATUS_INCONSISTENT';
        v_message := 'The experiment run is marked COMPLETED but its cohort or feedback checkpoints are incomplete.';
    ELSIF v_run.memory_enabled AND v_ambiguous_feedback_count > 0 THEN
        v_state := 'BLOCKED_AMBIGUOUS_FEEDBACK';
        v_message := format('%s completed event(s) have more than one FEEDBACK validation.', v_ambiguous_feedback_count);
    ELSIF v_run.memory_enabled AND v_missing_feedback_count > 0 THEN
        v_state := 'AWAITING_FEEDBACK';
        v_message := format('%s completed event(s) still require an analyst FEEDBACK validation.', v_missing_feedback_count);
    ELSIF v_run.memory_enabled AND v_unresolved_feedback_count > 0 THEN
        v_state := 'AWAITING_DECISION';
        v_message := format('%s completed event(s) are still classified NEEDS_MANUAL_REVIEW by the analyst.', v_unresolved_feedback_count);
    ELSIF v_run.memory_enabled AND v_invalid_memory_input_count > 0 THEN
        v_state := 'AWAITING_MEMORY_INPUT';
        v_message := format('%s reusable validation(s) require a non-empty comment.', v_invalid_memory_input_count);
    ELSIF v_run.memory_enabled AND v_stale_memory_count > 0 THEN
        v_state := 'BLOCKED_MEMORY_INCONSISTENT';
        v_message := format('%s active memory item(s) are inconsistent with current analyst feedback.', v_stale_memory_count);
    ELSIF v_run.memory_enabled AND v_missing_memory_count > 1 THEN
        v_state := 'BLOCKED_MULTIPLE_MEMORY_CANDIDATES';
        v_message := format('%s reusable validations require first-time memory creation; expected at most one in an online run.', v_missing_memory_count);
    ELSIF v_run.memory_enabled AND v_missing_memory_count = 1 THEN
        v_state := 'SYNC_MEMORY';
        v_message := format('Create the first validated memory for analyst_validation_id %s before continuing.', v_memory_validation_id);
    ELSIF v_pending_count = 0 THEN
        v_state := 'COMPLETED';
        v_message := 'All cohort events and required feedback checkpoints are complete.';
    ELSE
        v_state := 'READY';
        v_message := 'The next deterministic cohort event(s) may be dispatched.';
    END IF;

    RETURN jsonb_build_object(
        'schemaVersion', 1,
        'experimentRunId', v_run.experiment_run_id,
        'runName', v_run.run_name,
        'memoryEnabled', v_run.memory_enabled,
        'runStatus', v_run.status,
        'sourceExperimentRunId', CASE
            WHEN v_definition_found THEN v_definition.source_experiment_run_id
            ELSE NULL
        END,
        'cohortSize', v_cohort_size,
        'cohortFingerprint', v_current_cohort_fingerprint,
        'cohortFingerprintAlgorithm', 'MD5_ORDERED_SEQUENCE_EVENT_IDS_V1',
        'contextCount', v_context_count,
        'contextFingerprint', v_current_context_fingerprint,
        'contextFingerprintAlgorithm', 'MD5_ORDERED_CONTEXT_VERSION_IDS_V1',
        'conditionFingerprint', v_current_condition_fingerprint,
        'conditionFingerprintAlgorithm', 'MD5_CANONICAL_JSONB_NON_MEMORY_CONDITION_V1',
        'batchDefinitionFound', v_definition_found,
        'batchDefinitionDrift', v_definition_drift,
        'completedCount', v_completed_count,
        'pendingCount', v_pending_count,
        'nextSequenceNumber', v_next_sequence,
        'outsideCohortResultCount', v_outside_cohort_count,
        'missingFeedbackCount', v_missing_feedback_count,
        'ambiguousFeedbackCount', v_ambiguous_feedback_count,
        'unresolvedFeedbackCount', v_unresolved_feedback_count,
        'invalidMemoryInputCount', v_invalid_memory_input_count,
        'missingMemoryCount', v_missing_memory_count,
        'staleMemoryCount', v_stale_memory_count,
        'memoryValidationId', v_memory_validation_id,
        'batchState', v_state,
        'message', v_message
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.prepare_experiment_batch(
    p_experiment_run_id bigint,
    p_event_ids jsonb DEFAULT '[]'::jsonb,
    p_source_experiment_run_id bigint DEFAULT NULL,
    p_max_events integer DEFAULT 25,
    p_lease_seconds integer DEFAULT 7200
)
RETURNS jsonb
LANGUAGE plpgsql
AS $function$
DECLARE
    v_run public.experiment_run%ROWTYPE;
    v_source_run public.experiment_run%ROWTYPE;
    v_definition public.experiment_run_batch_definition%ROWTYPE;
    v_source_definition public.experiment_run_batch_definition%ROWTYPE;
    v_existing_count integer := 0;
    v_input_count integer := 0;
    v_distinct_input_count integer := 0;
    v_invalid_input_count integer := 0;
    v_missing_event_count integer := 0;
    v_null_time_count integer := 0;
    v_source_count integer := 0;
    v_active_org_count integer := 0;
    v_mismatch_count integer := 0;
    v_context_count integer := 0;
    v_cohort_fingerprint text;
    v_context_fingerprint text;
    v_condition_fingerprint text;
    v_cohort_action text := 'EXISTING';
    v_lease_token uuid;
    v_lease_expires_at timestamptz;
    v_state jsonb;
BEGIN
    IF p_experiment_run_id IS NULL OR p_experiment_run_id <= 0 THEN
        RAISE EXCEPTION 'experiment_run_id must be a positive integer';
    END IF;
    IF p_max_events IS NULL OR p_max_events < 1 OR p_max_events > 100 THEN
        RAISE EXCEPTION 'max_events must be between 1 and 100';
    END IF;
    IF p_lease_seconds IS NULL OR p_lease_seconds < 300 OR p_lease_seconds > 14400 THEN
        RAISE EXCEPTION 'lease_seconds must be between 300 and 14400';
    END IF;
    IF p_event_ids IS NULL THEN
        p_event_ids := '[]'::jsonb;
    END IF;
    IF jsonb_typeof(p_event_ids) <> 'array' THEN
        RAISE EXCEPTION 'event_ids must be a JSON array';
    END IF;
    IF p_source_experiment_run_id = p_experiment_run_id THEN
        RAISE EXCEPTION 'source_experiment_run_id cannot equal experiment_run_id';
    END IF;

    PERFORM pg_advisory_xact_lock(
        hashtextextended('wf06-batch:' || p_experiment_run_id::text, 0)
    );

    SELECT er.*
    INTO v_run
    FROM public.experiment_run er
    WHERE er.experiment_run_id = p_experiment_run_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'experiment_run_id % was not found', p_experiment_run_id;
    END IF;
    IF v_run.status = 'FAILED' THEN
        RAISE EXCEPTION 'experiment_run_id % is FAILED and cannot be dispatched', p_experiment_run_id;
    END IF;

    SELECT COUNT(*)::integer
    INTO v_existing_count
    FROM public.experiment_run_event ere
    WHERE ere.experiment_run_id = p_experiment_run_id;

    SELECT
        COUNT(*)::integer,
        COUNT(DISTINCT value)::integer,
        COUNT(*) FILTER (WHERE value !~ '^[1-9][0-9]*$')::integer
    INTO v_input_count, v_distinct_input_count, v_invalid_input_count
    FROM jsonb_array_elements_text(p_event_ids);

    IF v_input_count > 1000 THEN
        RAISE EXCEPTION 'event_ids may contain at most 1000 entries';
    END IF;
    IF v_invalid_input_count > 0 THEN
        RAISE EXCEPTION 'event_ids contains a value that is not a positive integer';
    END IF;
    IF v_input_count <> v_distinct_input_count THEN
        RAISE EXCEPTION 'event_ids contains duplicate event IDs';
    END IF;

    IF v_existing_count = 0 THEN
        IF v_run.status <> 'PLANNED' THEN
            RAISE EXCEPTION 'a new cohort may be created only while experiment_run.status=PLANNED';
        END IF;
        IF EXISTS (
            SELECT 1
            FROM public.triage_result tr
            WHERE tr.experiment_run_id = p_experiment_run_id
        ) THEN
            RAISE EXCEPTION 'a cohort cannot be created after triage results already exist for the run';
        END IF;
        IF (v_input_count > 0) = (p_source_experiment_run_id IS NOT NULL) THEN
            RAISE EXCEPTION 'provide exactly one cohort source: event_ids or source_experiment_run_id';
        END IF;

        IF p_source_experiment_run_id IS NOT NULL THEN
            SELECT er.*
            INTO v_source_run
            FROM public.experiment_run er
            WHERE er.experiment_run_id = p_source_experiment_run_id;
            IF NOT FOUND THEN
                RAISE EXCEPTION 'source_experiment_run_id % was not found', p_source_experiment_run_id;
            END IF;

            IF v_run.model_provider IS DISTINCT FROM v_source_run.model_provider
               OR v_run.model_name IS DISTINCT FROM v_source_run.model_name
               OR v_run.model_version IS DISTINCT FROM v_source_run.model_version
               OR v_run.prompt_version IS DISTINCT FROM v_source_run.prompt_version
               OR v_run.configuration IS DISTINCT FROM v_source_run.configuration THEN
                RAISE EXCEPTION
                    'target and source experiment runs must have identical non-memory model, prompt, and configuration fields';
            END IF;

            SELECT definition.*
            INTO v_source_definition
            FROM public.experiment_run_batch_definition definition
            WHERE definition.experiment_run_id = p_source_experiment_run_id;
            IF NOT FOUND THEN
                RAISE EXCEPTION
                    'source_experiment_run_id % has no frozen WF-06 batch definition',
                    p_source_experiment_run_id;
            END IF;

            SELECT COUNT(*)::integer
            INTO v_source_count
            FROM public.experiment_run_event source_event
            WHERE source_event.experiment_run_id = p_source_experiment_run_id;
            IF v_source_count = 0 THEN
                RAISE EXCEPTION 'source_experiment_run_id % has no WF-06 cohort', p_source_experiment_run_id;
            END IF;

            INSERT INTO public.experiment_run_event (
                experiment_run_id,
                event_id,
                sequence_number
            )
            SELECT
                p_experiment_run_id,
                source_event.event_id,
                source_event.sequence_number
            FROM public.experiment_run_event source_event
            WHERE source_event.experiment_run_id = p_source_experiment_run_id
            ORDER BY source_event.sequence_number;

            INSERT INTO public.experiment_run_context (
                experiment_run_id,
                usage_role,
                scope_key,
                context_version_id
            )
            SELECT
                p_experiment_run_id,
                source_context.usage_role,
                source_context.scope_key,
                source_context.context_version_id
            FROM public.experiment_run_context source_context
            WHERE source_context.experiment_run_id = p_source_experiment_run_id
            ORDER BY source_context.usage_role, source_context.scope_key;

            v_cohort_action := 'CLONED';
        ELSE
            SELECT
                COUNT(*) FILTER (WHERE we.event_id IS NULL)::integer,
                COUNT(*) FILTER (WHERE we.event_id IS NOT NULL AND we.event_time IS NULL)::integer
            INTO v_missing_event_count, v_null_time_count
            FROM (
                SELECT value::bigint AS event_id
                FROM jsonb_array_elements_text(p_event_ids)
            ) requested
            LEFT JOIN public.waf_event we
              ON we.event_id = requested.event_id;

            IF v_missing_event_count > 0 THEN
                RAISE EXCEPTION '% requested event ID(s) do not exist', v_missing_event_count;
            END IF;
            IF v_null_time_count > 0 THEN
                RAISE EXCEPTION '% requested event(s) have no event_time and cannot be ordered causally', v_null_time_count;
            END IF;

            INSERT INTO public.experiment_run_event (
                experiment_run_id,
                event_id,
                sequence_number
            )
            SELECT
                p_experiment_run_id,
                requested.event_id,
                ROW_NUMBER() OVER (
                    ORDER BY we.event_time, requested.event_id
                )::integer
            FROM (
                SELECT value::bigint AS event_id
                FROM jsonb_array_elements_text(p_event_ids)
            ) requested
            JOIN public.waf_event we
              ON we.event_id = requested.event_id
            ORDER BY we.event_time, requested.event_id;

            SELECT COUNT(*)::integer
            INTO v_active_org_count
            FROM public.context_version cv
            WHERE cv.scope_type = 'ORGANIZATION'
              AND cv.is_active = true;
            IF v_active_org_count > 1 THEN
                RAISE EXCEPTION
                    'cannot freeze static context: % active ORGANIZATION contexts exist',
                    v_active_org_count;
            END IF;

            INSERT INTO public.experiment_run_context (
                experiment_run_id,
                usage_role,
                scope_key,
                context_version_id
            )
            SELECT
                p_experiment_run_id,
                cv.scope_type,
                cv.scope_key,
                cv.context_version_id
            FROM public.context_version cv
            WHERE cv.scope_type = 'ORGANIZATION'
              AND cv.is_active = true;

            INSERT INTO public.experiment_run_context (
                experiment_run_id,
                usage_role,
                scope_key,
                context_version_id
            )
            SELECT DISTINCT
                p_experiment_run_id,
                cv.scope_type,
                cv.scope_key,
                cv.context_version_id
            FROM public.experiment_run_event ere
            JOIN public.waf_event we
              ON we.event_id = ere.event_id
            JOIN public.context_version cv
              ON cv.scope_type = 'APPLICATION'
             AND cv.scope_key = we.application_key
             AND cv.is_active = true
            WHERE ere.experiment_run_id = p_experiment_run_id
              AND we.application_key IS NOT NULL;

            INSERT INTO public.experiment_run_context (
                experiment_run_id,
                usage_role,
                scope_key,
                context_version_id
            )
            SELECT DISTINCT
                p_experiment_run_id,
                cv.scope_type,
                cv.scope_key,
                cv.context_version_id
            FROM public.experiment_run_event ere
            JOIN public.waf_event we
              ON we.event_id = ere.event_id
            JOIN public.context_version cv
              ON cv.scope_type = 'LISTENER'
             AND cv.scope_key = we.listener_key
             AND cv.is_active = true
            WHERE ere.experiment_run_id = p_experiment_run_id
              AND we.listener_key IS NOT NULL;

            v_cohort_action := 'CREATED';
        END IF;

        SELECT md5(COALESCE(string_agg(
            ere.sequence_number::text || ':' || ere.event_id::text,
            ',' ORDER BY ere.sequence_number
        ), ''))
        INTO v_cohort_fingerprint
        FROM public.experiment_run_event ere
        WHERE ere.experiment_run_id = p_experiment_run_id;

        SELECT
            COUNT(*)::integer,
            md5(COALESCE(string_agg(
                erc.usage_role || ':' || erc.scope_key || ':' || erc.context_version_id::text,
                ',' ORDER BY erc.usage_role, erc.scope_key
            ), ''))
        INTO v_context_count, v_context_fingerprint
        FROM public.experiment_run_context erc
        WHERE erc.experiment_run_id = p_experiment_run_id;

        v_condition_fingerprint := md5(jsonb_build_object(
            'modelProvider', v_run.model_provider,
            'modelName', v_run.model_name,
            'modelVersion', v_run.model_version,
            'promptVersion', v_run.prompt_version,
            'configuration', v_run.configuration
        )::text);

        IF p_source_experiment_run_id IS NOT NULL AND (
            v_cohort_fingerprint IS DISTINCT FROM v_source_definition.cohort_fingerprint
            OR v_context_fingerprint IS DISTINCT FROM v_source_definition.context_fingerprint
            OR v_condition_fingerprint IS DISTINCT FROM v_source_definition.condition_fingerprint
        ) THEN
            RAISE EXCEPTION
                'cloned cohort, context snapshot, or non-memory condition does not match the source batch definition';
        END IF;

        INSERT INTO public.experiment_run_batch_definition (
            experiment_run_id,
            source_experiment_run_id,
            cohort_fingerprint,
            context_fingerprint,
            condition_fingerprint
        )
        VALUES (
            p_experiment_run_id,
            p_source_experiment_run_id,
            v_cohort_fingerprint,
            v_context_fingerprint,
            v_condition_fingerprint
        );
    ELSE
        SELECT definition.*
        INTO v_definition
        FROM public.experiment_run_batch_definition definition
        WHERE definition.experiment_run_id = p_experiment_run_id;
        IF NOT FOUND THEN
            RAISE EXCEPTION
                'existing cohort has no frozen WF-06 batch definition';
        END IF;

        IF v_input_count > 0 THEN
            WITH supplied AS (
                SELECT value::bigint AS event_id
                FROM jsonb_array_elements_text(p_event_ids)
            ),
            current_cohort AS (
                SELECT ere.event_id
                FROM public.experiment_run_event ere
                WHERE ere.experiment_run_id = p_experiment_run_id
            )
            SELECT COUNT(*)::integer
            INTO v_mismatch_count
            FROM current_cohort current_event
            FULL OUTER JOIN supplied supplied_event
              ON supplied_event.event_id = current_event.event_id
            WHERE current_event.event_id IS NULL
               OR supplied_event.event_id IS NULL;

            IF v_mismatch_count > 0 OR v_input_count <> v_existing_count THEN
                RAISE EXCEPTION 'provided event_ids does not match the immutable existing cohort';
            END IF;
        END IF;

        IF p_source_experiment_run_id IS NOT NULL THEN
            IF v_definition.source_experiment_run_id IS DISTINCT FROM p_source_experiment_run_id THEN
                RAISE EXCEPTION
                    'source_experiment_run_id does not match the recorded batch-definition lineage';
            END IF;

            SELECT er.*
            INTO v_source_run
            FROM public.experiment_run er
            WHERE er.experiment_run_id = p_source_experiment_run_id;
            IF NOT FOUND THEN
                RAISE EXCEPTION 'source_experiment_run_id % was not found', p_source_experiment_run_id;
            END IF;
            IF v_run.model_provider IS DISTINCT FROM v_source_run.model_provider
               OR v_run.model_name IS DISTINCT FROM v_source_run.model_name
               OR v_run.model_version IS DISTINCT FROM v_source_run.model_version
               OR v_run.prompt_version IS DISTINCT FROM v_source_run.prompt_version
               OR v_run.configuration IS DISTINCT FROM v_source_run.configuration THEN
                RAISE EXCEPTION
                    'target and source experiment runs must have identical non-memory model, prompt, and configuration fields';
            END IF;
        END IF;
    END IF;

    SELECT COUNT(*)::integer
    INTO v_null_time_count
    FROM public.experiment_run_event ere
    JOIN public.waf_event we ON we.event_id = ere.event_id
    WHERE ere.experiment_run_id = p_experiment_run_id
      AND we.event_time IS NULL;
    IF v_null_time_count > 0 THEN
        RAISE EXCEPTION '% cohort event(s) have no event_time and cannot be ordered causally', v_null_time_count;
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.triage_result tr
        WHERE tr.experiment_run_id = p_experiment_run_id
          AND tr.attempt_number = 1
          AND NOT EXISTS (
              SELECT 1
              FROM public.experiment_run_event ere
              WHERE ere.experiment_run_id = tr.experiment_run_id
                AND ere.event_id = tr.event_id
          )
    ) THEN
        RAISE EXCEPTION 'attempt-1 triage results exist outside the immutable cohort';
    END IF;

    IF v_run.status = 'PLANNED' THEN
        UPDATE public.experiment_run
        SET status = 'RUNNING',
            started_at = COALESCE(started_at, now()),
            completed_at = NULL
        WHERE experiment_run_id = p_experiment_run_id;
    END IF;

    IF v_run.status = 'COMPLETED' THEN
        v_state := public.get_experiment_batch_state(p_experiment_run_id);
        RETURN v_state || jsonb_build_object(
            'cohortAction', v_cohort_action,
            'requestedMaxEvents', p_max_events,
            'effectiveMaxEvents', CASE WHEN v_run.memory_enabled THEN 1 ELSE p_max_events END,
            'leaseAcquired', false,
            'leaseToken', NULL,
            'leaseExpiresAt', NULL
        );
    END IF;

    DELETE FROM public.experiment_run_batch_lease lease
    WHERE lease.experiment_run_id = p_experiment_run_id
      AND lease.expires_at <= now();

    INSERT INTO public.experiment_run_batch_lease (
        experiment_run_id,
        lease_token,
        acquired_at,
        expires_at
    )
    VALUES (
        p_experiment_run_id,
        gen_random_uuid(),
        now(),
        now() + make_interval(secs => p_lease_seconds)
    )
    ON CONFLICT (experiment_run_id) DO NOTHING
    RETURNING lease_token, expires_at
    INTO v_lease_token, v_lease_expires_at;

    v_state := public.get_experiment_batch_state(p_experiment_run_id);

    IF v_lease_token IS NULL THEN
        SELECT lease.expires_at
        INTO v_lease_expires_at
        FROM public.experiment_run_batch_lease lease
        WHERE lease.experiment_run_id = p_experiment_run_id;

        RETURN v_state || jsonb_build_object(
            'batchState', 'BUSY',
            'message', 'Another WF-06 execution currently owns the experiment-run lease.',
            'cohortAction', v_cohort_action,
            'requestedMaxEvents', p_max_events,
            'effectiveMaxEvents', CASE WHEN v_run.memory_enabled THEN 1 ELSE p_max_events END,
            'leaseAcquired', false,
            'leaseToken', NULL,
            'leaseExpiresAt', v_lease_expires_at
        );
    END IF;

    RETURN v_state || jsonb_build_object(
        'cohortAction', v_cohort_action,
        'requestedMaxEvents', p_max_events,
        'effectiveMaxEvents', CASE WHEN v_run.memory_enabled THEN 1 ELSE p_max_events END,
        'leaseAcquired', true,
        'leaseToken', v_lease_token,
        'leaseExpiresAt', v_lease_expires_at
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.claim_experiment_batch_events(
    p_experiment_run_id bigint,
    p_lease_token uuid,
    p_max_events integer
)
RETURNS TABLE (
    experiment_run_id bigint,
    event_id bigint,
    sequence_number integer
)
LANGUAGE plpgsql
AS $function$
DECLARE
    v_memory_enabled boolean;
    v_effective_limit integer;
    v_state jsonb;
BEGIN
    IF p_max_events IS NULL OR p_max_events < 1 OR p_max_events > 100 THEN
        RAISE EXCEPTION 'max_events must be between 1 and 100';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.experiment_run_batch_lease lease
        WHERE lease.experiment_run_id = p_experiment_run_id
          AND lease.lease_token = p_lease_token
          AND lease.expires_at > now()
    ) THEN
        RAISE EXCEPTION 'WF-06 lease is missing, expired, or owned by another execution';
    END IF;

    v_state := public.get_experiment_batch_state(p_experiment_run_id);
    IF v_state->>'batchState' <> 'READY' THEN
        RAISE EXCEPTION 'WF-06 cannot claim events while batchState=%', v_state->>'batchState';
    END IF;

    SELECT er.memory_enabled
    INTO v_memory_enabled
    FROM public.experiment_run er
    WHERE er.experiment_run_id = p_experiment_run_id;

    v_effective_limit := CASE WHEN v_memory_enabled THEN 1 ELSE p_max_events END;

    RETURN QUERY
    SELECT
        ere.experiment_run_id,
        ere.event_id,
        ere.sequence_number
    FROM public.experiment_run_event ere
    WHERE ere.experiment_run_id = p_experiment_run_id
      AND NOT EXISTS (
          SELECT 1
          FROM public.triage_result tr
          WHERE tr.experiment_run_id = ere.experiment_run_id
            AND tr.event_id = ere.event_id
            AND tr.attempt_number = 1
      )
    ORDER BY ere.sequence_number
    LIMIT v_effective_limit;
END;
$function$;

CREATE OR REPLACE FUNCTION public.finish_experiment_batch(
    p_experiment_run_id bigint,
    p_lease_token uuid
)
RETURNS jsonb
LANGUAGE plpgsql
AS $function$
DECLARE
    v_state jsonb;
    v_released boolean := false;
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM public.experiment_run_batch_lease lease
        WHERE lease.experiment_run_id = p_experiment_run_id
          AND lease.lease_token = p_lease_token
    ) THEN
        RAISE EXCEPTION 'WF-06 lease is missing or owned by another execution';
    END IF;

    v_state := public.get_experiment_batch_state(p_experiment_run_id);

    IF v_state->>'batchState' = 'COMPLETED' THEN
        UPDATE public.experiment_run
        SET status = 'COMPLETED',
            completed_at = COALESCE(completed_at, now())
        WHERE experiment_run_id = p_experiment_run_id;

        v_state := public.get_experiment_batch_state(p_experiment_run_id);
    END IF;

    DELETE FROM public.experiment_run_batch_lease lease
    WHERE lease.experiment_run_id = p_experiment_run_id
      AND lease.lease_token = p_lease_token;
    v_released := FOUND;

    RETURN v_state || jsonb_build_object('leaseReleased', v_released);
END;
$function$;

REVOKE ALL ON FUNCTION public.get_experiment_batch_state(bigint) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.prepare_experiment_batch(bigint, jsonb, bigint, integer, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.claim_experiment_batch_events(bigint, uuid, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.finish_experiment_batch(bigint, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.get_experiment_batch_state(bigint) TO waf_triage_agent;
GRANT EXECUTE ON FUNCTION public.prepare_experiment_batch(bigint, jsonb, bigint, integer, integer) TO waf_triage_agent;
GRANT EXECUTE ON FUNCTION public.claim_experiment_batch_events(bigint, uuid, integer) TO waf_triage_agent;
GRANT EXECUTE ON FUNCTION public.finish_experiment_batch(bigint, uuid) TO waf_triage_agent;

DO $grant_reader$
BEGIN
    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'thesis_ai_reader'
    ) THEN
        EXECUTE 'GRANT SELECT ON public.experiment_run_event TO thesis_ai_reader';
        EXECUTE 'GRANT SELECT ON public.experiment_run_context TO thesis_ai_reader';
        EXECUTE 'GRANT SELECT ON public.experiment_run_batch_definition TO thesis_ai_reader';
    END IF;
END;
$grant_reader$;

INSERT INTO public.schema_migration (version, description)
VALUES (5, 'Add reproducible WF-06 experiment cohorts, frozen context, and resumable orchestration')
ON CONFLICT (version) DO NOTHING;

COMMIT;
