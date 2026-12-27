CREATE TABLE ex14_empty (v bigint, f double precision, lbl text);

-- 1. Empty group behavior
SELECT ex14_sum(v) FROM ex14_empty;
SELECT ex14_avg(f) FROM ex14_empty;
SELECT ex14_min_pos(f) FROM ex14_empty;
SELECT ex14_topk(lbl, 2) FROM ex14_empty;

-- 2. Basic data, NULL skipping, and GROUP BY
CREATE TABLE ex14_metrics (grp text, v bigint, f double precision, lbl text);
INSERT INTO ex14_metrics VALUES
  ('a', 10, -5.0, 'alpha'),
  ('a', NULL, NULL, NULL),
  ('a', 20, 4.0, 'gamma'),
  ('a', 30, 8.0, 'beta'),
  ('b', 5, -1.0, 'one'),
  ('b', 15, -2.0, 'two');

SELECT grp, ex14_sum(v), ex14_avg(f), ex14_min_pos(f), ex14_topk(lbl, 2)
FROM ex14_metrics
GROUP BY grp
ORDER BY grp;

-- 3. Early LIMIT termination (exercises MemoryContextCallback ARC cleanup)
SELECT grp, ex14_topk(lbl, 2)
FROM ex14_metrics
GROUP BY grp
ORDER BY grp
LIMIT 1;

-- 4. Forced parallel aggregation (verified identically across PG 14 and PG 18)
CREATE TABLE ex14_big AS
SELECT
  g::bigint AS v,
  g::double precision AS f,
  'item_' || lpad((g % 100)::text, 3, '0') AS lbl
FROM generate_series(1, 100000) AS g;

ANALYZE ex14_big;

DO $$
DECLARE
  serial_sum bigint;
  parallel_sum bigint;
  serial_avg double precision;
  parallel_avg double precision;
  serial_topk text;
  parallel_topk text;
  plan_text text;
  line text;
BEGIN
  -- Serial baseline
  PERFORM set_config('max_parallel_workers_per_gather', '0', true);
  SELECT ex14_sum(v), ex14_avg(f), ex14_topk(lbl, 3)
    INTO serial_sum, serial_avg, serial_topk
    FROM ex14_big;

  -- Force parallel aggregation
  PERFORM set_config('max_parallel_workers_per_gather', '2', true);
  PERFORM set_config('min_parallel_table_scan_size', '0', true);
  PERFORM set_config('parallel_setup_cost', '0', true);
  PERFORM set_config('parallel_tuple_cost', '0', true);

  plan_text := '';
  FOR line IN EXPLAIN (COSTS OFF) SELECT ex14_sum(v), ex14_avg(f), ex14_topk(lbl, 3) FROM ex14_big LOOP
    plan_text := plan_text || line || E'\n';
  END LOOP;

  IF position('Partial Aggregate' IN plan_text) = 0 OR position('Finalize Aggregate' IN plan_text) = 0 THEN
    RAISE EXCEPTION 'Expected parallel aggregate plan, got: %', plan_text;
  END IF;

  SELECT ex14_sum(v), ex14_avg(f), ex14_topk(lbl, 3)
    INTO parallel_sum, parallel_avg, parallel_topk
    FROM ex14_big;

  IF serial_sum <> parallel_sum OR serial_avg <> parallel_avg OR serial_topk <> parallel_topk THEN
    RAISE EXCEPTION 'Parallel mismatch: serial=(%, %, %) parallel=(%, %, %)',
      serial_sum, serial_avg, serial_topk, parallel_sum, parallel_avg, parallel_topk;
  END IF;

  RAISE NOTICE 'parallel_ok=true sum=% avg=% topk=%', parallel_sum, parallel_avg, parallel_topk;
END $$;

DROP TABLE ex14_big, ex14_metrics, ex14_empty;
