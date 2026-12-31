BEGIN;

CREATE TABLE IF NOT EXISTS schema_migration (
    version integer PRIMARY KEY,
    description text NOT NULL,
    applied_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS context_version (
    context_version_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    scope_type text NOT NULL CHECK (scope_type IN ('ORGANIZATION', 'APPLICATION', 'LISTENER')),
    scope_key text NOT NULL,
    version integer NOT NULL CHECK (version > 0),
    source_path text NOT NULL,
    source_commit text,
    content_hash text NOT NULL,
    content_markdown text NOT NULL,
    runtime_context jsonb NOT NULL DEFAULT '{}'::jsonb,
    is_active boolean NOT NULL DEFAULT true,
    created_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (scope_type, scope_key, version)
);

CREATE UNIQUE INDEX IF NOT EXISTS ux_context_version_active_scope
    ON context_version (scope_type, scope_key)
    WHERE is_active;

CREATE TABLE IF NOT EXISTS crs_rule (
    rule_id text PRIMARY KEY,
    rule_name text,
    rule_family text,
    attack_category text,
    paranoia_level smallint CHECK (paranoia_level BETWEEN 1 AND 4),
    source_version text,
    metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
    updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS experiment_run (
    experiment_run_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    run_name text NOT NULL,
    memory_enabled boolean NOT NULL,
    model_provider text NOT NULL DEFAULT 'OpenAI',
    model_name text NOT NULL,
    model_version text,
    prompt_version text NOT NULL,
    configuration jsonb NOT NULL DEFAULT '{}'::jsonb,
    status text NOT NULL DEFAULT 'PLANNED'
        CHECK (status IN ('PLANNED', 'RUNNING', 'COMPLETED', 'FAILED')),
    started_at timestamptz,
    completed_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS waf_event (
    event_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    source_event_id text,
    source_type text NOT NULL DEFAULT 'LOG_ANALYTICS_CSV',
    import_batch text,
    event_time timestamptz,
    application_key text,
    listener_key text,
    hostname text,
    environment text,
    waf_mode text CHECK (waf_mode IS NULL OR waf_mode IN ('DETECTION', 'PREVENTION')),
    rule_id text,
    rule_group text,
    message text,
    action text,
    request_method text,
    request_uri text,
    match_variable text,
    match_value text,
    client_id_pseudonym text,
    content_hash text,
    normalized_event jsonb NOT NULL DEFAULT '{}'::jsonb,
    raw_event jsonb NOT NULL DEFAULT '{}'::jsonb,
    imported_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS ix_waf_event_event_time ON waf_event (event_time);
CREATE INDEX IF NOT EXISTS ix_waf_event_application_rule ON waf_event (application_key, rule_id);
CREATE INDEX IF NOT EXISTS ix_waf_event_listener_rule ON waf_event (listener_key, rule_id);
CREATE INDEX IF NOT EXISTS ix_waf_event_content_hash ON waf_event (content_hash);

CREATE TABLE IF NOT EXISTS triage_result (
    triage_result_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    experiment_run_id bigint NOT NULL REFERENCES experiment_run (experiment_run_id) ON DELETE CASCADE,
    event_id bigint NOT NULL REFERENCES waf_event (event_id) ON DELETE CASCADE,
    attempt_number integer NOT NULL DEFAULT 1 CHECK (attempt_number > 0),
    memory_enabled boolean NOT NULL,
    classification text NOT NULL
        CHECK (classification IN ('TRUE_POSITIVE', 'FALSE_POSITIVE', 'NEEDS_MANUAL_REVIEW')),
    confidence numeric(5,4) CHECK (confidence IS NULL OR (confidence >= 0 AND confidence <= 1)),
    rationale text,
    evidence jsonb NOT NULL DEFAULT '[]'::jsonb,
    recommended_action text,
    model_provider text NOT NULL,
    model_name text NOT NULL,
    model_version text,
    prompt_version text NOT NULL,
    input_tokens integer CHECK (input_tokens IS NULL OR input_tokens >= 0),
    output_tokens integer CHECK (output_tokens IS NULL OR output_tokens >= 0),
    latency_ms integer CHECK (latency_ms IS NULL OR latency_ms >= 0),
    response_metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
    created_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (experiment_run_id, event_id, attempt_number)
);

CREATE INDEX IF NOT EXISTS ix_triage_result_event ON triage_result (event_id);
CREATE INDEX IF NOT EXISTS ix_triage_result_run_classification
    ON triage_result (experiment_run_id, classification);

CREATE TABLE IF NOT EXISTS triage_context_usage (
    triage_result_id bigint NOT NULL REFERENCES triage_result (triage_result_id) ON DELETE CASCADE,
    context_version_id bigint NOT NULL REFERENCES context_version (context_version_id),
    usage_role text NOT NULL CHECK (usage_role IN ('ORGANIZATION', 'APPLICATION', 'LISTENER')),
    PRIMARY KEY (triage_result_id, context_version_id)
);

CREATE TABLE IF NOT EXISTS analyst_validation (
    analyst_validation_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    event_id bigint NOT NULL REFERENCES waf_event (event_id) ON DELETE CASCADE,
    triage_result_id bigint REFERENCES triage_result (triage_result_id) ON DELETE SET NULL,
    analyst_key text NOT NULL,
    validation_purpose text NOT NULL
        CHECK (validation_purpose IN ('FEEDBACK', 'GROUND_TRUTH', 'ADJUDICATION')),
    classification text NOT NULL
        CHECK (classification IN ('TRUE_POSITIVE', 'FALSE_POSITIVE', 'NEEDS_MANUAL_REVIEW')),
    comment text,
    validated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS ix_analyst_validation_event ON analyst_validation (event_id);
CREATE INDEX IF NOT EXISTS ix_analyst_validation_purpose ON analyst_validation (validation_purpose);

CREATE TABLE IF NOT EXISTS memory_item (
    memory_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    application_key text,
    listener_key text,
    rule_id text,
    rule_family text,
    endpoint_pattern text,
    match_variable_pattern text,
    fact text NOT NULL,
    structured_memory jsonb NOT NULL DEFAULT '{}'::jsonb,
    status text NOT NULL DEFAULT 'VALIDATED'
        CHECK (status IN ('VALIDATED', 'SUPERSEDED', 'REVOKED')),
    version integer NOT NULL DEFAULT 1 CHECK (version > 0),
    source_validation_id bigint NOT NULL REFERENCES analyst_validation (analyst_validation_id),
    supersedes_memory_id bigint REFERENCES memory_item (memory_id),
    created_at timestamptz NOT NULL DEFAULT now(),
    retired_at timestamptz
);

CREATE INDEX IF NOT EXISTS ix_memory_item_application_rule
    ON memory_item (application_key, rule_id)
    WHERE status = 'VALIDATED';
CREATE INDEX IF NOT EXISTS ix_memory_item_listener_rule
    ON memory_item (listener_key, rule_id)
    WHERE status = 'VALIDATED';

CREATE TABLE IF NOT EXISTS memory_retrieval (
    memory_retrieval_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    triage_result_id bigint NOT NULL REFERENCES triage_result (triage_result_id) ON DELETE CASCADE,
    memory_id bigint NOT NULL REFERENCES memory_item (memory_id),
    retrieval_rank integer NOT NULL CHECK (retrieval_rank > 0),
    retrieval_method text NOT NULL
        CHECK (retrieval_method IN ('EXACT', 'STRUCTURED', 'VECTOR')),
    similarity_score numeric(7,6)
        CHECK (similarity_score IS NULL OR (similarity_score >= 0 AND similarity_score <= 1)),
    retrieved_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (triage_result_id, memory_id)
);

CREATE INDEX IF NOT EXISTS ix_memory_retrieval_result_rank
    ON memory_retrieval (triage_result_id, retrieval_rank);

INSERT INTO schema_migration (version, description)
VALUES (1, 'Initial WAF triage schema')
ON CONFLICT (version) DO NOTHING;

COMMIT;
