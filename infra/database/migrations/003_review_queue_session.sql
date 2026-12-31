BEGIN;

CREATE TABLE IF NOT EXISTS review_queue_session (
    review_session_token uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    analyst_key text NOT NULL,
    validation_purpose text NOT NULL
        CHECK (validation_purpose IN ('FEEDBACK', 'GROUND_TRUTH', 'ADJUDICATION')),
    created_at timestamptz NOT NULL DEFAULT now(),
    expires_at timestamptz NOT NULL DEFAULT (now() + interval '30 minutes'),
    last_used_at timestamptz,
    CHECK (expires_at > created_at)
);

CREATE INDEX IF NOT EXISTS ix_review_queue_session_expiry
    ON review_queue_session (expires_at);

CREATE INDEX IF NOT EXISTS ix_review_queue_session_analyst_purpose
    ON review_queue_session (analyst_key, validation_purpose, expires_at);

GRANT SELECT, INSERT, UPDATE, DELETE ON review_queue_session TO waf_triage_agent;

INSERT INTO schema_migration (version, description)
VALUES (3, 'Add short-lived authenticated sessions for the analyst review queue')
ON CONFLICT (version) DO NOTHING;

COMMIT;
