BEGIN;

CREATE TABLE IF NOT EXISTS public.exclusion_recommendation (
    exclusion_recommendation_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    source_triage_result_id bigint NOT NULL REFERENCES public.triage_result(triage_result_id),
    event_id bigint NOT NULL REFERENCES public.waf_event(event_id),
    attempt_number integer NOT NULL DEFAULT 1 CHECK (attempt_number > 0),
    ground_truth_provenance jsonb NOT NULL CHECK (jsonb_typeof(ground_truth_provenance) = 'object'),
    recommendation_status text NOT NULL CHECK (recommendation_status IN (
        'RECOMMEND_EXCLUSION','NO_EXCLUSION_RECOMMENDED','INSUFFICIENT_EVIDENCE'
    )),
    recommendation_payload jsonb NOT NULL CHECK (jsonb_typeof(recommendation_payload) = 'object'),
    technical_validation_status text NOT NULL CHECK (technical_validation_status IN ('PASS','FAIL','NOT_APPLICABLE')),
    technical_validation_errors jsonb NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(technical_validation_errors) = 'array'),
    technical_validation_warnings jsonb NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(technical_validation_warnings) = 'array'),
    narrowness_risk text NOT NULL CHECK (narrowness_risk IN ('LOW','MEDIUM','HIGH','NOT_APPLICABLE')),
    bicep_snippet text,
    model_metadata jsonb NOT NULL CHECK (jsonb_typeof(model_metadata) = 'object'),
    prompt_version text NOT NULL,
    source_revision text NOT NULL,
    input_fingerprint text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (source_triage_result_id, attempt_number),
    CHECK (recommendation_status = 'RECOMMEND_EXCLUSION' OR bicep_snippet IS NULL),
    CHECK (technical_validation_status = 'PASS' OR bicep_snippet IS NULL)
);

CREATE TABLE IF NOT EXISTS public.exclusion_recommendation_review (
    exclusion_recommendation_review_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    exclusion_recommendation_id bigint NOT NULL REFERENCES public.exclusion_recommendation(exclusion_recommendation_id),
    reviewer_key text NOT NULL CHECK (length(btrim(reviewer_key)) BETWEEN 1 AND 128),
    review_version integer NOT NULL CHECK (review_version > 0),
    technical_correctness text NOT NULL CHECK (technical_correctness IN ('PASS','PARTIAL','FAIL','NOT_ASSESSABLE')),
    resolves_false_positive text NOT NULL CHECK (resolves_false_positive IN ('PASS','PARTIAL','FAIL','NOT_ASSESSABLE')),
    narrowness text NOT NULL CHECK (narrowness IN ('PASS','PARTIAL','FAIL','NOT_ASSESSABLE')),
    security_preserving text NOT NULL CHECK (security_preserving IN ('PASS','PARTIAL','FAIL','NOT_ASSESSABLE')),
    evidence_support text NOT NULL CHECK (evidence_support IN ('PASS','PARTIAL','FAIL','NOT_ASSESSABLE')),
    overall_disposition text NOT NULL CHECK (overall_disposition IN (
        'ACCEPT_UNCHANGED','ACCEPT_MINOR_MODIFICATION','ACCEPT_SUBSTANTIAL_MODIFICATION',
        'REJECT_TECHNICAL','REJECT_OVERBROAD','REJECT_UNSUPPORTED',
        'APPROPRIATE_NON_GENERATION','INAPPROPRIATE_NON_GENERATION'
    )),
    comment text,
    reviewed_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (exclusion_recommendation_id, reviewer_key, review_version)
);

CREATE TABLE IF NOT EXISTS public.exclusion_recommendation_evaluation (
    exclusion_recommendation_evaluation_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    evaluation_name text NOT NULL CHECK (length(btrim(evaluation_name)) BETWEEN 1 AND 200),
    minimum_reviewer_count integer NOT NULL CHECK (minimum_reviewer_count BETWEEN 1 AND 10),
    algorithm_version text NOT NULL,
    source_revision text NOT NULL,
    input_fingerprint text NOT NULL UNIQUE,
    summary jsonb NOT NULL CHECK (jsonb_typeof(summary) = 'object'),
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS ix_exclusion_recommendation_event
    ON public.exclusion_recommendation(event_id, created_at);
CREATE INDEX IF NOT EXISTS ix_exclusion_review_latest
    ON public.exclusion_recommendation_review(exclusion_recommendation_id, reviewer_key, review_version DESC);

CREATE OR REPLACE FUNCTION public.wf08_reject_mutation()
RETURNS trigger LANGUAGE plpgsql AS $fn$
BEGIN
    RAISE EXCEPTION '% is immutable; append a new review version or recommendation attempt', TG_TABLE_NAME;
END;
$fn$;

DROP TRIGGER IF EXISTS trg_exclusion_recommendation_immutable ON public.exclusion_recommendation;
CREATE TRIGGER trg_exclusion_recommendation_immutable
BEFORE UPDATE OR DELETE ON public.exclusion_recommendation
FOR EACH ROW EXECUTE FUNCTION public.wf08_reject_mutation();

DROP TRIGGER IF EXISTS trg_exclusion_review_immutable ON public.exclusion_recommendation_review;
CREATE TRIGGER trg_exclusion_review_immutable
BEFORE UPDATE OR DELETE ON public.exclusion_recommendation_review
FOR EACH ROW EXECUTE FUNCTION public.wf08_reject_mutation();

DROP TRIGGER IF EXISTS trg_exclusion_evaluation_immutable ON public.exclusion_recommendation_evaluation;
CREATE TRIGGER trg_exclusion_evaluation_immutable
BEFORE UPDATE OR DELETE ON public.exclusion_recommendation_evaluation
FOR EACH ROW EXECUTE FUNCTION public.wf08_reject_mutation();

CREATE OR REPLACE FUNCTION public.wf08_resolve_ground_truth(
    p_event_id bigint,
    p_minimum_votes integer
) RETURNS jsonb
LANGUAGE sql STABLE AS $fn$
WITH latest_adjudication AS (
    SELECT DISTINCT ON (analyst_key)
        analyst_validation_id, analyst_key, classification, validated_at
    FROM public.analyst_validation
    WHERE event_id = p_event_id AND validation_purpose = 'ADJUDICATION'
    ORDER BY analyst_key, validated_at DESC, analyst_validation_id DESC
), adjudication AS (
    SELECT count(*)::integer vote_count,
           count(DISTINCT classification)::integer label_count,
           min(classification) label,
           coalesce(array_agg(analyst_validation_id ORDER BY analyst_validation_id),'{}'::bigint[]) validation_ids
    FROM latest_adjudication
), latest_ground_truth AS (
    SELECT DISTINCT ON (analyst_key)
        analyst_validation_id, analyst_key, classification, validated_at
    FROM public.analyst_validation
    WHERE event_id = p_event_id AND validation_purpose = 'GROUND_TRUTH'
    ORDER BY analyst_key, validated_at DESC, analyst_validation_id DESC
), ground_truth AS (
    SELECT count(*)::integer vote_count,
           count(DISTINCT classification)::integer label_count,
           min(classification) label,
           coalesce(array_agg(analyst_validation_id ORDER BY analyst_validation_id),'{}'::bigint[]) validation_ids
    FROM latest_ground_truth
), resolved AS (
    SELECT CASE
             WHEN a.vote_count > 0 AND a.label_count = 1 THEN a.label
             WHEN a.vote_count > 0 THEN NULL
             WHEN g.vote_count >= p_minimum_votes AND g.label_count = 1 THEN g.label
             ELSE NULL
           END label,
           CASE
             WHEN a.vote_count > 0 AND a.label_count = 1 THEN 'ADJUDICATION'
             WHEN a.vote_count = 0 AND g.vote_count >= p_minimum_votes AND g.label_count = 1 THEN 'CONSENSUS'
             ELSE NULL
           END source,
           CASE
             WHEN a.vote_count > 0 AND a.label_count = 1 THEN a.vote_count
             WHEN a.vote_count = 0 AND g.vote_count >= p_minimum_votes AND g.label_count = 1 THEN g.vote_count
             ELSE 0
           END vote_count,
           CASE
             WHEN a.vote_count > 0 AND a.label_count = 1 THEN a.validation_ids
             WHEN a.vote_count = 0 AND g.vote_count >= p_minimum_votes AND g.label_count = 1 THEN g.validation_ids
             ELSE '{}'::bigint[]
           END validation_ids,
           a.vote_count adjudication_vote_count,
           g.vote_count ground_truth_vote_count
    FROM adjudication a CROSS JOIN ground_truth g
)
SELECT jsonb_build_object(
    'label', label,
    'source', source,
    'voteCount', vote_count,
    'validationIds', to_jsonb(validation_ids),
    'adjudicationVoteCount', adjudication_vote_count,
    'groundTruthVoteCount', ground_truth_vote_count
) FROM resolved;
$fn$;

CREATE OR REPLACE FUNCTION public.wf08_load_generation_context(
    p_source_triage_result_id bigint,
    p_minimum_votes integer,
    p_attempt_number integer DEFAULT 1
) RETURNS jsonb
LANGUAGE sql STABLE AS $fn$
WITH source AS (
    SELECT tr.*, er.configuration,
           e.event_time,e.application_key,e.listener_key,e.hostname,e.environment,e.waf_mode,e.action,
           e.rule_id,e.rule_group,e.message,e.request_method,e.request_uri,e.match_variable,e.match_value,e.content_hash
    FROM public.triage_result tr
    JOIN public.experiment_run er ON er.experiment_run_id = tr.experiment_run_id
    JOIN public.waf_event e ON e.event_id = tr.event_id
    WHERE tr.triage_result_id = p_source_triage_result_id AND tr.attempt_number = 1
), gt AS (
    SELECT public.wf08_resolve_ground_truth((SELECT event_id FROM source), p_minimum_votes) value
), contexts AS (
    SELECT coalesce(jsonb_agg(jsonb_build_object(
        'contextVersionId',cv.context_version_id,'usageRole',tcu.usage_role,
        'scopeType',cv.scope_type,'scopeKey',cv.scope_key,'contentMarkdown',cv.content_markdown,
        'runtimeContext',cv.runtime_context,'contentHash',cv.content_hash
    ) ORDER BY tcu.usage_role,cv.context_version_id),'[]'::jsonb) value
    FROM source s
    LEFT JOIN public.triage_context_usage tcu ON tcu.triage_result_id=s.triage_result_id
    LEFT JOIN public.context_version cv ON cv.context_version_id=tcu.context_version_id
    WHERE cv.context_version_id IS NOT NULL
), memories AS (
    SELECT coalesce(jsonb_agg(jsonb_build_object(
        'memoryId',mi.memory_id,'retrievalRank',mr.retrieval_rank,'retrievalMethod',mr.retrieval_method,
        'applicationKey',mi.application_key,'listenerKey',mi.listener_key,'ruleId',mi.rule_id,
        'ruleFamily',mi.rule_family,'endpointPattern',mi.endpoint_pattern,
        'matchVariablePattern',mi.match_variable_pattern,'fact',mi.fact,'version',mi.version
    ) ORDER BY mr.retrieval_rank,mi.memory_id),'[]'::jsonb) value
    FROM source s
    LEFT JOIN public.memory_retrieval mr ON mr.triage_result_id=s.triage_result_id
    LEFT JOIN public.memory_item mi ON mi.memory_id=mr.memory_id
    WHERE mi.memory_id IS NOT NULL
), existing AS (
    SELECT to_jsonb(er.*) value
    FROM public.exclusion_recommendation er
    WHERE er.source_triage_result_id=p_source_triage_result_id AND er.attempt_number=p_attempt_number
), rule_context AS (
    SELECT to_jsonb(cr.*) value
    FROM source s LEFT JOIN public.crs_rule cr ON cr.rule_id=s.rule_id
)
SELECT jsonb_build_object(
    'sourceFound', EXISTS(SELECT 1 FROM source),
    'source', (SELECT jsonb_build_object(
        'sourceTriageResultId',triage_result_id,'experimentRunId',experiment_run_id,'eventId',event_id,
        'sourceClassification',classification,'sourceRecommendedAction',recommended_action,
        'preliminaryExclusionCandidate',response_metadata->'exclusionCandidate',
        'model',jsonb_build_object('provider',model_provider,'name',model_name,'version',model_version,
            'sourcePromptVersion',prompt_version,'configuration',configuration),
        'event',jsonb_build_object('eventTime',event_time,'applicationKey',application_key,'listenerKey',listener_key,
            'hostname',hostname,'environment',environment,'wafMode',waf_mode,'action',action,
            'ruleId',rule_id,'ruleGroup',rule_group,'message',message,'requestMethod',request_method,
            'requestUri',request_uri,'matchVariable',match_variable,'matchValue',match_value,'contentHash',content_hash)
    ) FROM source),
    'groundTruth',(SELECT value FROM gt),
    'contexts',(SELECT value FROM contexts),
    'memories',(SELECT value FROM memories),
    'crsRule',(SELECT value FROM rule_context),
    'existingRecommendation',(SELECT value FROM existing)
);
$fn$;

CREATE OR REPLACE FUNCTION public.wf08_persist_recommendation(
    p_source_triage_result_id bigint,
    p_attempt_number integer,
    p_minimum_votes integer,
    p_expected_validation_ids bigint[],
    p_payload jsonb,
    p_technical_validation_status text,
    p_validation_errors jsonb,
    p_validation_warnings jsonb,
    p_narrowness_risk text,
    p_bicep_snippet text,
    p_model_metadata jsonb,
    p_prompt_version text,
    p_source_revision text
) RETURNS jsonb
LANGUAGE plpgsql AS $fn$
DECLARE
    v_event_id bigint;
    v_gt jsonb;
    v_fingerprint text;
    v_existing public.exclusion_recommendation%ROWTYPE;
    v_inserted public.exclusion_recommendation%ROWTYPE;
BEGIN
    PERFORM pg_advisory_xact_lock(hashtextextended('wf08-rec:'||p_source_triage_result_id||':'||p_attempt_number,0));
    SELECT event_id INTO v_event_id FROM public.triage_result
    WHERE triage_result_id=p_source_triage_result_id AND attempt_number=1;
    IF v_event_id IS NULL THEN RAISE EXCEPTION 'WF-08 source attempt-1 triage result not found'; END IF;
    v_gt := public.wf08_resolve_ground_truth(v_event_id,p_minimum_votes);
    IF v_gt->>'label' <> 'FALSE_POSITIVE' OR (v_gt->'validationIds') <> to_jsonb(p_expected_validation_ids) THEN
        RAISE EXCEPTION 'WF-08 independent false-positive ground truth changed during generation';
    END IF;
    v_fingerprint := md5(jsonb_build_object(
        'source',p_source_triage_result_id,'attempt',p_attempt_number,'groundTruth',v_gt,
        'payload',p_payload,'technicalStatus',p_technical_validation_status,'errors',p_validation_errors,
        'warnings',p_validation_warnings,'narrownessRisk',p_narrowness_risk,'bicep',p_bicep_snippet,
        'model',p_model_metadata,'promptVersion',p_prompt_version,'sourceRevision',p_source_revision
    )::text);
    SELECT * INTO v_existing FROM public.exclusion_recommendation
    WHERE source_triage_result_id=p_source_triage_result_id AND attempt_number=p_attempt_number;
    IF FOUND THEN
        IF v_existing.input_fingerprint <> v_fingerprint THEN
            RAISE EXCEPTION 'WF-08 immutable recommendation attempt already exists with different input';
        END IF;
        RETURN jsonb_build_object('status','EXISTING','recommendation',to_jsonb(v_existing));
    END IF;
    INSERT INTO public.exclusion_recommendation(
        source_triage_result_id,event_id,attempt_number,ground_truth_provenance,
        recommendation_status,recommendation_payload,technical_validation_status,
        technical_validation_errors,technical_validation_warnings,narrowness_risk,bicep_snippet,
        model_metadata,prompt_version,source_revision,input_fingerprint
    ) VALUES (
        p_source_triage_result_id,v_event_id,p_attempt_number,v_gt,
        p_payload->>'recommendationStatus',p_payload,p_technical_validation_status,
        p_validation_errors,p_validation_warnings,p_narrowness_risk,NULLIF(p_bicep_snippet,''),
        p_model_metadata,p_prompt_version,p_source_revision,v_fingerprint
    ) RETURNING * INTO v_inserted;
    RETURN jsonb_build_object('status','CREATED','recommendation',to_jsonb(v_inserted));
END;
$fn$;

CREATE OR REPLACE FUNCTION public.wf08_load_review_queue(
    p_reviewer_key text,
    p_reviewed_filter text DEFAULT 'PENDING',
    p_page_size integer DEFAULT 20,
    p_page_offset integer DEFAULT 0
) RETURNS jsonb
LANGUAGE sql STABLE AS $fn$
WITH latest AS (
    SELECT DISTINCT ON (exclusion_recommendation_id)
        exclusion_recommendation_id,review_version,technical_correctness,resolves_false_positive,
        narrowness,security_preserving,evidence_support,overall_disposition,comment,reviewed_at
    FROM public.exclusion_recommendation_review
    WHERE reviewer_key=p_reviewer_key
    ORDER BY exclusion_recommendation_id,review_version DESC
), filtered AS (
    SELECT er.*,e.application_key,e.listener_key,e.hostname,e.rule_id,e.rule_group,e.request_method,
           e.request_uri,e.match_variable,e.match_value,l.review_version,l.overall_disposition,l.reviewed_at
    FROM public.exclusion_recommendation er
    JOIN public.waf_event e ON e.event_id=er.event_id
    LEFT JOIN latest l ON l.exclusion_recommendation_id=er.exclusion_recommendation_id
    WHERE (p_reviewed_filter='ALL')
       OR (p_reviewed_filter='PENDING' AND l.review_version IS NULL)
       OR (p_reviewed_filter='REVIEWED' AND l.review_version IS NOT NULL)
), paged AS (
    SELECT * FROM filtered ORDER BY created_at,exclusion_recommendation_id
    LIMIT p_page_size OFFSET p_page_offset
)
SELECT jsonb_build_object(
    'totalCount',(SELECT count(*) FROM filtered),
    'rows',coalesce((SELECT jsonb_agg(to_jsonb(p) ORDER BY created_at,exclusion_recommendation_id) FROM paged p),'[]'::jsonb)
);
$fn$;

CREATE OR REPLACE FUNCTION public.wf08_persist_review(
    p_exclusion_recommendation_id bigint,
    p_reviewer_key text,
    p_technical_correctness text,
    p_resolves_false_positive text,
    p_narrowness text,
    p_security_preserving text,
    p_evidence_support text,
    p_overall_disposition text,
    p_comment text
) RETURNS jsonb
LANGUAGE plpgsql AS $fn$
DECLARE
    v_status text;
    v_version integer;
    v_row public.exclusion_recommendation_review%ROWTYPE;
BEGIN
    PERFORM pg_advisory_xact_lock(hashtextextended('wf08-review:'||p_exclusion_recommendation_id||':'||p_reviewer_key,0));
    SELECT recommendation_status INTO v_status FROM public.exclusion_recommendation
    WHERE exclusion_recommendation_id=p_exclusion_recommendation_id;
    IF v_status IS NULL THEN RAISE EXCEPTION 'WF-08 recommendation not found'; END IF;
    IF v_status='RECOMMEND_EXCLUSION' AND p_overall_disposition IN ('APPROPRIATE_NON_GENERATION','INAPPROPRIATE_NON_GENERATION') THEN
        RAISE EXCEPTION 'WF-08 non-generation disposition is incompatible with a generated recommendation';
    END IF;
    IF v_status<>'RECOMMEND_EXCLUSION' AND p_overall_disposition NOT IN ('APPROPRIATE_NON_GENERATION','INAPPROPRIATE_NON_GENERATION') THEN
        RAISE EXCEPTION 'WF-08 generated-recommendation disposition is incompatible with non-generation';
    END IF;
    SELECT coalesce(max(review_version),0)+1 INTO v_version
    FROM public.exclusion_recommendation_review
    WHERE exclusion_recommendation_id=p_exclusion_recommendation_id AND reviewer_key=p_reviewer_key;
    INSERT INTO public.exclusion_recommendation_review(
        exclusion_recommendation_id,reviewer_key,review_version,technical_correctness,
        resolves_false_positive,narrowness,security_preserving,evidence_support,overall_disposition,comment
    ) VALUES (
        p_exclusion_recommendation_id,p_reviewer_key,v_version,p_technical_correctness,
        p_resolves_false_positive,p_narrowness,p_security_preserving,p_evidence_support,
        p_overall_disposition,NULLIF(btrim(p_comment),'')
    ) RETURNING * INTO v_row;
    RETURN to_jsonb(v_row);
END;
$fn$;

CREATE OR REPLACE FUNCTION public.wf08_persist_evaluation(
    p_evaluation_name text,
    p_minimum_reviewer_count integer,
    p_source_revision text
) RETURNS jsonb
LANGUAGE plpgsql AS $fn$
DECLARE
    v_summary jsonb;
    v_fingerprint text;
    v_existing public.exclusion_recommendation_evaluation%ROWTYPE;
    v_inserted public.exclusion_recommendation_evaluation%ROWTYPE;
BEGIN
    WITH latest AS (
        SELECT DISTINCT ON (exclusion_recommendation_id,reviewer_key) *
        FROM public.exclusion_recommendation_review
        ORDER BY exclusion_recommendation_id,reviewer_key,review_version DESC
    ), rollup AS (
        SELECT exclusion_recommendation_id,count(*)::integer reviewer_count,
               bool_and(technical_correctness='PASS') all_technical,
               bool_and(resolves_false_positive='PASS') all_resolves,
               bool_and(narrowness='PASS') all_narrow,
               bool_and(security_preserving='PASS') all_safe,
               bool_and(evidence_support='PASS') all_evidence,
               bool_and(overall_disposition IN ('ACCEPT_UNCHANGED','ACCEPT_MINOR_MODIFICATION')) all_accepted,
               bool_or(overall_disposition='REJECT_OVERBROAD' OR narrowness='FAIL') any_overbroad,
               bool_or(security_preserving='FAIL') any_security_reducing,
               bool_and(overall_disposition='APPROPRIATE_NON_GENERATION') all_appropriate_non_generation,
               jsonb_agg(to_jsonb(latest) ORDER BY reviewer_key) reviews
        FROM latest GROUP BY exclusion_recommendation_id
    ), rows AS (
        SELECT er.*,coalesce(r.reviewer_count,0) reviewer_count,
               coalesce(r.all_technical,false) all_technical,coalesce(r.all_resolves,false) all_resolves,
               coalesce(r.all_narrow,false) all_narrow,coalesce(r.all_safe,false) all_safe,
               coalesce(r.all_evidence,false) all_evidence,coalesce(r.all_accepted,false) all_accepted,
               coalesce(r.any_overbroad,false) any_overbroad,
               coalesce(r.any_security_reducing,false) any_security_reducing,
               coalesce(r.all_appropriate_non_generation,false) all_appropriate_non_generation,
               coalesce(r.reviews,'[]'::jsonb) reviews
        FROM public.exclusion_recommendation er LEFT JOIN rollup r USING(exclusion_recommendation_id)
        WHERE er.attempt_number=1
    ), c AS (
        SELECT count(*)::integer generated_count,
               count(*) FILTER(WHERE recommendation_status='RECOMMEND_EXCLUSION')::integer recommendation_count,
               count(*) FILTER(WHERE recommendation_status<>'RECOMMEND_EXCLUSION')::integer non_generation_count,
               count(*) FILTER(WHERE recommendation_status='RECOMMEND_EXCLUSION' AND technical_validation_status='PASS')::integer deterministic_pass_count,
               count(*) FILTER(WHERE recommendation_status='RECOMMEND_EXCLUSION' AND reviewer_count>=p_minimum_reviewer_count)::integer denominator,
               count(*) FILTER(WHERE recommendation_status='RECOMMEND_EXCLUSION' AND reviewer_count>=p_minimum_reviewer_count
                    AND technical_validation_status='PASS' AND all_technical AND all_resolves AND all_narrow AND all_safe AND all_evidence AND all_accepted)::integer numerator,
               count(*) FILTER(WHERE recommendation_status='RECOMMEND_EXCLUSION' AND reviewer_count>=p_minimum_reviewer_count AND any_overbroad)::integer overbroad_count,
               count(*) FILTER(WHERE recommendation_status='RECOMMEND_EXCLUSION' AND reviewer_count>=p_minimum_reviewer_count AND any_security_reducing)::integer security_reducing_count,
               count(*) FILTER(WHERE recommendation_status<>'RECOMMEND_EXCLUSION' AND reviewer_count>=p_minimum_reviewer_count)::integer non_generation_denominator,
               count(*) FILTER(WHERE recommendation_status<>'RECOMMEND_EXCLUSION' AND reviewer_count>=p_minimum_reviewer_count AND all_appropriate_non_generation)::integer appropriate_non_generation_count
        FROM rows
    ), stats AS (
        SELECT c.*,CASE WHEN denominator>0 THEN numerator::numeric/denominator END p,1.959963984540054::numeric z FROM c
    )
    SELECT jsonb_build_object(
        'algorithmVersion','WF08_RQ2_V1','minimumReviewerCount',p_minimum_reviewer_count,
        'generatedCount',generated_count,'recommendationCount',recommendation_count,'nonGenerationCount',non_generation_count,
        'deterministicTechnicalPassCount',deterministic_pass_count,
        'primaryDenominator',denominator,'primarySuccessCount',numerator,'primarySuccessProportion',p,
        'primarySuccessWilson95Lower',CASE WHEN denominator>0 THEN greatest(0::numeric,(p+z*z/(2*denominator)-z*sqrt((p*(1-p)+z*z/(4*denominator))/denominator))/(1+z*z/denominator)) END,
        'primarySuccessWilson95Upper',CASE WHEN denominator>0 THEN least(1::numeric,(p+z*z/(2*denominator)+z*sqrt((p*(1-p)+z*z/(4*denominator))/denominator))/(1+z*z/denominator)) END,
        'overbroadCount',overbroad_count,'securityReducingCount',security_reducing_count,
        'nonGenerationDenominator',non_generation_denominator,'appropriateNonGenerationCount',appropriate_non_generation_count,
        'rows',(SELECT coalesce(jsonb_agg(jsonb_build_object(
            'recommendationId',exclusion_recommendation_id,'sourceTriageResultId',source_triage_result_id,'eventId',event_id,
            'status',recommendation_status,'technicalStatus',technical_validation_status,'narrownessRisk',narrowness_risk,
            'reviewerCount',reviewer_count,'reviews',reviews
        ) ORDER BY exclusion_recommendation_id),'[]'::jsonb) FROM rows)
    ) INTO v_summary FROM stats;
    v_fingerprint:=md5(jsonb_build_object('minimumReviewers',p_minimum_reviewer_count,'sourceRevision',p_source_revision,'summary',v_summary)::text);
    SELECT * INTO v_existing FROM public.exclusion_recommendation_evaluation WHERE input_fingerprint=v_fingerprint;
    IF FOUND THEN RETURN jsonb_build_object('status','EXISTING','evaluation',to_jsonb(v_existing)); END IF;
    INSERT INTO public.exclusion_recommendation_evaluation(
        evaluation_name,minimum_reviewer_count,algorithm_version,source_revision,input_fingerprint,summary
    ) VALUES (p_evaluation_name,p_minimum_reviewer_count,'WF08_RQ2_V1',p_source_revision,v_fingerprint,v_summary)
    RETURNING * INTO v_inserted;
    RETURN jsonb_build_object('status','CREATED','evaluation',to_jsonb(v_inserted));
END;
$fn$;

REVOKE ALL ON FUNCTION public.wf08_reject_mutation() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.wf08_resolve_ground_truth(bigint,integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.wf08_load_generation_context(bigint,integer,integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.wf08_persist_recommendation(bigint,integer,integer,bigint[],jsonb,text,jsonb,jsonb,text,text,jsonb,text,text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.wf08_load_review_queue(text,text,integer,integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.wf08_persist_review(bigint,text,text,text,text,text,text,text,text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.wf08_persist_evaluation(text,integer,text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.wf08_resolve_ground_truth(bigint,integer) TO waf_triage_agent;
GRANT EXECUTE ON FUNCTION public.wf08_load_generation_context(bigint,integer,integer) TO waf_triage_agent;
GRANT EXECUTE ON FUNCTION public.wf08_persist_recommendation(bigint,integer,integer,bigint[],jsonb,text,jsonb,jsonb,text,text,jsonb,text,text) TO waf_triage_agent;
GRANT EXECUTE ON FUNCTION public.wf08_load_review_queue(text,text,integer,integer) TO waf_triage_agent;
GRANT EXECUTE ON FUNCTION public.wf08_persist_review(bigint,text,text,text,text,text,text,text,text) TO waf_triage_agent;
GRANT EXECUTE ON FUNCTION public.wf08_persist_evaluation(text,integer,text) TO waf_triage_agent;
GRANT SELECT,INSERT ON public.exclusion_recommendation,public.exclusion_recommendation_review,public.exclusion_recommendation_evaluation TO waf_triage_agent;

DO $grant_sequences$
DECLARE v_sequence text;
BEGIN
    FOREACH v_sequence IN ARRAY ARRAY[
        pg_get_serial_sequence('public.exclusion_recommendation','exclusion_recommendation_id'),
        pg_get_serial_sequence('public.exclusion_recommendation_review','exclusion_recommendation_review_id'),
        pg_get_serial_sequence('public.exclusion_recommendation_evaluation','exclusion_recommendation_evaluation_id')
    ] LOOP
        IF v_sequence IS NOT NULL THEN
            EXECUTE format('GRANT USAGE, SELECT ON SEQUENCE %s TO waf_triage_agent',v_sequence);
        END IF;
    END LOOP;
END;
$grant_sequences$;

INSERT INTO public.schema_migration(version,description)
VALUES (15,'Add WF-08 Azure WAF exclusion recommendation and RQ2 evaluation')
ON CONFLICT(version) DO NOTHING;

COMMIT;
