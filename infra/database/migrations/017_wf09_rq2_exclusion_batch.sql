BEGIN;

CREATE TABLE IF NOT EXISTS public.rq2_exclusion_batch (
    rq2_exclusion_batch_id bigserial PRIMARY KEY,
    batch_name text NOT NULL UNIQUE,
    evaluation_ids bigint[] NOT NULL,
    excluded_event_ids bigint[] NOT NULL DEFAULT '{}'::bigint[],
    source_revision text NOT NULL,
    batch_runner_revision text NOT NULL,
    rule_set_version text NOT NULL DEFAULT '3.2',
    expected_item_count integer NOT NULL CHECK (expected_item_count > 0),
    cohort_fingerprint text NOT NULL,
    status text NOT NULL DEFAULT 'READY'
        CHECK (status IN ('READY', 'RUNNING', 'COMPLETED', 'FAILED')),
    lease_token uuid,
    lease_acquired_at timestamptz,
    lease_expires_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT now(),
    started_at timestamptz,
    completed_at timestamptz,
    CHECK (cardinality(evaluation_ids) > 0),
    CHECK (length(batch_name) BETWEEN 1 AND 200),
    CHECK (length(source_revision) BETWEEN 1 AND 200),
    CHECK (length(batch_runner_revision) BETWEEN 1 AND 200),
    CHECK ((lease_token IS NULL AND lease_acquired_at IS NULL AND lease_expires_at IS NULL)
        OR (lease_token IS NOT NULL AND lease_acquired_at IS NOT NULL AND lease_expires_at > lease_acquired_at))
);

CREATE INDEX IF NOT EXISTS ix_rq2_exclusion_batch_status
    ON public.rq2_exclusion_batch (status, created_at);

CREATE TABLE IF NOT EXISTS public.rq2_exclusion_batch_item (
    rq2_exclusion_batch_id bigint NOT NULL
        REFERENCES public.rq2_exclusion_batch (rq2_exclusion_batch_id) ON DELETE CASCADE,
    sequence_number integer NOT NULL CHECK (sequence_number > 0),
    evaluation_id bigint NOT NULL
        REFERENCES public.experiment_evaluation (evaluation_id) ON DELETE RESTRICT,
    event_id bigint NOT NULL
        REFERENCES public.waf_event (event_id) ON DELETE RESTRICT,
    source_triage_result_id bigint NOT NULL
        REFERENCES public.triage_result (triage_result_id) ON DELETE RESTRICT,
    month_bucket date,
    rule_id text NOT NULL,
    rule_group text,
    status text NOT NULL DEFAULT 'PENDING'
        CHECK (status IN ('PENDING', 'PROCESSING', 'COMPLETED')),
    claim_token uuid,
    claimed_at timestamptz,
    claim_expires_at timestamptz,
    claim_count integer NOT NULL DEFAULT 0 CHECK (claim_count >= 0),
    exclusion_recommendation_id bigint
        REFERENCES public.exclusion_recommendation (exclusion_recommendation_id) ON DELETE RESTRICT,
    completed_at timestamptz,
    PRIMARY KEY (rq2_exclusion_batch_id, sequence_number),
    UNIQUE (rq2_exclusion_batch_id, event_id),
    UNIQUE (rq2_exclusion_batch_id, source_triage_result_id),
    CHECK ((status = 'PENDING' AND claim_token IS NULL AND claimed_at IS NULL AND claim_expires_at IS NULL
            AND exclusion_recommendation_id IS NULL AND completed_at IS NULL)
        OR (status = 'PROCESSING' AND claim_token IS NOT NULL AND claimed_at IS NOT NULL
            AND claim_expires_at > claimed_at AND exclusion_recommendation_id IS NULL AND completed_at IS NULL)
        OR (status = 'COMPLETED'
            AND exclusion_recommendation_id IS NOT NULL AND completed_at IS NOT NULL))
);

CREATE INDEX IF NOT EXISTS ix_rq2_exclusion_batch_item_status
    ON public.rq2_exclusion_batch_item (rq2_exclusion_batch_id, status, sequence_number);
CREATE INDEX IF NOT EXISTS ix_rq2_exclusion_batch_item_recommendation
    ON public.rq2_exclusion_batch_item (exclusion_recommendation_id)
    WHERE exclusion_recommendation_id IS NOT NULL;

CREATE OR REPLACE FUNCTION public.wf09_guard_batch_definition_mutation()
RETURNS trigger
LANGUAGE plpgsql AS $fn$
BEGIN
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'WF-09 batch definitions are immutable and cannot be deleted';
    END IF;
    IF OLD.batch_name IS DISTINCT FROM NEW.batch_name
       OR OLD.evaluation_ids IS DISTINCT FROM NEW.evaluation_ids
       OR OLD.excluded_event_ids IS DISTINCT FROM NEW.excluded_event_ids
       OR OLD.source_revision IS DISTINCT FROM NEW.source_revision
       OR OLD.batch_runner_revision IS DISTINCT FROM NEW.batch_runner_revision
       OR OLD.rule_set_version IS DISTINCT FROM NEW.rule_set_version
       OR OLD.expected_item_count IS DISTINCT FROM NEW.expected_item_count
       OR OLD.cohort_fingerprint IS DISTINCT FROM NEW.cohort_fingerprint THEN
        RAISE EXCEPTION 'WF-09 frozen batch definition cannot be changed';
    END IF;
    RETURN NEW;
END;
$fn$;

DROP TRIGGER IF EXISTS trg_wf09_guard_batch_definition
ON public.rq2_exclusion_batch;
CREATE TRIGGER trg_wf09_guard_batch_definition
BEFORE UPDATE OR DELETE ON public.rq2_exclusion_batch
FOR EACH ROW EXECUTE FUNCTION public.wf09_guard_batch_definition_mutation();

CREATE OR REPLACE FUNCTION public.wf09_guard_batch_item_identity_mutation()
RETURNS trigger
LANGUAGE plpgsql AS $fn$
BEGIN
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'WF-09 frozen batch items cannot be deleted';
    END IF;
    IF OLD.rq2_exclusion_batch_id IS DISTINCT FROM NEW.rq2_exclusion_batch_id
       OR OLD.sequence_number IS DISTINCT FROM NEW.sequence_number
       OR OLD.evaluation_id IS DISTINCT FROM NEW.evaluation_id
       OR OLD.event_id IS DISTINCT FROM NEW.event_id
       OR OLD.source_triage_result_id IS DISTINCT FROM NEW.source_triage_result_id
       OR OLD.month_bucket IS DISTINCT FROM NEW.month_bucket
       OR OLD.rule_id IS DISTINCT FROM NEW.rule_id
       OR OLD.rule_group IS DISTINCT FROM NEW.rule_group THEN
        RAISE EXCEPTION 'WF-09 frozen batch item identity cannot be changed';
    END IF;
    RETURN NEW;
END;
$fn$;

DROP TRIGGER IF EXISTS trg_wf09_guard_batch_item_identity
ON public.rq2_exclusion_batch_item;
CREATE TRIGGER trg_wf09_guard_batch_item_identity
BEFORE UPDATE OR DELETE ON public.rq2_exclusion_batch_item
FOR EACH ROW EXECUTE FUNCTION public.wf09_guard_batch_item_identity_mutation();

CREATE OR REPLACE FUNCTION public.wf09_get_rq2_batch_state(
    p_batch_id bigint
) RETURNS jsonb
LANGUAGE sql STABLE AS $fn$
WITH b AS (
    SELECT * FROM public.rq2_exclusion_batch WHERE rq2_exclusion_batch_id = p_batch_id
), counts AS (
    SELECT
        count(*)::integer AS cohort_size,
        count(*) FILTER (WHERE status = 'PENDING')::integer AS pending_count,
        count(*) FILTER (WHERE status = 'PROCESSING')::integer AS processing_count,
        count(*) FILTER (WHERE status = 'COMPLETED')::integer AS completed_count
    FROM public.rq2_exclusion_batch_item
    WHERE rq2_exclusion_batch_id = p_batch_id
)
SELECT CASE WHEN EXISTS (SELECT 1 FROM b) THEN jsonb_build_object(
    'batchId', b.rq2_exclusion_batch_id,
    'batchName', b.batch_name,
    'evaluationIds', to_jsonb(b.evaluation_ids),
    'excludedEventIds', to_jsonb(b.excluded_event_ids),
    'sourceRevision', b.source_revision,
    'batchRunnerRevision', b.batch_runner_revision,
    'ruleSetVersion', b.rule_set_version,
    'expectedItemCount', b.expected_item_count,
    'cohortFingerprint', b.cohort_fingerprint,
    'status', b.status,
    'cohortSize', counts.cohort_size,
    'pendingCount', counts.pending_count,
    'processingCount', counts.processing_count,
    'completedCount', counts.completed_count,
    'leaseToken', b.lease_token,
    'leaseExpiresAt', b.lease_expires_at,
    'createdAt', b.created_at,
    'startedAt', b.started_at,
    'completedAt', b.completed_at
) END
FROM b CROSS JOIN counts;
$fn$;

CREATE OR REPLACE FUNCTION public.wf09_prepare_rq2_batch(
    p_batch_name text,
    p_evaluation_ids bigint[],
    p_source_revision text,
    p_batch_runner_revision text,
    p_rule_set_version text,
    p_excluded_event_ids bigint[],
    p_expected_item_count integer,
    p_lease_seconds integer
) RETURNS jsonb
LANGUAGE plpgsql AS $fn$
DECLARE
    v_batch public.rq2_exclusion_batch%ROWTYPE;
    v_evaluation_ids bigint[];
    v_excluded_event_ids bigint[];
    v_candidate_count integer;
    v_distinct_event_count integer;
    v_distinct_result_count integer;
    v_wrong_treatment_count integer;
    v_non_attempt1_count integer;
    v_fingerprint text;
    v_token uuid;
    v_state jsonb;
BEGIN
    p_batch_name := btrim(p_batch_name);
    p_source_revision := btrim(p_source_revision);
    p_batch_runner_revision := btrim(p_batch_runner_revision);
    p_rule_set_version := btrim(p_rule_set_version);

    IF p_batch_name IS NULL OR length(p_batch_name) NOT BETWEEN 1 AND 200
       OR p_batch_name ~ '[[:cntrl:]]' THEN
        RAISE EXCEPTION 'WF-09 batch_name is invalid';
    END IF;
    IF p_source_revision IS NULL OR length(p_source_revision) NOT BETWEEN 1 AND 200
       OR p_source_revision ~ '[[:cntrl:]]' THEN
        RAISE EXCEPTION 'WF-09 source_revision is invalid';
    END IF;
    IF p_batch_runner_revision IS NULL OR length(p_batch_runner_revision) NOT BETWEEN 1 AND 200
       OR p_batch_runner_revision ~ '[[:cntrl:]]' THEN
        RAISE EXCEPTION 'WF-09 batch_runner_revision is invalid';
    END IF;
    IF p_rule_set_version IS NULL OR p_rule_set_version !~ '^\d+(\.\d+){1,2}$' THEN
        RAISE EXCEPTION 'WF-09 rule_set_version is invalid';
    END IF;
    IF p_expected_item_count IS NULL OR p_expected_item_count <= 0 THEN
        RAISE EXCEPTION 'WF-09 expected_item_count must be positive';
    END IF;
    IF p_lease_seconds IS NULL OR p_lease_seconds < 300 OR p_lease_seconds > 14400 THEN
        RAISE EXCEPTION 'WF-09 lease_seconds must be between 300 and 14400';
    END IF;

    SELECT coalesce(array_agg(DISTINCT x ORDER BY x), '{}'::bigint[])
    INTO v_evaluation_ids FROM unnest(coalesce(p_evaluation_ids, '{}'::bigint[])) AS x;
    SELECT coalesce(array_agg(DISTINCT x ORDER BY x), '{}'::bigint[])
    INTO v_excluded_event_ids FROM unnest(coalesce(p_excluded_event_ids, '{}'::bigint[])) AS x;

    IF cardinality(v_evaluation_ids) = 0 THEN
        RAISE EXCEPTION 'WF-09 evaluation_ids must not be empty';
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended('wf09-rq2:' || p_batch_name, 0));

    SELECT * INTO v_batch
    FROM public.rq2_exclusion_batch
    WHERE batch_name = p_batch_name;

    IF NOT FOUND THEN
        WITH candidates AS (
            SELECT
                eev.evaluation_id,
                eev.event_id,
                eev.month_bucket,
                eev.rule_id,
                eev.rule_group,
                eev.treatment_triage_result_id,
                tr.experiment_run_id,
                tr.attempt_number,
                ee.treatment_experiment_run_id
            FROM public.experiment_evaluation_event eev
            JOIN public.experiment_evaluation ee
              ON ee.evaluation_id = eev.evaluation_id
            JOIN public.triage_result tr
              ON tr.triage_result_id = eev.treatment_triage_result_id
            WHERE eev.evaluation_id = ANY(v_evaluation_ids)
              AND eev.ground_truth_label = 'FALSE_POSITIVE'
              AND NOT (eev.event_id = ANY(v_excluded_event_ids))
        )
        SELECT
            count(*)::integer,
            count(DISTINCT event_id)::integer,
            count(DISTINCT treatment_triage_result_id)::integer,
            count(*) FILTER (WHERE experiment_run_id <> treatment_experiment_run_id)::integer,
            count(*) FILTER (WHERE attempt_number <> 1)::integer,
            md5(coalesce(string_agg(
                evaluation_id::text || ':' || event_id::text || ':' || treatment_triage_result_id::text,
                ',' ORDER BY evaluation_id, month_bucket, event_id, treatment_triage_result_id
            ), ''))
        INTO
            v_candidate_count,
            v_distinct_event_count,
            v_distinct_result_count,
            v_wrong_treatment_count,
            v_non_attempt1_count,
            v_fingerprint
        FROM candidates;

        IF v_candidate_count <> p_expected_item_count THEN
            RAISE EXCEPTION 'WF-09 candidate count % does not equal expected_item_count %',
                v_candidate_count, p_expected_item_count;
        END IF;
        IF v_distinct_event_count <> v_candidate_count
           OR v_distinct_result_count <> v_candidate_count THEN
            RAISE EXCEPTION 'WF-09 candidate cohort contains duplicate events or treatment results';
        END IF;
        IF v_wrong_treatment_count <> 0 OR v_non_attempt1_count <> 0 THEN
            RAISE EXCEPTION 'WF-09 candidate cohort violates treatment-run or attempt-1 invariants';
        END IF;

        INSERT INTO public.rq2_exclusion_batch (
            batch_name, evaluation_ids, excluded_event_ids, source_revision,
            batch_runner_revision, rule_set_version, expected_item_count,
            cohort_fingerprint, status
        ) VALUES (
            p_batch_name, v_evaluation_ids, v_excluded_event_ids, p_source_revision,
            p_batch_runner_revision, p_rule_set_version, p_expected_item_count,
            v_fingerprint, 'READY'
        ) RETURNING * INTO v_batch;

        INSERT INTO public.rq2_exclusion_batch_item (
            rq2_exclusion_batch_id, sequence_number, evaluation_id, event_id,
            source_triage_result_id, month_bucket, rule_id, rule_group
        )
        SELECT
            v_batch.rq2_exclusion_batch_id,
            row_number() OVER (ORDER BY eev.evaluation_id, eev.month_bucket, eev.event_id, eev.treatment_triage_result_id)::integer,
            eev.evaluation_id,
            eev.event_id,
            eev.treatment_triage_result_id,
            eev.month_bucket,
            eev.rule_id,
            eev.rule_group
        FROM public.experiment_evaluation_event eev
        JOIN public.experiment_evaluation ee
          ON ee.evaluation_id = eev.evaluation_id
        JOIN public.triage_result tr
          ON tr.triage_result_id = eev.treatment_triage_result_id
        WHERE eev.evaluation_id = ANY(v_evaluation_ids)
          AND eev.ground_truth_label = 'FALSE_POSITIVE'
          AND tr.experiment_run_id = ee.treatment_experiment_run_id
          AND tr.attempt_number = 1
          AND NOT (eev.event_id = ANY(v_excluded_event_ids))
        ORDER BY eev.evaluation_id, eev.month_bucket, eev.event_id, eev.treatment_triage_result_id;
    ELSE
        IF v_batch.evaluation_ids IS DISTINCT FROM v_evaluation_ids
           OR v_batch.excluded_event_ids IS DISTINCT FROM v_excluded_event_ids
           OR v_batch.source_revision IS DISTINCT FROM p_source_revision
           OR v_batch.batch_runner_revision IS DISTINCT FROM p_batch_runner_revision
           OR v_batch.rule_set_version IS DISTINCT FROM p_rule_set_version
           OR v_batch.expected_item_count IS DISTINCT FROM p_expected_item_count THEN
            RAISE EXCEPTION 'WF-09 batch_name already exists with a different frozen definition';
        END IF;
    END IF;

    IF v_batch.status = 'COMPLETED' THEN
        RETURN public.wf09_get_rq2_batch_state(v_batch.rq2_exclusion_batch_id)
            || jsonb_build_object('leaseAcquired', false, 'batchState', 'COMPLETED');
    END IF;

    IF v_batch.lease_token IS NOT NULL AND v_batch.lease_expires_at > now() THEN
        RETURN public.wf09_get_rq2_batch_state(v_batch.rq2_exclusion_batch_id)
            || jsonb_build_object('leaseAcquired', false, 'batchState', 'BUSY');
    END IF;

    -- Reconcile an exact already-persisted WF-08 result before claiming work.
    -- This suppresses exact retries without semantically deduplicating different events
    -- that happen to share a rule ID, selector, content hash, or recommendation pattern.
    UPDATE public.rq2_exclusion_batch_item item
    SET status = 'COMPLETED',
        exclusion_recommendation_id = recommendation.exclusion_recommendation_id,
        completed_at = coalesce(item.completed_at, now())
    FROM public.exclusion_recommendation recommendation
    WHERE item.rq2_exclusion_batch_id = v_batch.rq2_exclusion_batch_id
      AND item.status <> 'COMPLETED'
      AND recommendation.source_triage_result_id = item.source_triage_result_id
      AND recommendation.attempt_number = 1
      AND recommendation.source_revision = v_batch.source_revision;

    IF NOT EXISTS (
        SELECT 1 FROM public.rq2_exclusion_batch_item
        WHERE rq2_exclusion_batch_id = v_batch.rq2_exclusion_batch_id
          AND status <> 'COMPLETED'
    ) THEN
        UPDATE public.rq2_exclusion_batch
        SET status = 'COMPLETED', completed_at = coalesce(completed_at, now()),
            lease_token = NULL, lease_acquired_at = NULL, lease_expires_at = NULL
        WHERE rq2_exclusion_batch_id = v_batch.rq2_exclusion_batch_id;
        RETURN public.wf09_get_rq2_batch_state(v_batch.rq2_exclusion_batch_id)
            || jsonb_build_object('leaseAcquired', false, 'batchState', 'COMPLETED');
    END IF;

    UPDATE public.rq2_exclusion_batch_item
    SET status = 'PENDING', claim_token = NULL, claimed_at = NULL, claim_expires_at = NULL
    WHERE rq2_exclusion_batch_id = v_batch.rq2_exclusion_batch_id
      AND status = 'PROCESSING'
      AND claim_expires_at <= now();

    v_token := gen_random_uuid();
    UPDATE public.rq2_exclusion_batch
    SET status = 'RUNNING',
        lease_token = v_token,
        lease_acquired_at = now(),
        lease_expires_at = now() + make_interval(secs => p_lease_seconds),
        started_at = coalesce(started_at, now())
    WHERE rq2_exclusion_batch_id = v_batch.rq2_exclusion_batch_id;

    v_state := public.wf09_get_rq2_batch_state(v_batch.rq2_exclusion_batch_id);
    RETURN v_state || jsonb_build_object(
        'leaseAcquired', true,
        'batchState', 'READY',
        'leaseToken', v_token
    );
END;
$fn$;

CREATE OR REPLACE FUNCTION public.wf09_claim_rq2_batch_items(
    p_batch_id bigint,
    p_lease_token uuid,
    p_claim_size integer
) RETURNS jsonb
LANGUAGE plpgsql AS $fn$
DECLARE
    v_batch public.rq2_exclusion_batch%ROWTYPE;
    v_items jsonb;
BEGIN
    IF p_claim_size IS NULL OR p_claim_size < 1 OR p_claim_size > 25 THEN
        RAISE EXCEPTION 'WF-09 claim_size must be between 1 and 25';
    END IF;

    SELECT * INTO v_batch
    FROM public.rq2_exclusion_batch
    WHERE rq2_exclusion_batch_id = p_batch_id
    FOR UPDATE;

    IF NOT FOUND THEN RAISE EXCEPTION 'WF-09 batch not found'; END IF;
    IF v_batch.lease_token IS DISTINCT FROM p_lease_token
       OR v_batch.lease_expires_at <= now() THEN
        RAISE EXCEPTION 'WF-09 batch lease is missing, expired, or owned by another execution';
    END IF;

    WITH selected AS (
        SELECT sequence_number
        FROM public.rq2_exclusion_batch_item
        WHERE rq2_exclusion_batch_id = p_batch_id
          AND status = 'PENDING'
        ORDER BY sequence_number
        LIMIT p_claim_size
        FOR UPDATE SKIP LOCKED
    ), claimed AS (
        UPDATE public.rq2_exclusion_batch_item item
        SET status = 'PROCESSING',
            claim_token = p_lease_token,
            claimed_at = now(),
            claim_expires_at = v_batch.lease_expires_at,
            claim_count = claim_count + 1
        FROM selected
        WHERE item.rq2_exclusion_batch_id = p_batch_id
          AND item.sequence_number = selected.sequence_number
        RETURNING item.*
    )
    SELECT coalesce(jsonb_agg(jsonb_build_object(
        'batchId', rq2_exclusion_batch_id,
        'sequenceNumber', sequence_number,
        'evaluationId', evaluation_id,
        'eventId', event_id,
        'sourceTriageResultId', source_triage_result_id,
        'monthBucket', month_bucket,
        'ruleId', rule_id,
        'ruleGroup', rule_group,
        'claimCount', claim_count,
        'sourceRevision', v_batch.source_revision,
        'ruleSetVersion', v_batch.rule_set_version,
        'leaseToken', p_lease_token
    ) ORDER BY sequence_number), '[]'::jsonb)
    INTO v_items
    FROM claimed;

    RETURN public.wf09_get_rq2_batch_state(p_batch_id)
        || jsonb_build_object(
            'claimedCount', jsonb_array_length(v_items),
            'items', v_items,
            'leaseToken', p_lease_token
        );
END;
$fn$;

CREATE OR REPLACE FUNCTION public.wf09_complete_rq2_batch_item(
    p_batch_id bigint,
    p_sequence_number integer,
    p_lease_token uuid,
    p_recommendation_id bigint
) RETURNS jsonb
LANGUAGE plpgsql AS $fn$
DECLARE
    v_item public.rq2_exclusion_batch_item%ROWTYPE;
    v_batch public.rq2_exclusion_batch%ROWTYPE;
    v_rec public.exclusion_recommendation%ROWTYPE;
BEGIN
    SELECT * INTO v_batch FROM public.rq2_exclusion_batch
    WHERE rq2_exclusion_batch_id = p_batch_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'WF-09 batch not found'; END IF;
    IF v_batch.lease_token IS DISTINCT FROM p_lease_token
       OR v_batch.lease_expires_at <= now() THEN
        RAISE EXCEPTION 'WF-09 batch lease is missing, expired, or owned by another execution';
    END IF;

    SELECT * INTO v_item
    FROM public.rq2_exclusion_batch_item
    WHERE rq2_exclusion_batch_id = p_batch_id
      AND sequence_number = p_sequence_number
    FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'WF-09 batch item not found'; END IF;
    IF v_item.status = 'COMPLETED' THEN
        IF v_item.exclusion_recommendation_id IS DISTINCT FROM p_recommendation_id THEN
            RAISE EXCEPTION 'WF-09 completed item references a different immutable recommendation';
        END IF;
        RETURN to_jsonb(v_item);
    END IF;
    IF v_item.status <> 'PROCESSING' OR v_item.claim_token IS DISTINCT FROM p_lease_token THEN
        RAISE EXCEPTION 'WF-09 batch item is not claimed by this execution';
    END IF;

    SELECT * INTO v_rec FROM public.exclusion_recommendation
    WHERE exclusion_recommendation_id = p_recommendation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'WF-09 recommendation not found'; END IF;
    IF v_rec.source_triage_result_id IS DISTINCT FROM v_item.source_triage_result_id
       OR v_rec.attempt_number <> 1
       OR v_rec.source_revision IS DISTINCT FROM v_batch.source_revision THEN
        RAISE EXCEPTION 'WF-09 recommendation does not match frozen item or source revision';
    END IF;

    UPDATE public.rq2_exclusion_batch_item
    SET status = 'COMPLETED',
        exclusion_recommendation_id = p_recommendation_id,
        completed_at = now()
    WHERE rq2_exclusion_batch_id = p_batch_id
      AND sequence_number = p_sequence_number
    RETURNING * INTO v_item;

    RETURN to_jsonb(v_item);
END;
$fn$;

CREATE OR REPLACE FUNCTION public.wf09_finalize_rq2_batch(
    p_batch_id bigint,
    p_lease_token uuid
) RETURNS jsonb
LANGUAGE plpgsql AS $fn$
DECLARE
    v_batch public.rq2_exclusion_batch%ROWTYPE;
    v_processing integer;
    v_pending integer;
BEGIN
    SELECT * INTO v_batch FROM public.rq2_exclusion_batch
    WHERE rq2_exclusion_batch_id = p_batch_id
    FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'WF-09 batch not found'; END IF;
    IF v_batch.lease_token IS DISTINCT FROM p_lease_token THEN
        RAISE EXCEPTION 'WF-09 batch lease is owned by another execution';
    END IF;

    SELECT
        count(*) FILTER (WHERE status = 'PROCESSING')::integer,
        count(*) FILTER (WHERE status = 'PENDING')::integer
    INTO v_processing, v_pending
    FROM public.rq2_exclusion_batch_item
    WHERE rq2_exclusion_batch_id = p_batch_id;

    IF v_processing <> 0 THEN
        RAISE EXCEPTION 'WF-09 cannot finalize while % item(s) remain PROCESSING', v_processing;
    END IF;

    UPDATE public.rq2_exclusion_batch
    SET status = CASE WHEN v_pending = 0 THEN 'COMPLETED' ELSE 'READY' END,
        completed_at = CASE WHEN v_pending = 0 THEN coalesce(completed_at, now()) ELSE NULL END,
        lease_token = NULL,
        lease_acquired_at = NULL,
        lease_expires_at = NULL
    WHERE rq2_exclusion_batch_id = p_batch_id;

    RETURN public.wf09_get_rq2_batch_state(p_batch_id)
        || jsonb_build_object('batchState', CASE WHEN v_pending = 0 THEN 'COMPLETED' ELSE 'READY' END);
END;
$fn$;

REVOKE ALL ON FUNCTION public.wf09_guard_batch_definition_mutation() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.wf09_guard_batch_item_identity_mutation() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.wf09_get_rq2_batch_state(bigint) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.wf09_prepare_rq2_batch(text,bigint[],text,text,text,bigint[],integer,integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.wf09_claim_rq2_batch_items(bigint,uuid,integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.wf09_complete_rq2_batch_item(bigint,integer,uuid,bigint) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.wf09_finalize_rq2_batch(bigint,uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.wf09_get_rq2_batch_state(bigint) TO waf_triage_agent;
GRANT EXECUTE ON FUNCTION public.wf09_prepare_rq2_batch(text,bigint[],text,text,text,bigint[],integer,integer) TO waf_triage_agent;
GRANT EXECUTE ON FUNCTION public.wf09_claim_rq2_batch_items(bigint,uuid,integer) TO waf_triage_agent;
GRANT EXECUTE ON FUNCTION public.wf09_complete_rq2_batch_item(bigint,integer,uuid,bigint) TO waf_triage_agent;
GRANT EXECUTE ON FUNCTION public.wf09_finalize_rq2_batch(bigint,uuid) TO waf_triage_agent;
GRANT SELECT,INSERT,UPDATE ON public.rq2_exclusion_batch,public.rq2_exclusion_batch_item TO waf_triage_agent;

DO $grant_sequences$
DECLARE v_sequence text;
BEGIN
    FOREACH v_sequence IN ARRAY ARRAY[
        pg_get_serial_sequence('public.rq2_exclusion_batch','rq2_exclusion_batch_id')
    ] LOOP
        IF v_sequence IS NOT NULL THEN
            EXECUTE format('GRANT USAGE, SELECT ON SEQUENCE %s TO waf_triage_agent',v_sequence);
        END IF;
    END LOOP;
END;
$grant_sequences$;

INSERT INTO public.schema_migration(version,description)
VALUES (17,'Add WF-09 frozen resumable RQ2 exclusion-evaluation batch runner')
ON CONFLICT(version) DO NOTHING;

COMMIT;
