BEGIN;

-- Freeze the RQ2 evaluation cohort to one explicitly selected WF-08 source revision.
-- Development and smoke-test recommendations remain immutable but cannot enter
-- a later thesis evaluation snapshot unless they share the selected revision.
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
        WHERE er.attempt_number=1 AND er.source_revision=p_source_revision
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

REVOKE ALL ON FUNCTION public.wf08_persist_evaluation(text,integer,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.wf08_persist_evaluation(text,integer,text) TO waf_triage_agent;

INSERT INTO public.schema_migration(version,description)
VALUES (16,'Restrict WF-08 RQ2 evaluation to the selected source revision')
ON CONFLICT(version) DO NOTHING;

COMMIT;
