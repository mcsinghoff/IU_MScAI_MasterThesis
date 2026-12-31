BEGIN;

CREATE OR REPLACE FUNCTION public.finish_experiment_batch(
    p_experiment_run_id bigint,
    p_lease_token uuid
)
RETURNS jsonb
LANGUAGE plpgsql
AS $function$
DECLARE
    v_state jsonb;
    v_current_lease_token uuid;
    v_lease_found boolean := false;
    v_released boolean := false;
BEGIN
    IF p_experiment_run_id IS NULL OR p_experiment_run_id <= 0 THEN
        RAISE EXCEPTION 'experiment_run_id must be a positive integer';
    END IF;
    IF p_lease_token IS NULL THEN
        RAISE EXCEPTION 'lease_token must not be null';
    END IF;

    -- Serialize finalization with prepare_experiment_batch() for the same run.
    PERFORM pg_advisory_xact_lock(
        hashtextextended('wf06-batch:' || p_experiment_run_id::text, 0)
    );

    SELECT lease.lease_token
    INTO v_current_lease_token
    FROM public.experiment_run_batch_lease lease
    WHERE lease.experiment_run_id = p_experiment_run_id
    FOR UPDATE;
    v_lease_found := FOUND;

    -- An existing different token means another execution really owns the run.
    IF v_lease_found AND v_current_lease_token IS DISTINCT FROM p_lease_token THEN
        RAISE EXCEPTION 'WF-06 lease is owned by another execution';
    END IF;

    -- Missing lease is deliberately non-fatal. This makes finalization idempotent
    -- after an already-released/cleaned-up lease while still rejecting a real
    -- competing owner above.
    v_state := public.get_experiment_batch_state(p_experiment_run_id);

    IF v_state->>'batchState' = 'COMPLETED' THEN
        UPDATE public.experiment_run
        SET status = 'COMPLETED',
            completed_at = COALESCE(completed_at, now())
        WHERE experiment_run_id = p_experiment_run_id;

        v_state := public.get_experiment_batch_state(p_experiment_run_id);
    END IF;

    IF v_lease_found THEN
        DELETE FROM public.experiment_run_batch_lease lease
        WHERE lease.experiment_run_id = p_experiment_run_id
          AND lease.lease_token = p_lease_token;
        v_released := FOUND;
    END IF;

    RETURN v_state || jsonb_build_object(
        'leaseReleased', v_released,
        'leaseAlreadyAbsent', NOT v_lease_found
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.finish_experiment_batch(bigint, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.finish_experiment_batch(bigint, uuid) TO waf_triage_agent;

INSERT INTO public.schema_migration (version, description)
VALUES (8, 'Make WF-06 batch finalization idempotent for an already-absent lease')
ON CONFLICT (version) DO NOTHING;

COMMIT;
