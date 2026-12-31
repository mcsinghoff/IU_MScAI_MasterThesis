WITH input AS (
  SELECT $1::bigint AS event_id, $2::bigint AS experiment_run_id
),
ev AS (
  SELECT e.* FROM waf_event e JOIN input i ON e.event_id = i.event_id
),
run AS (
  SELECT r.* FROM experiment_run r JOIN input i ON r.experiment_run_id = i.experiment_run_id
),
dup AS (
  SELECT tr.triage_result_id
  FROM triage_result tr
  JOIN input i ON tr.experiment_run_id = i.experiment_run_id AND tr.event_id = i.event_id
  WHERE tr.attempt_number = 1
)
SELECT
  i.event_id,
  i.experiment_run_id,
  (SELECT COUNT(*) FROM ev)  AS event_found,
  (SELECT COUNT(*) FROM run) AS run_found,
  (SELECT to_jsonb(ev.*)  FROM ev)  AS event_row,
  (SELECT to_jsonb(run.*) FROM run) AS run_row,
  (SELECT dup.triage_result_id FROM dup) AS existing_triage_result_id
FROM input i;
