BEGIN;

-- WF-06 v2: explicit memory protocols, immutable prior-period memory snapshots,
-- and date-range cohort materialization for large temporal holdout experiments.
-- Migration 005 remains unchanged; this migration is additive and preserves
-- the original ONLINE_ADAPTIVE behavior.

CREATE TABLE IF NOT EXISTS public.experiment_run_memory_definition (
    experiment_run_id bigint PRIMARY KEY
        REFERENCES public.experiment_run (experiment_run_id) ON DELETE CASCADE,
    memory_protocol text NOT NULL
        CHECK (memory_protocol IN ('NONE', 'ONLINE_ADAPTIVE', 'FROZEN_PRIOR_PERIOD')),
    memory_source_experiment_run_id bigint
        REFERENCES public.experiment_run (experiment_run_id) ON DELETE RESTRICT,
    source_max_event_time timestamptz,
    memory_snapshot_fingerprint text NOT NULL DEFAULT md5(''),
    memory_snapshot_count integer NOT NULL DEFAULT 0
        CHECK (memory_snapshot_count >= 0),
    created_at timestamptz NOT NULL DEFAULT now(),
    CHECK (
        (memory_protocol = 'FROZEN_PRIOR_PERIOD'
         AND memory_source_experiment_run_id IS NOT NULL
         AND source_max_event_time IS NOT NULL
         AND memory_snapshot_count > 0)
        OR
        (memory_protocol IN ('NONE', 'ONLINE_ADAPTIVE')
         AND memory_source_experiment_run_id IS NULL
         AND source_max_event_time IS NULL
         AND memory_snapshot_count = 0)
    ),
    CHECK (memory_source_experiment_run_id IS NULL
           OR memory_source_experiment_run_id <> experiment_run_id)
);

CREATE INDEX IF NOT EXISTS ix_experiment_run_memory_definition_source
    ON public.experiment_run_memory_definition (memory_source_experiment_run_id)
    WHERE memory_source_experiment_run_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS public.experiment_run_memory_snapshot (
    experiment_run_id bigint NOT NULL
        REFERENCES public.experiment_run (experiment_run_id) ON DELETE CASCADE,
    memory_id bigint NOT NULL
        REFERENCES public.memory_item (memory_id) ON DELETE RESTRICT,
    memory_version integer NOT NULL CHECK (memory_version > 0),
    source_validation_id bigint NOT NULL
        REFERENCES public.analyst_validation (analyst_validation_id) ON DELETE RESTRICT,
    selected_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (experiment_run_id, memory_id)
);

CREATE INDEX IF NOT EXISTS ix_experiment_run_memory_snapshot_memory
    ON public.experiment_run_memory_snapshot (memory_id, experiment_run_id);

CREATE TABLE IF NOT EXISTS public.experiment_run_cohort_selection (
    experiment_run_id bigint PRIMARY KEY
        REFERENCES public.experiment_run (experiment_run_id) ON DELETE CASCADE,
    selection_method text NOT NULL
        CHECK (selection_method IN ('EXPLICIT_IDS', 'DATE_RANGE', 'CLONED')),
    event_from timestamptz,
    event_until timestamptz,
    application_keys jsonb NOT NULL DEFAULT '[]'::jsonb
        CHECK (jsonb_typeof(application_keys) = 'array'),
    listener_keys jsonb NOT NULL DEFAULT '[]'::jsonb
        CHECK (jsonb_typeof(listener_keys) = 'array'),
    selected_count integer NOT NULL CHECK (selected_count > 0),
    created_at timestamptz NOT NULL DEFAULT now(),
    CHECK (
        (selection_method = 'DATE_RANGE'
         AND event_from IS NOT NULL
         AND event_until IS NOT NULL
         AND event_from < event_until)
        OR
        (selection_method IN ('EXPLICIT_IDS', 'CLONED')
         AND event_from IS NULL
         AND event_until IS NULL
         AND application_keys = '[]'::jsonb
         AND listener_keys = '[]'::jsonb)
    )
);

-- Backfill any existing migration-005 cohorts. This runs before the new
-- immutability triggers so existing RUNNING/COMPLETED runs can be described.
INSERT INTO public.experiment_run_memory_definition (
    experiment_run_id,
    memory_protocol,
    memory_snapshot_fingerprint,
    memory_snapshot_count
)
SELECT
    definition.experiment_run_id,
    CASE WHEN run.memory_enabled THEN 'ONLINE_ADAPTIVE' ELSE 'NONE' END,
    md5(''),
    0
FROM public.experiment_run_batch_definition definition
JOIN public.experiment_run run
  ON run.experiment_run_id = definition.experiment_run_id
WHERE NOT EXISTS (
    SELECT 1
    FROM public.experiment_run_memory_definition existing
    WHERE existing.experiment_run_id = definition.experiment_run_id
)
ON CONFLICT (experiment_run_id) DO NOTHING;

INSERT INTO public.experiment_run_cohort_selection (
    experiment_run_id,
    selection_method,
    selected_count
)
SELECT
    definition.experiment_run_id,
    CASE
        WHEN definition.source_experiment_run_id IS NULL THEN 'EXPLICIT_IDS'
        ELSE 'CLONED'
    END,
    COUNT(event.event_id)::integer
FROM public.experiment_run_batch_definition definition
JOIN public.experiment_run_event event
  ON event.experiment_run_id = definition.experiment_run_id
WHERE NOT EXISTS (
    SELECT 1
    FROM public.experiment_run_cohort_selection existing
    WHERE existing.experiment_run_id = definition.experiment_run_id
)
GROUP BY definition.experiment_run_id, definition.source_experiment_run_id
ON CONFLICT (experiment_run_id) DO NOTHING;

CREATE OR REPLACE FUNCTION public.validate_experiment_memory_snapshot_item()
RETURNS trigger
LANGUAGE plpgsql
AS $function$
DECLARE
    v_protocol text;
    v_version integer;
    v_source_validation_id bigint;
BEGIN
    SELECT definition.memory_protocol
    INTO v_protocol
    FROM public.experiment_run_memory_definition definition
    WHERE definition.experiment_run_id = NEW.experiment_run_id;

    IF v_protocol IS DISTINCT FROM 'FROZEN_PRIOR_PERIOD' THEN
        RAISE EXCEPTION
            'experiment_run_memory_snapshot is valid only for FROZEN_PRIOR_PERIOD runs';
    END IF;

    SELECT memory.version, memory.source_validation_id
    INTO v_version, v_source_validation_id
    FROM public.memory_item memory
    WHERE memory.memory_id = NEW.memory_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'memory_id % does not exist', NEW.memory_id;
    END IF;

    IF NEW.memory_version IS DISTINCT FROM v_version
       OR NEW.source_validation_id IS DISTINCT FROM v_source_validation_id THEN
        RAISE EXCEPTION
            'memory snapshot metadata does not match memory_item';
    END IF;

    RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION public.validate_experiment_memory_snapshot_item() FROM PUBLIC;

DROP TRIGGER IF EXISTS trg_validate_experiment_memory_snapshot_item
ON public.experiment_run_memory_snapshot;
CREATE TRIGGER trg_validate_experiment_memory_snapshot_item
BEFORE INSERT OR UPDATE
ON public.experiment_run_memory_snapshot
FOR EACH ROW
EXECUTE FUNCTION public.validate_experiment_memory_snapshot_item();

DROP TRIGGER IF EXISTS trg_guard_experiment_memory_definition_mutation
ON public.experiment_run_memory_definition;
CREATE TRIGGER trg_guard_experiment_memory_definition_mutation
BEFORE INSERT OR UPDATE OR DELETE
ON public.experiment_run_memory_definition
FOR EACH ROW
EXECUTE FUNCTION public.guard_experiment_run_member_mutation();

DROP TRIGGER IF EXISTS trg_guard_experiment_memory_snapshot_mutation
ON public.experiment_run_memory_snapshot;
CREATE TRIGGER trg_guard_experiment_memory_snapshot_mutation
BEFORE INSERT OR UPDATE OR DELETE
ON public.experiment_run_memory_snapshot
FOR EACH ROW
EXECUTE FUNCTION public.guard_experiment_run_member_mutation();

DROP TRIGGER IF EXISTS trg_guard_experiment_cohort_selection_mutation
ON public.experiment_run_cohort_selection;
CREATE TRIGGER trg_guard_experiment_cohort_selection_mutation
BEFORE INSERT OR UPDATE OR DELETE
ON public.experiment_run_cohort_selection
FOR EACH ROW
EXECUTE FUNCTION public.guard_experiment_run_member_mutation();

-- A frozen snapshot may continue referencing a historical row after WF-04
-- supersedes it. Status/retired_at may change, but the actual memory content
-- and provenance must remain immutable once a snapshot run has started.
CREATE OR REPLACE FUNCTION public.guard_frozen_memory_item_content()
RETURNS trigger
LANGUAGE plpgsql
AS $function$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM public.experiment_run_memory_snapshot snapshot
        JOIN public.experiment_run run
          ON run.experiment_run_id = snapshot.experiment_run_id
        WHERE snapshot.memory_id = OLD.memory_id
          AND (
              run.status <> 'PLANNED'
              OR EXISTS (
                  SELECT 1
                  FROM public.triage_result result
                  WHERE result.experiment_run_id = run.experiment_run_id
              )
          )
    ) THEN
        RAISE EXCEPTION
            'memory_item % content is frozen by a WF-06 prior-period snapshot',
            OLD.memory_id;
    END IF;

    IF TG_OP = 'DELETE' THEN
        RETURN OLD;
    END IF;
    RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION public.guard_frozen_memory_item_content() FROM PUBLIC;

DROP TRIGGER IF EXISTS trg_guard_frozen_memory_item_content
ON public.memory_item;
CREATE TRIGGER trg_guard_frozen_memory_item_content
BEFORE UPDATE OF
    application_key,
    listener_key,
    rule_id,
    rule_family,
    endpoint_pattern,
    match_variable_pattern,
    fact,
    structured_memory,
    version,
    source_validation_id,
    supersedes_memory_id
OR DELETE
ON public.memory_item
FOR EACH ROW
EXECUTE FUNCTION public.guard_frozen_memory_item_content();

-- Preserve the migration-005 implementation as the legacy online state
-- evaluator. The new wrapper only changes state semantics for frozen runs.
DO $rename_state$
BEGIN
    IF to_regprocedure('public.get_experiment_batch_state_v1(bigint)') IS NULL THEN
        ALTER FUNCTION public.get_experiment_batch_state(bigint)
            RENAME TO get_experiment_batch_state_v1;
    END IF;
END;
$rename_state$;

CREATE OR REPLACE FUNCTION public.get_experiment_batch_state(
    p_experiment_run_id bigint
)
RETURNS jsonb
LANGUAGE plpgsql
AS $function$
DECLARE
    v_legacy jsonb;
    v_run public.experiment_run%ROWTYPE;
    v_protocol text;
    v_source_run_id bigint;
    v_source_max_event_time timestamptz;
    v_expected_fingerprint text;
    v_expected_count integer;
    v_actual_fingerprint text;
    v_actual_count integer;
    v_snapshot_drift boolean := false;
    v_state text;
    v_message text;
    v_pending integer;
BEGIN
    v_legacy := public.get_experiment_batch_state_v1(p_experiment_run_id);

    SELECT run.*
    INTO v_run
    FROM public.experiment_run run
    WHERE run.experiment_run_id = p_experiment_run_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'experiment_run_id % was not found', p_experiment_run_id;
    END IF;

    SELECT
        definition.memory_protocol,
        definition.memory_source_experiment_run_id,
        definition.source_max_event_time,
        definition.memory_snapshot_fingerprint,
        definition.memory_snapshot_count
    INTO
        v_protocol,
        v_source_run_id,
        v_source_max_event_time,
        v_expected_fingerprint,
        v_expected_count
    FROM public.experiment_run_memory_definition definition
    WHERE definition.experiment_run_id = p_experiment_run_id;

    IF NOT FOUND THEN
        v_protocol := CASE WHEN v_run.memory_enabled THEN 'ONLINE_ADAPTIVE' ELSE 'NONE' END;
        v_source_run_id := NULL;
        v_source_max_event_time := NULL;
        v_expected_fingerprint := md5('');
        v_expected_count := 0;
    END IF;

    SELECT
        COUNT(*)::integer,
        md5(COALESCE(string_agg(
            snapshot.memory_id::text || ':' ||
            snapshot.memory_version::text || ':' ||
            snapshot.source_validation_id::text,
            ',' ORDER BY snapshot.memory_id
        ), ''))
    INTO v_actual_count, v_actual_fingerprint
    FROM public.experiment_run_memory_snapshot snapshot
    WHERE snapshot.experiment_run_id = p_experiment_run_id;

    v_snapshot_drift :=
        v_actual_count IS DISTINCT FROM v_expected_count
        OR v_actual_fingerprint IS DISTINCT FROM v_expected_fingerprint;

    v_state := v_legacy->>'batchState';
    v_message := v_legacy->>'message';
    v_pending := COALESCE((v_legacy->>'pendingCount')::integer, 0);

    IF v_protocol = 'NONE' AND v_run.memory_enabled THEN
        v_state := 'BLOCKED_MEMORY_PROTOCOL_MISMATCH';
        v_message := 'memory_enabled must be false when memoryProtocol=NONE.';
    ELSIF v_protocol IN ('ONLINE_ADAPTIVE', 'FROZEN_PRIOR_PERIOD')
          AND NOT v_run.memory_enabled THEN
        v_state := 'BLOCKED_MEMORY_PROTOCOL_MISMATCH';
        v_message := format('memory_enabled must be true when memoryProtocol=%s.', v_protocol);
    ELSIF v_protocol = 'FROZEN_PRIOR_PERIOD'
          AND (v_expected_count <= 0 OR v_source_run_id IS NULL) THEN
        v_state := 'BLOCKED_MEMORY_SNAPSHOT_MISSING';
        v_message := 'The frozen-prior-period run has no non-empty memory snapshot definition.';
    ELSIF v_protocol = 'FROZEN_PRIOR_PERIOD' AND v_snapshot_drift THEN
        v_state := 'BLOCKED_MEMORY_SNAPSHOT_DRIFT';
        v_message := 'The frozen-memory membership no longer matches its recorded fingerprint.';
    ELSIF v_protocol = 'FROZEN_PRIOR_PERIOD'
          AND v_state NOT IN (
              'FAILED',
              'COHORT_REQUIRED',
              'BLOCKED_BATCH_DEFINITION_MISSING',
              'BLOCKED_BATCH_DEFINITION_DRIFT',
              'BLOCKED_OUTSIDE_COHORT_RESULTS'
          ) THEN
        -- Held-out-period analyst labels are scoring data only. They do not
        -- gate inference and they never modify the prior-period snapshot.
        IF v_run.status = 'COMPLETED' AND v_pending > 0 THEN
            v_state := 'BLOCKED_RUN_STATUS_INCONSISTENT';
            v_message := 'The experiment run is marked COMPLETED but its cohort is incomplete.';
        ELSIF v_pending = 0 THEN
            v_state := 'COMPLETED';
            v_message := 'All cohort events are complete under the frozen prior-period memory protocol.';
        ELSE
            v_state := 'READY';
            v_message := 'The next held-out cohort event(s) may be dispatched with the immutable prior-period memory snapshot.';
        END IF;
    END IF;

    RETURN v_legacy || jsonb_build_object(
        'schemaVersion', 2,
        'memoryProtocol', v_protocol,
        'memorySourceExperimentRunId', v_source_run_id,
        'memorySourceMaxEventTime', v_source_max_event_time,
        'memorySnapshotCount', v_actual_count,
        'memorySnapshotFingerprint', v_actual_fingerprint,
        'memorySnapshotFingerprintAlgorithm', 'MD5_ORDERED_MEMORY_ID_VERSION_VALIDATION_V1',
        'memorySnapshotDrift', v_snapshot_drift,
        'batchState', v_state,
        'message', v_message
    );
END;
$function$;

-- Only ONLINE_ADAPTIVE is forced to one event per invocation. NONE and
-- FROZEN_PRIOR_PERIOD use the caller's bounded max_events because neither
-- changes memory during the held-out batch.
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
    v_protocol text;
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

    SELECT COALESCE(
        definition.memory_protocol,
        CASE WHEN run.memory_enabled THEN 'ONLINE_ADAPTIVE' ELSE 'NONE' END
    )
    INTO v_protocol
    FROM public.experiment_run run
    LEFT JOIN public.experiment_run_memory_definition definition
      ON definition.experiment_run_id = run.experiment_run_id
    WHERE run.experiment_run_id = p_experiment_run_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'experiment_run_id % was not found', p_experiment_run_id;
    END IF;

    v_effective_limit := CASE
        WHEN v_protocol = 'ONLINE_ADAPTIVE' THEN 1
        ELSE p_max_events
    END;

    RETURN QUERY
    SELECT
        cohort.experiment_run_id,
        cohort.event_id,
        cohort.sequence_number
    FROM public.experiment_run_event cohort
    WHERE cohort.experiment_run_id = p_experiment_run_id
      AND NOT EXISTS (
          SELECT 1
          FROM public.triage_result result
          WHERE result.experiment_run_id = cohort.experiment_run_id
            AND result.event_id = cohort.event_id
            AND result.attempt_number = 1
      )
    ORDER BY cohort.sequence_number
    LIMIT v_effective_limit;
END;
$function$;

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
AS $function$
DECLARE
    v_run public.experiment_run%ROWTYPE;
    v_protocol text;
    v_existing_cohort_count integer := 0;
    v_explicit_count integer := 0;
    v_has_range boolean := false;
    v_selection_count integer := 0;
    v_active_org_count integer := 0;
    v_duplicate_context_count integer := 0;
    v_cohort_fingerprint text;
    v_context_fingerprint text;
    v_condition_fingerprint text;
    v_source_max_event_time timestamptz;
    v_target_min_event_time timestamptz;
    v_snapshot_count integer := 0;
    v_snapshot_fingerprint text := md5('');
    v_result jsonb;
    v_selection_method text;
    v_memory_definition public.experiment_run_memory_definition%ROWTYPE;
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
    p_event_ids := COALESCE(p_event_ids, '[]'::jsonb);
    p_application_keys := COALESCE(p_application_keys, '[]'::jsonb);
    p_listener_keys := COALESCE(p_listener_keys, '[]'::jsonb);
    IF jsonb_typeof(p_event_ids) <> 'array' THEN
        RAISE EXCEPTION 'event_ids must be a JSON array';
    END IF;
    IF jsonb_typeof(p_application_keys) <> 'array'
       OR jsonb_typeof(p_listener_keys) <> 'array' THEN
        RAISE EXCEPTION 'application_keys and listener_keys must be JSON arrays';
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
    IF v_run.status = 'FAILED' THEN
        RAISE EXCEPTION 'experiment_run_id % is FAILED and cannot be dispatched', p_experiment_run_id;
    END IF;

    SELECT definition.*
    INTO v_memory_definition
    FROM public.experiment_run_memory_definition definition
    WHERE definition.experiment_run_id = p_experiment_run_id;

    v_protocol := upper(NULLIF(btrim(COALESCE(p_memory_protocol, '')), ''));
    IF v_protocol IS NULL THEN
        v_protocol := CASE
            WHEN FOUND THEN v_memory_definition.memory_protocol
            WHEN v_run.memory_enabled THEN 'ONLINE_ADAPTIVE'
            ELSE 'NONE'
        END;
    END IF;
    IF p_memory_source_experiment_run_id IS NULL
       AND v_memory_definition.experiment_run_id IS NOT NULL THEN
        p_memory_source_experiment_run_id := v_memory_definition.memory_source_experiment_run_id;
    END IF;
    IF v_protocol NOT IN ('NONE', 'ONLINE_ADAPTIVE', 'FROZEN_PRIOR_PERIOD') THEN
        RAISE EXCEPTION 'unsupported memory_protocol %', v_protocol;
    END IF;
    IF v_protocol = 'NONE' AND v_run.memory_enabled THEN
        RAISE EXCEPTION 'memory_enabled must be false when memory_protocol=NONE';
    END IF;
    IF v_protocol IN ('ONLINE_ADAPTIVE', 'FROZEN_PRIOR_PERIOD')
       AND NOT v_run.memory_enabled THEN
        RAISE EXCEPTION 'memory_enabled must be true when memory_protocol=%', v_protocol;
    END IF;
    IF v_protocol = 'FROZEN_PRIOR_PERIOD'
       AND p_memory_source_experiment_run_id IS NULL THEN
        RAISE EXCEPTION 'memory_source_experiment_run_id is required for FROZEN_PRIOR_PERIOD';
    END IF;
    IF v_protocol <> 'FROZEN_PRIOR_PERIOD'
       AND p_memory_source_experiment_run_id IS NOT NULL THEN
        RAISE EXCEPTION 'memory_source_experiment_run_id is valid only for FROZEN_PRIOR_PERIOD';
    END IF;

    SELECT COUNT(*)::integer
    INTO v_existing_cohort_count
    FROM public.experiment_run_event cohort
    WHERE cohort.experiment_run_id = p_experiment_run_id;

    v_explicit_count := jsonb_array_length(p_event_ids);
    v_has_range := p_event_from IS NOT NULL OR p_event_until IS NOT NULL;
    IF v_has_range AND (p_event_from IS NULL OR p_event_until IS NULL) THEN
        RAISE EXCEPTION 'event_from and event_until must be provided together';
    END IF;
    IF v_has_range AND p_event_from >= p_event_until THEN
        RAISE EXCEPTION 'event_from must be earlier than event_until';
    END IF;
    IF NOT v_has_range
       AND (jsonb_array_length(p_application_keys) > 0
            OR jsonb_array_length(p_listener_keys) > 0) THEN
        RAISE EXCEPTION 'application/listener filters require date-range cohort selection';
    END IF;

    IF v_existing_cohort_count = 0 THEN
        IF v_run.status <> 'PLANNED' THEN
            RAISE EXCEPTION 'a new cohort may be created only while experiment_run.status=PLANNED';
        END IF;
        IF EXISTS (
            SELECT 1 FROM public.triage_result result
            WHERE result.experiment_run_id = p_experiment_run_id
        ) THEN
            RAISE EXCEPTION 'a cohort cannot be created after triage results already exist for the run';
        END IF;

        IF ((v_explicit_count > 0)::integer
            + (p_source_experiment_run_id IS NOT NULL)::integer
            + v_has_range::integer) <> 1 THEN
            RAISE EXCEPTION 'provide exactly one cohort source: event_ids, source_experiment_run_id, or event_from/event_until';
        END IF;

        IF v_protocol = 'FROZEN_PRIOR_PERIOD' THEN
            IF p_source_experiment_run_id IS NULL THEN
                RAISE EXCEPTION 'FROZEN_PRIOR_PERIOD must clone the completed memory-disabled baseline cohort';
            END IF;
            IF NOT EXISTS (
                SELECT 1
                FROM public.experiment_run baseline
                WHERE baseline.experiment_run_id = p_source_experiment_run_id
                  AND baseline.status = 'COMPLETED'
                  AND baseline.memory_enabled = false
            ) THEN
                RAISE EXCEPTION 'FROZEN_PRIOR_PERIOD source_experiment_run_id must be a completed memory-disabled baseline';
            END IF;
        END IF;
    END IF;

    -- Establish or validate the immutable memory protocol before the migration-
    -- 005 prepare function changes PLANNED to RUNNING.
    SELECT definition.*
    INTO v_memory_definition
    FROM public.experiment_run_memory_definition definition
    WHERE definition.experiment_run_id = p_experiment_run_id;

    IF FOUND THEN
        IF v_memory_definition.memory_protocol IS DISTINCT FROM v_protocol
           OR v_memory_definition.memory_source_experiment_run_id
              IS DISTINCT FROM p_memory_source_experiment_run_id THEN
            RAISE EXCEPTION 'memory protocol/source does not match the immutable experiment memory definition';
        END IF;
    ELSE
        IF v_protocol = 'FROZEN_PRIOR_PERIOD' THEN
            IF NOT EXISTS (
                SELECT 1
                FROM public.experiment_run source_run
                WHERE source_run.experiment_run_id = p_memory_source_experiment_run_id
                  AND source_run.status = 'COMPLETED'
                  AND source_run.memory_enabled = true
            ) THEN
                RAISE EXCEPTION 'memory source run must be a completed memory-enabled adaptation run';
            END IF;

            SELECT MAX(event.event_time)
            INTO v_source_max_event_time
            FROM public.experiment_run_event source_cohort
            JOIN public.waf_event event
              ON event.event_id = source_cohort.event_id
            WHERE source_cohort.experiment_run_id = p_memory_source_experiment_run_id;

            IF v_source_max_event_time IS NULL THEN
                RAISE EXCEPTION 'memory source run has no causally ordered WF-06 cohort';
            END IF;

            IF p_source_experiment_run_id IS NULL THEN
                RAISE EXCEPTION 'frozen treatment requires a baseline cohort clone';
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
                memory_snapshot_count
            )
            VALUES (
                p_experiment_run_id,
                v_protocol,
                p_memory_source_experiment_run_id,
                v_source_max_event_time,
                v_snapshot_fingerprint,
                v_snapshot_count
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
        ELSE
            INSERT INTO public.experiment_run_memory_definition (
                experiment_run_id,
                memory_protocol,
                memory_snapshot_fingerprint,
                memory_snapshot_count
            )
            VALUES (
                p_experiment_run_id,
                v_protocol,
                md5(''),
                0
            );
        END IF;
    END IF;

    IF v_existing_cohort_count = 0 THEN
        IF v_has_range THEN
            v_selection_method := 'DATE_RANGE';

            INSERT INTO public.experiment_run_event (
                experiment_run_id,
                event_id,
                sequence_number
            )
            SELECT
                p_experiment_run_id,
                event.event_id,
                ROW_NUMBER() OVER (
                    ORDER BY event.event_time, event.event_id
                )::integer
            FROM public.waf_event event
            WHERE event.event_time >= p_event_from
              AND event.event_time < p_event_until
              AND (
                  jsonb_array_length(p_application_keys) = 0
                  OR event.application_key IN (
                      SELECT jsonb_array_elements_text(p_application_keys)
                  )
              )
              AND (
                  jsonb_array_length(p_listener_keys) = 0
                  OR event.listener_key IN (
                      SELECT jsonb_array_elements_text(p_listener_keys)
                  )
              )
            ORDER BY event.event_time, event.event_id;

            GET DIAGNOSTICS v_selection_count = ROW_COUNT;
            IF v_selection_count <= 0 THEN
                RAISE EXCEPTION 'date-range cohort selection matched no WAF events';
            END IF;

            SELECT COUNT(*)::integer
            INTO v_active_org_count
            FROM public.context_version context
            WHERE context.scope_type = 'ORGANIZATION'
              AND context.is_active = true;
            IF v_active_org_count > 1 THEN
                RAISE EXCEPTION 'cannot freeze static context: more than one active ORGANIZATION context exists';
            END IF;

            SELECT COUNT(*)::integer
            INTO v_duplicate_context_count
            FROM (
                SELECT context.scope_type, context.scope_key
                FROM public.context_version context
                WHERE context.is_active = true
                  AND context.scope_type IN ('APPLICATION', 'LISTENER')
                GROUP BY context.scope_type, context.scope_key
                HAVING COUNT(*) > 1
            ) duplicate
            WHERE (
                duplicate.scope_type = 'APPLICATION'
                AND EXISTS (
                    SELECT 1
                    FROM public.experiment_run_event cohort
                    JOIN public.waf_event event ON event.event_id = cohort.event_id
                    WHERE cohort.experiment_run_id = p_experiment_run_id
                      AND event.application_key = duplicate.scope_key
                )
            ) OR (
                duplicate.scope_type = 'LISTENER'
                AND EXISTS (
                    SELECT 1
                    FROM public.experiment_run_event cohort
                    JOIN public.waf_event event ON event.event_id = cohort.event_id
                    WHERE cohort.experiment_run_id = p_experiment_run_id
                      AND event.listener_key = duplicate.scope_key
                )
            );
            IF v_duplicate_context_count > 0 THEN
                RAISE EXCEPTION 'cannot freeze static context: multiple active versions exist for a cohort scope key';
            END IF;

            INSERT INTO public.experiment_run_context (
                experiment_run_id,
                usage_role,
                scope_key,
                context_version_id
            )
            SELECT
                p_experiment_run_id,
                context.scope_type,
                context.scope_key,
                context.context_version_id
            FROM public.context_version context
            WHERE context.scope_type = 'ORGANIZATION'
              AND context.is_active = true;

            INSERT INTO public.experiment_run_context (
                experiment_run_id,
                usage_role,
                scope_key,
                context_version_id
            )
            SELECT DISTINCT
                p_experiment_run_id,
                context.scope_type,
                context.scope_key,
                context.context_version_id
            FROM public.experiment_run_event cohort
            JOIN public.waf_event event ON event.event_id = cohort.event_id
            JOIN public.context_version context
              ON context.scope_type = 'APPLICATION'
             AND context.scope_key = event.application_key
             AND context.is_active = true
            WHERE cohort.experiment_run_id = p_experiment_run_id
              AND event.application_key IS NOT NULL;

            INSERT INTO public.experiment_run_context (
                experiment_run_id,
                usage_role,
                scope_key,
                context_version_id
            )
            SELECT DISTINCT
                p_experiment_run_id,
                context.scope_type,
                context.scope_key,
                context.context_version_id
            FROM public.experiment_run_event cohort
            JOIN public.waf_event event ON event.event_id = cohort.event_id
            JOIN public.context_version context
              ON context.scope_type = 'LISTENER'
             AND context.scope_key = event.listener_key
             AND context.is_active = true
            WHERE cohort.experiment_run_id = p_experiment_run_id
              AND event.listener_key IS NOT NULL;

            SELECT md5(COALESCE(string_agg(
                cohort.sequence_number::text || ':' || cohort.event_id::text,
                ',' ORDER BY cohort.sequence_number
            ), ''))
            INTO v_cohort_fingerprint
            FROM public.experiment_run_event cohort
            WHERE cohort.experiment_run_id = p_experiment_run_id;

            SELECT md5(COALESCE(string_agg(
                context.usage_role || ':' || context.scope_key || ':' || context.context_version_id::text,
                ',' ORDER BY context.usage_role, context.scope_key
            ), ''))
            INTO v_context_fingerprint
            FROM public.experiment_run_context context
            WHERE context.experiment_run_id = p_experiment_run_id;

            v_condition_fingerprint := md5(jsonb_build_object(
                'modelProvider', v_run.model_provider,
                'modelName', v_run.model_name,
                'modelVersion', v_run.model_version,
                'promptVersion', v_run.prompt_version,
                'configuration', v_run.configuration
            )::text);

            INSERT INTO public.experiment_run_batch_definition (
                experiment_run_id,
                source_experiment_run_id,
                cohort_fingerprint,
                context_fingerprint,
                condition_fingerprint
            ) VALUES (
                p_experiment_run_id,
                NULL,
                v_cohort_fingerprint,
                v_context_fingerprint,
                v_condition_fingerprint
            );

            INSERT INTO public.experiment_run_cohort_selection (
                experiment_run_id,
                selection_method,
                event_from,
                event_until,
                application_keys,
                listener_keys,
                selected_count
            ) VALUES (
                p_experiment_run_id,
                'DATE_RANGE',
                p_event_from,
                p_event_until,
                p_application_keys,
                p_listener_keys,
                v_selection_count
            );

            v_result := public.prepare_experiment_batch(
                p_experiment_run_id,
                '[]'::jsonb,
                NULL,
                p_max_events,
                p_lease_seconds
            );
        ELSE
            IF p_source_experiment_run_id IS NOT NULL THEN
                v_selection_method := 'CLONED';
                SELECT COUNT(*)::integer
                INTO v_selection_count
                FROM public.experiment_run_event source_cohort
                WHERE source_cohort.experiment_run_id = p_source_experiment_run_id;
                IF v_selection_count <= 0 THEN
                    RAISE EXCEPTION 'source_experiment_run_id has no WF-06 cohort';
                END IF;
            ELSE
                v_selection_method := 'EXPLICIT_IDS';
                v_selection_count := v_explicit_count;
            END IF;

            INSERT INTO public.experiment_run_cohort_selection (
                experiment_run_id,
                selection_method,
                selected_count
            ) VALUES (
                p_experiment_run_id,
                v_selection_method,
                v_selection_count
            );

            v_result := public.prepare_experiment_batch(
                p_experiment_run_id,
                p_event_ids,
                p_source_experiment_run_id,
                p_max_events,
                p_lease_seconds
            );
        END IF;
    ELSE
        v_result := public.prepare_experiment_batch(
            p_experiment_run_id,
            '[]'::jsonb,
            NULL,
            p_max_events,
            p_lease_seconds
        );
    END IF;

    SELECT definition.*
    INTO v_memory_definition
    FROM public.experiment_run_memory_definition definition
    WHERE definition.experiment_run_id = p_experiment_run_id;

    SELECT selection.selection_method
    INTO v_selection_method
    FROM public.experiment_run_cohort_selection selection
    WHERE selection.experiment_run_id = p_experiment_run_id;

    RETURN v_result || jsonb_build_object(
        'memoryProtocol', v_memory_definition.memory_protocol,
        'memorySourceExperimentRunId', v_memory_definition.memory_source_experiment_run_id,
        'memorySourceMaxEventTime', v_memory_definition.source_max_event_time,
        'memorySnapshotCount', v_memory_definition.memory_snapshot_count,
        'memorySnapshotFingerprint', v_memory_definition.memory_snapshot_fingerprint,
        'cohortSelectionMethod', v_selection_method,
        'effectiveMaxEvents', CASE
            WHEN v_memory_definition.memory_protocol = 'ONLINE_ADAPTIVE' THEN 1
            ELSE p_max_events
        END
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.get_experiment_batch_state(bigint) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.claim_experiment_batch_events(bigint, uuid, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.prepare_experiment_batch_v2(
    bigint, jsonb, bigint, integer, text, bigint,
    timestamptz, timestamptz, jsonb, jsonb, integer
) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.get_experiment_batch_state(bigint) TO waf_triage_agent;
GRANT EXECUTE ON FUNCTION public.claim_experiment_batch_events(bigint, uuid, integer) TO waf_triage_agent;
GRANT EXECUTE ON FUNCTION public.prepare_experiment_batch_v2(
    bigint, jsonb, bigint, integer, text, bigint,
    timestamptz, timestamptz, jsonb, jsonb, integer
) TO waf_triage_agent;

DO $grant_reader$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'thesis_ai_reader') THEN
        EXECUTE 'GRANT SELECT ON public.experiment_run_memory_definition TO thesis_ai_reader';
        EXECUTE 'GRANT SELECT ON public.experiment_run_memory_snapshot TO thesis_ai_reader';
        EXECUTE 'GRANT SELECT ON public.experiment_run_cohort_selection TO thesis_ai_reader';
    END IF;
END;
$grant_reader$;

INSERT INTO public.schema_migration (version, description)
VALUES (7, 'Add WF-06 frozen prior-period memory snapshots and temporal cohort selection')
ON CONFLICT (version) DO NOTHING;

COMMIT;
