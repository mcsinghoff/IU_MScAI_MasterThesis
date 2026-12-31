BEGIN;

ALTER TABLE analyst_validation
    ADD COLUMN IF NOT EXISTS reusable_knowledge boolean NOT NULL DEFAULT false;

CREATE UNIQUE INDEX IF NOT EXISTS ux_analyst_validation_result_analyst_purpose
    ON analyst_validation (triage_result_id, analyst_key, validation_purpose)
    WHERE triage_result_id IS NOT NULL;

INSERT INTO schema_migration (version, description)
VALUES (2, 'Add reusable-knowledge marker and duplicate guard for analyst validation')
ON CONFLICT (version) DO NOTHING;

COMMIT;
