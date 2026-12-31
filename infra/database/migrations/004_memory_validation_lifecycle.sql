BEGIN;

-- Keep an already-created memory_item aligned with its mutable analyst_validation
-- source without changing WF-03. The function is deliberately deterministic and
-- LLM-free. It only reconciles validations that already have an active memory;
-- creation of a first memory still belongs to WF-04.
CREATE OR REPLACE FUNCTION public.reconcile_memory_for_validation(
    p_analyst_validation_id bigint
)
RETURNS text
LANGUAGE plpgsql
AS $function$
DECLARE
    v_current public.memory_item%ROWTYPE;
    v_validation public.analyst_validation%ROWTYPE;
    v_application_key text;
    v_listener_key text;
    v_rule_id text;
    v_rule_family text;
    v_endpoint_pattern text;
    v_match_variable_pattern text;
    v_initial_classification text;
    v_attempt_number integer;
    v_triage_event_id bigint;
    v_fact text;
    v_structured_memory jsonb;
    v_next_version integer;
    v_eligible boolean := false;
BEGIN
    IF p_analyst_validation_id IS NULL OR p_analyst_validation_id <= 0 THEN
        RAISE EXCEPTION 'analyst_validation_id must be a positive integer';
    END IF;

    -- Serialize with WF-04, which uses the same lock key before create/supersede.
    PERFORM pg_advisory_xact_lock(
        hashtextextended('wf04-memory:' || p_analyst_validation_id::text, 0)
    );

    SELECT mi.*
    INTO v_current
    FROM public.memory_item mi
    WHERE mi.source_validation_id = p_analyst_validation_id
      AND mi.status = 'VALIDATED'
    ORDER BY mi.version DESC, mi.memory_id DESC
    LIMIT 1
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN 'NO_ACTIVE_MEMORY';
    END IF;

    SELECT av.*
    INTO v_validation
    FROM public.analyst_validation av
    WHERE av.analyst_validation_id = p_analyst_validation_id;

    IF NOT FOUND THEN
        -- The FK normally prevents this, but fail closed if the source ever vanishes.
        UPDATE public.memory_item
        SET status = 'REVOKED', retired_at = now()
        WHERE memory_id = v_current.memory_id;
        RETURN 'REVOKED';
    END IF;

    v_fact := btrim(COALESCE(v_validation.comment, ''));

    v_eligible :=
        v_validation.validation_purpose = 'FEEDBACK'
        AND v_validation.reusable_knowledge = true
        AND v_fact <> ''
        AND char_length(v_fact) <= 4000
        AND v_validation.triage_result_id IS NOT NULL;

    IF v_eligible THEN
        SELECT
            we.application_key,
            we.listener_key,
            we.rule_id,
            cr.rule_family,
            we.request_uri,
            we.match_variable,
            tr.classification,
            tr.attempt_number,
            tr.event_id
        INTO
            v_application_key,
            v_listener_key,
            v_rule_id,
            v_rule_family,
            v_endpoint_pattern,
            v_match_variable_pattern,
            v_initial_classification,
            v_attempt_number,
            v_triage_event_id
        FROM public.triage_result tr
        JOIN public.waf_event we
          ON we.event_id = v_validation.event_id
        LEFT JOIN public.crs_rule cr
          ON cr.rule_id = we.rule_id
        WHERE tr.triage_result_id = v_validation.triage_result_id;

        v_eligible := FOUND
            AND v_attempt_number = 1
            AND v_triage_event_id = v_validation.event_id
            AND (NULLIF(btrim(v_application_key), '') IS NOT NULL
                 OR NULLIF(btrim(v_listener_key), '') IS NOT NULL)
            AND (NULLIF(btrim(v_rule_id), '') IS NOT NULL
                 OR NULLIF(btrim(v_rule_family), '') IS NOT NULL);
    END IF;

    IF NOT v_eligible THEN
        UPDATE public.memory_item
        SET status = 'REVOKED', retired_at = now()
        WHERE memory_id = v_current.memory_id;
        RETURN 'REVOKED';
    END IF;

    v_application_key := NULLIF(btrim(v_application_key), '');
    v_listener_key := NULLIF(btrim(v_listener_key), '');
    v_rule_id := NULLIF(btrim(v_rule_id), '');
    v_rule_family := NULLIF(btrim(v_rule_family), '');
    v_endpoint_pattern := NULLIF(btrim(v_endpoint_pattern), '');
    v_match_variable_pattern := NULLIF(btrim(v_match_variable_pattern), '');

    v_structured_memory := jsonb_build_object(
        'schemaVersion', 1,
        'normalization', 'DETERMINISTIC_EXACT_V1',
        'sourceValidationId', v_validation.analyst_validation_id,
        'sourceEventId', v_validation.event_id,
        'sourceTriageResultId', v_validation.triage_result_id,
        'sourceAttemptNumber', v_attempt_number,
        'analystClassification', v_validation.classification,
        'initialClassification', v_initial_classification,
        'applicationKey', v_application_key,
        'listenerKey', v_listener_key,
        'ruleId', v_rule_id,
        'ruleFamily', v_rule_family,
        'endpointPattern', v_endpoint_pattern,
        'matchVariablePattern', v_match_variable_pattern,
        'fact', v_fact
    );

    IF v_current.application_key IS NOT DISTINCT FROM v_application_key
       AND v_current.listener_key IS NOT DISTINCT FROM v_listener_key
       AND v_current.rule_id IS NOT DISTINCT FROM v_rule_id
       AND v_current.rule_family IS NOT DISTINCT FROM v_rule_family
       AND v_current.endpoint_pattern IS NOT DISTINCT FROM v_endpoint_pattern
       AND v_current.match_variable_pattern IS NOT DISTINCT FROM v_match_variable_pattern
       AND v_current.fact = v_fact
       AND v_current.structured_memory = v_structured_memory THEN
        RETURN 'CURRENT';
    END IF;

    UPDATE public.memory_item
    SET status = 'SUPERSEDED', retired_at = now()
    WHERE memory_id = v_current.memory_id;

    SELECT COALESCE(MAX(mi.version), 0) + 1
    INTO v_next_version
    FROM public.memory_item mi
    WHERE mi.source_validation_id = p_analyst_validation_id;

    INSERT INTO public.memory_item (
        application_key,
        listener_key,
        rule_id,
        rule_family,
        endpoint_pattern,
        match_variable_pattern,
        fact,
        structured_memory,
        status,
        version,
        source_validation_id,
        supersedes_memory_id
    )
    VALUES (
        v_application_key,
        v_listener_key,
        v_rule_id,
        v_rule_family,
        v_endpoint_pattern,
        v_match_variable_pattern,
        v_fact,
        v_structured_memory,
        'VALIDATED',
        v_next_version,
        p_analyst_validation_id,
        v_current.memory_id
    );

    RETURN 'SUPERSEDED_AND_CREATED';
END;
$function$;

-- The role used by n8n may execute the function through the trigger. Do not
-- expose a callable write-capable function to PUBLIC.
REVOKE ALL ON FUNCTION public.reconcile_memory_for_validation(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.reconcile_memory_for_validation(bigint) TO waf_triage_agent;

CREATE OR REPLACE FUNCTION public.reconcile_memory_after_validation_update()
RETURNS trigger
LANGUAGE plpgsql
AS $trigger$
BEGIN
    PERFORM public.reconcile_memory_for_validation(NEW.analyst_validation_id);
    RETURN NEW;
END;
$trigger$;

REVOKE ALL ON FUNCTION public.reconcile_memory_after_validation_update() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.reconcile_memory_after_validation_update() TO waf_triage_agent;

DROP TRIGGER IF EXISTS trg_reconcile_memory_after_validation_update
ON public.analyst_validation;

CREATE TRIGGER trg_reconcile_memory_after_validation_update
AFTER UPDATE OF
    classification,
    comment,
    reusable_knowledge,
    validation_purpose,
    event_id,
    triage_result_id
ON public.analyst_validation
FOR EACH ROW
WHEN (
    OLD.classification IS DISTINCT FROM NEW.classification
    OR btrim(COALESCE(OLD.comment, '')) IS DISTINCT FROM btrim(COALESCE(NEW.comment, ''))
    OR OLD.reusable_knowledge IS DISTINCT FROM NEW.reusable_knowledge
    OR OLD.validation_purpose IS DISTINCT FROM NEW.validation_purpose
    OR OLD.event_id IS DISTINCT FROM NEW.event_id
    OR OLD.triage_result_id IS DISTINCT FROM NEW.triage_result_id
)
EXECUTE FUNCTION public.reconcile_memory_after_validation_update();

-- Fail closed if an earlier implementation ever produced more than one active
-- row for the same validation: keep only the newest active version before the
-- reconciliation/backfill and unique-index creation below.
WITH ranked_active AS (
    SELECT
        mi.memory_id,
        ROW_NUMBER() OVER (
            PARTITION BY mi.source_validation_id
            ORDER BY mi.version DESC, mi.memory_id DESC
        ) AS active_rank
    FROM public.memory_item mi
    WHERE mi.status = 'VALIDATED'
)
UPDATE public.memory_item mi
SET status = 'SUPERSEDED',
    retired_at = COALESCE(mi.retired_at, now())
FROM ranked_active ranked
WHERE ranked.memory_id = mi.memory_id
  AND ranked.active_rank > 1;

-- Repair any stale active memory that predates this migration. This is what
-- reconciles the currently observed memory #2 without deleting history.
DO $backfill$
DECLARE
    v_validation_id bigint;
BEGIN
    FOR v_validation_id IN
        SELECT DISTINCT mi.source_validation_id
        FROM public.memory_item mi
        WHERE mi.status = 'VALIDATED'
        ORDER BY mi.source_validation_id
    LOOP
        PERFORM public.reconcile_memory_for_validation(v_validation_id);
    END LOOP;
END;
$backfill$;

-- Enforce the lifecycle invariant: at most one active VALIDATED version per
-- analyst validation. Historical SUPERSEDED/REVOKED versions remain untouched.
CREATE UNIQUE INDEX IF NOT EXISTS ux_memory_item_source_validation_validated
ON public.memory_item (source_validation_id)
WHERE status = 'VALIDATED';

INSERT INTO public.schema_migration (version, description)
VALUES (4, 'Reconcile memory versions when analyst validation changes')
ON CONFLICT (version) DO NOTHING;

COMMIT;
