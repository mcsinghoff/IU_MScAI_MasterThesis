\set ON_ERROR_STOP on

-- Synthetic generator oracle for the 1,000-event thesis dataset.
--
-- Scope:
--   - held-out July 2026 cohort from experiment run 2
--   - held-out August 2026 cohort from experiment run 4
--
-- The oracle is derived from the pre-defined synthetic scenario semantics.
-- It intentionally does not use model predictions, treatment outputs, or
-- retrieved memory. The same rules reproduce the June generator distribution
-- (80 TP / 105 FP / 15 review) when applied to the June scenarios.
--
-- Expected held-out distribution:
--   July  : 154 TRUE_POSITIVE / 246 FALSE_POSITIVE
--   August: 154 TRUE_POSITIVE / 246 FALSE_POSITIVE
--   Total : 308 TRUE_POSITIVE / 492 FALSE_POSITIVE
--
-- This file is idempotent for analyst_key synthetic-generator-oracle-v1.
-- It refuses to proceed when unexpected held-out GT/adjudication rows exist.

BEGIN;

CREATE TEMP TABLE synthetic_oracle_v1 ON COMMIT DROP AS
WITH heldout AS (
    SELECT DISTINCT
        event.event_id,
        event.event_time,
        event.rule_id,
        split_part(event.request_uri, '?', 1) AS request_path,
        COALESCE(event.raw_event->>'details_data_s', '') AS details_data
    FROM public.waf_event event
    JOIN public.experiment_run_event cohort
      ON cohort.event_id = event.event_id
    WHERE cohort.experiment_run_id IN (2, 4)
),
classified AS (
    SELECT
        heldout.*,
        CASE
            WHEN rule_id = '920440'
             AND request_path = '/downloads/demo-signing.key'
                THEN 'FALSE_POSITIVE'

            WHEN rule_id = '930110'
             AND request_path = '/api/files/read'
                THEN 'TRUE_POSITIVE'
            WHEN rule_id = '930110'
             AND request_path = '/api/artifacts/normalize'
                THEN 'FALSE_POSITIVE'
            WHEN rule_id = '930120'
             AND request_path = '/api/files/read'
                THEN 'TRUE_POSITIVE'
            WHEN rule_id = '930120'
             AND request_path = '/api/kb/search'
                THEN 'FALSE_POSITIVE'
            WHEN rule_id = '930130'
             AND request_path IN ('/.env', '/.git/config', '/config/config.yml')
                THEN 'TRUE_POSITIVE'

            WHEN rule_id = '931100'
             AND request_path = '/legacy/include'
                THEN 'TRUE_POSITIVE'
            WHEN rule_id = '931100'
             AND request_path = '/api/integrations/validate'
                THEN 'FALSE_POSITIVE'

            WHEN rule_id = '932100'
             AND request_path = '/api/files/convert'
                THEN 'TRUE_POSITIVE'
            WHEN rule_id = '932130'
             AND request_path = '/api/export/run'
                THEN 'TRUE_POSITIVE'
            WHEN rule_id = '932130'
             AND request_path = '/api/pipelines/validate'
             AND (
                    details_data LIKE '%$(cat /etc/passwd)%'
                 OR details_data LIKE '%$(id)%'
                 OR details_data LIKE '%$(uname -a)%'
             )
                THEN 'TRUE_POSITIVE'
            WHEN rule_id = '932130'
             AND request_path = '/api/pipelines/validate'
             AND (
                    details_data LIKE '%backup-\${ENV}-$(date +%H%M).tar.gz%'
                 OR details_data LIKE '%artifact-\${BUILD_ID}-$(date +%Y%m%d).zip%'
                 OR details_data LIKE '%release-\${BRANCH}-$(printf "%s" build).tgz%'
             )
                THEN 'FALSE_POSITIVE'

            WHEN rule_id = '941110'
             AND request_path = '/api/profile/update'
                THEN 'TRUE_POSITIVE'
            WHEN rule_id = '941110'
             AND request_path = '/api/chat/generate'
             AND (
                    details_data LIKE '%attacker.example.invalid%'
                 OR details_data LIKE '%alert(document.domain)%'
                 OR details_data LIKE '%innerHTML="owned"%'
             )
                THEN 'TRUE_POSITIVE'
            WHEN rule_id = '941110'
             AND request_path = '/api/chat/generate'
             AND (
                    details_data LIKE '%Markdown code example:%'
                 OR details_data LIKE '%Security lesson:%'
                 OR details_data LIKE '%Explain why <script>%'
             )
                THEN 'FALSE_POSITIVE'
            WHEN rule_id = '941120'
             AND request_path = '/api/comments/create'
                THEN 'TRUE_POSITIVE'
            WHEN rule_id = '941120'
             AND request_path = '/api/templates/preview'
                THEN 'FALSE_POSITIVE'
            WHEN rule_id = '941130'
             AND request_path = '/api/assets/import'
                THEN 'FALSE_POSITIVE'

            WHEN rule_id = '942100'
             AND request_path = '/api/chat/generate'
                THEN 'FALSE_POSITIVE'
            WHEN rule_id = '942130'
             AND request_path = '/api/account/lookup'
                THEN 'TRUE_POSITIVE'
            WHEN rule_id = '942130'
             AND request_path = '/auth/callback'
                THEN 'TRUE_POSITIVE'
            WHEN rule_id = '942130'
             AND request_path ~ '^/(de|en|fr)/application-002/my-account$'
                THEN 'FALSE_POSITIVE'
            WHEN rule_id = '942260'
             AND request_path = '/api/catalog/item'
                THEN 'TRUE_POSITIVE'
            WHEN rule_id = '942260'
             AND request_path = '/api/reports/query'
                THEN 'FALSE_POSITIVE'
            WHEN rule_id = '942260'
             AND request_path = '/auth/callback'
                THEN 'FALSE_POSITIVE'

            ELSE NULL
        END::text AS classification
    FROM heldout
)
SELECT *
FROM classified;

DO $assert$
DECLARE
    v_total integer;
    v_unclassified integer;
    v_july integer;
    v_august integer;
    v_july_tp integer;
    v_july_fp integer;
    v_august_tp integer;
    v_august_fp integer;
    v_existing_other_gt integer;
    v_existing_adjudication integer;
BEGIN
    SELECT COUNT(*)::integer,
           COUNT(*) FILTER (WHERE classification IS NULL)::integer,
           COUNT(*) FILTER (
               WHERE event_time >= '2026-07-01T00:00:00Z'
                 AND event_time <  '2026-08-01T00:00:00Z'
           )::integer,
           COUNT(*) FILTER (
               WHERE event_time >= '2026-08-01T00:00:00Z'
                 AND event_time <  '2026-09-01T00:00:00Z'
           )::integer,
           COUNT(*) FILTER (
               WHERE event_time >= '2026-07-01T00:00:00Z'
                 AND event_time <  '2026-08-01T00:00:00Z'
                 AND classification = 'TRUE_POSITIVE'
           )::integer,
           COUNT(*) FILTER (
               WHERE event_time >= '2026-07-01T00:00:00Z'
                 AND event_time <  '2026-08-01T00:00:00Z'
                 AND classification = 'FALSE_POSITIVE'
           )::integer,
           COUNT(*) FILTER (
               WHERE event_time >= '2026-08-01T00:00:00Z'
                 AND event_time <  '2026-09-01T00:00:00Z'
                 AND classification = 'TRUE_POSITIVE'
           )::integer,
           COUNT(*) FILTER (
               WHERE event_time >= '2026-08-01T00:00:00Z'
                 AND event_time <  '2026-09-01T00:00:00Z'
                 AND classification = 'FALSE_POSITIVE'
           )::integer
    INTO v_total, v_unclassified, v_july, v_august,
         v_july_tp, v_july_fp, v_august_tp, v_august_fp
    FROM synthetic_oracle_v1;

    IF v_total <> 800 THEN
        RAISE EXCEPTION 'Synthetic oracle expected 800 held-out events, found %', v_total;
    END IF;
    IF v_unclassified <> 0 THEN
        RAISE EXCEPTION 'Synthetic oracle left % held-out events unclassified', v_unclassified;
    END IF;
    IF v_july <> 400 OR v_august <> 400 THEN
        RAISE EXCEPTION
            'Synthetic oracle expected July/August 400/400 events, found %/%',
            v_july, v_august;
    END IF;
    IF v_july_tp <> 154 OR v_july_fp <> 246
       OR v_august_tp <> 154 OR v_august_fp <> 246 THEN
        RAISE EXCEPTION
            'Synthetic oracle distribution mismatch. July TP/FP=%/%, August TP/FP=%/%',
            v_july_tp, v_july_fp, v_august_tp, v_august_fp;
    END IF;

    SELECT COUNT(*)::integer
    INTO v_existing_other_gt
    FROM public.analyst_validation validation
    JOIN synthetic_oracle_v1 oracle
      ON oracle.event_id = validation.event_id
    WHERE validation.validation_purpose = 'GROUND_TRUTH'
      AND validation.analyst_key <> 'synthetic-generator-oracle-v1';

    SELECT COUNT(*)::integer
    INTO v_existing_adjudication
    FROM public.analyst_validation validation
    JOIN synthetic_oracle_v1 oracle
      ON oracle.event_id = validation.event_id
    WHERE validation.validation_purpose = 'ADJUDICATION';

    IF v_existing_other_gt <> 0 THEN
        RAISE EXCEPTION
            'Held-out cohort already contains % non-oracle GROUND_TRUTH rows',
            v_existing_other_gt;
    END IF;
    IF v_existing_adjudication <> 0 THEN
        RAISE EXCEPTION
            'Held-out cohort already contains % ADJUDICATION rows',
            v_existing_adjudication;
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.analyst_validation validation
        JOIN synthetic_oracle_v1 oracle
          ON oracle.event_id = validation.event_id
        WHERE validation.validation_purpose = 'GROUND_TRUTH'
          AND validation.analyst_key = 'synthetic-generator-oracle-v1'
          AND validation.classification IS DISTINCT FROM oracle.classification
    ) THEN
        RAISE EXCEPTION
            'Existing synthetic-generator-oracle-v1 label disagrees with deterministic oracle';
    END IF;
END;
$assert$;

INSERT INTO public.analyst_validation (
    event_id,
    triage_result_id,
    analyst_key,
    validation_purpose,
    classification,
    comment,
    reusable_knowledge,
    validated_at
)
SELECT
    oracle.event_id,
    NULL,
    'synthetic-generator-oracle-v1',
    'GROUND_TRUTH',
    oracle.classification,
    'Synthetic generator oracle v1; label derived from pre-defined scenario semantics.',
    false,
    clock_timestamp()
FROM synthetic_oracle_v1 oracle
WHERE NOT EXISTS (
    SELECT 1
    FROM public.analyst_validation existing
    WHERE existing.event_id = oracle.event_id
      AND existing.analyst_key = 'synthetic-generator-oracle-v1'
      AND existing.validation_purpose = 'GROUND_TRUTH'
);

DO $post_assert$
DECLARE
    v_count integer;
    v_tp integer;
    v_fp integer;
    v_duplicate_events integer;
BEGIN
    SELECT
        COUNT(*)::integer,
        COUNT(*) FILTER (WHERE validation.classification = 'TRUE_POSITIVE')::integer,
        COUNT(*) FILTER (WHERE validation.classification = 'FALSE_POSITIVE')::integer
    INTO v_count, v_tp, v_fp
    FROM public.analyst_validation validation
    JOIN synthetic_oracle_v1 oracle
      ON oracle.event_id = validation.event_id
    WHERE validation.analyst_key = 'synthetic-generator-oracle-v1'
      AND validation.validation_purpose = 'GROUND_TRUTH';

    SELECT COUNT(*)::integer
    INTO v_duplicate_events
    FROM (
        SELECT validation.event_id
        FROM public.analyst_validation validation
        JOIN synthetic_oracle_v1 oracle
          ON oracle.event_id = validation.event_id
        WHERE validation.analyst_key = 'synthetic-generator-oracle-v1'
          AND validation.validation_purpose = 'GROUND_TRUTH'
        GROUP BY validation.event_id
        HAVING COUNT(*) <> 1
    ) duplicates;

    IF v_count <> 800 OR v_tp <> 308 OR v_fp <> 492 OR v_duplicate_events <> 0 THEN
        RAISE EXCEPTION
            'Post-insert oracle assertion failed: count %, TP %, FP %, duplicate events %',
            v_count, v_tp, v_fp, v_duplicate_events;
    END IF;
END;
$post_assert$;

SELECT
    date_trunc('month', oracle.event_time)::date AS month,
    validation.classification,
    COUNT(*) AS events
FROM synthetic_oracle_v1 oracle
JOIN public.analyst_validation validation
  ON validation.event_id = oracle.event_id
 AND validation.analyst_key = 'synthetic-generator-oracle-v1'
 AND validation.validation_purpose = 'GROUND_TRUTH'
GROUP BY 1, 2
ORDER BY 1, 2;

SELECT
    COUNT(*) AS total_ground_truth,
    COUNT(*) FILTER (
        WHERE validation.classification = 'TRUE_POSITIVE'
    ) AS true_positive,
    COUNT(*) FILTER (
        WHERE validation.classification = 'FALSE_POSITIVE'
    ) AS false_positive
FROM public.analyst_validation validation
JOIN synthetic_oracle_v1 oracle
  ON oracle.event_id = validation.event_id
WHERE validation.analyst_key = 'synthetic-generator-oracle-v1'
  AND validation.validation_purpose = 'GROUND_TRUTH';

COMMIT;
