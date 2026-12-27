-- Custom Aggregates v1 E2E verification suite (PG 14 & PG 18)

-- 1a. distinct Scalar: MySum
SELECT my_sum(x::bigint) AS my_sum_15 FROM generate_series(1, 5) AS x;
SELECT my_sum(x::bigint) AS my_sum_empty FROM (SELECT 1::bigint AS x WHERE false) AS t;
SELECT my_sum(v) AS my_sum_nulls FROM (VALUES (10::bigint), (NULL::bigint), (20::bigint)) AS t(v);

-- 1b. distinct string varlena state
SELECT coalesce(join_text(v), '<NULL>') AS join_empty FROM (SELECT ''::text AS v WHERE false) AS t;
SELECT join_text(v) AS join_vals FROM (VALUES ('a'), (NULL), ('b'), ('c')) AS t(v);

-- 2. object POD: RunningAvg (auto POD serialize/deserialize, empty -> NULL, GROUP BY)
SELECT running_avg(v) IS NULL AS avg_empty_is_null FROM (SELECT 1.0::float8 AS v WHERE false) AS t;
SELECT running_avg(x::float8) AS avg_3 FROM generate_series(1, 5) AS x;
SELECT g, running_avg(v) AS avg_v
FROM (VALUES ('a', 10.0::float8), ('a', 20.0::float8), ('b', 5.0::float8), ('b', 15.0::float8), ('b', 25.0::float8)) AS t(g, v)
GROUP BY g
ORDER BY g;

-- 3. object with custom init + onEmpty (empty table returns non-NULL default -1)
SELECT bounded_sum(x::bigint) AS bsum_empty FROM (SELECT 1::bigint AS x WHERE false) AS t;
SELECT bounded_sum(x::bigint) AS bsum_115 FROM generate_series(1, 5) AS x;

-- 4. object with ARC fields: TopK (seq[string], Option[string], multi-arg, GROUP BY, LIMIT 1, ERROR abort)
SELECT top_k(v, 2) IS NULL AS topk_empty_is_null FROM (SELECT 'x'::text AS v WHERE false) AS t;
SELECT g, top_k(lbl, 2) AS tk
FROM (VALUES
  ('a', 'alpha'), ('a', 'delta'), ('a', 'beta'), ('a', 'charlie'),
  ('b', 'z1'), ('b', 'z3'), ('b', 'z2')
) AS t(g, lbl)
GROUP BY g
ORDER BY g;

-- LIMIT 1 early exit across multiple groups (verifies cleanup callback handles early shutdown)
SELECT count(*) AS early_limit_cnt FROM (
  SELECT g, top_k('item_' || lpad(i::text, 4, '0'), 3) AS tk
  FROM generate_series(1, 20) AS g, generate_series(1, 50) AS i
  GROUP BY g
  LIMIT 1
) AS s;

-- Forced ERROR abort mid-aggregate (verifies safe MemoryContextCallback cleanup and backend recovery)
DO $$
BEGIN
  PERFORM top_k(agg_fail_on_sentinel(i), 3) FROM generate_series(1, 100) AS i;
  RAISE EXCEPTION 'expected forced abort error';
EXCEPTION WHEN OTHERS THEN
  IF SQLERRM NOT LIKE '%forced abort during aggregate%' THEN
    RAISE;
  END IF;
END $$;

SELECT top_k('ok_' || i::text, 2) AS recovered_topk FROM generate_series(1, 5) AS i;

-- 5. object with finalfuncModify = "read_write" returning Option[seq[string]]
SELECT unique_tags(v) IS NULL AS utags_empty_is_null FROM (SELECT 'x'::text AS v WHERE false) AS t;
SELECT unique_tags(v) AS utags_sorted FROM (VALUES ('zeta'), ('alpha'), ('zeta'), ('mid')) AS t(v);

-- 6. 0-arg aggregate (*)
SELECT row_counter(*) AS rc_empty FROM (SELECT 1 WHERE false) AS t;
SELECT row_counter(*) AS rc_7 FROM generate_series(1, 7) AS t;

-- 7. Overloaded aggregates (same SQL name, different input types)
SELECT agg_total(x::bigint) AS agg_tot_i64 FROM generate_series(1, 4) AS x;
SELECT agg_total(x::float8) AS agg_tot_f64 FROM (VALUES (1.5::float8), (2.25::float8)) AS t(x);

-- 8. Direct SQL call to internal __pgx_agg_*_sfunc raises 0A000 (and internal-arg sfunc is rejected)
DO $$
DECLARE
  sfunc_name text;
  caught_state text := '';
BEGIN
  -- 8a. distinct-scalar internal sfunc (STYPE = bigint) must raise 0A000 for both NULL and non-NULL args
  SELECT p.proname INTO sfunc_name
  FROM pg_proc p
  WHERE p.proname LIKE '__pgx_agg_%_sfunc'
    AND p.proname LIKE '%my_sum%'
  LIMIT 1;
  IF sfunc_name IS NULL THEN
    RAISE EXCEPTION 'could not find internal sfunc for my_sum';
  END IF;
  BEGIN
    EXECUTE format('SELECT %I(NULL::bigint, NULL::bigint)', sfunc_name);
    RAISE EXCEPTION 'expected 0A000 error calling my_sum sfunc with NULLs';
  EXCEPTION WHEN feature_not_supported THEN
    caught_state := SQLSTATE;
  END;
  IF caught_state <> '0A000' THEN
    RAISE EXCEPTION 'unexpected SQLSTATE for my_sum sfunc (NULLs): %', caught_state;
  END IF;

  caught_state := '';
  BEGIN
    EXECUTE format('SELECT %I(0::bigint, 5::bigint)', sfunc_name);
    RAISE EXCEPTION 'expected 0A000 error calling my_sum sfunc directly';
  EXCEPTION WHEN feature_not_supported THEN
    caught_state := SQLSTATE;
  END;
  IF caught_state <> '0A000' THEN
    RAISE EXCEPTION 'unexpected SQLSTATE for my_sum sfunc: %', caught_state;
  END IF;

  -- 8b. object internal sfunc (STYPE = internal) cannot be called directly from SQL (cannot cast to internal)
  sfunc_name := NULL;
  caught_state := '';
  SELECT p.proname INTO sfunc_name
  FROM pg_proc p
  WHERE p.proname LIKE '__pgx_agg_%_sfunc'
    AND p.proname LIKE '%running_avg%'
  LIMIT 1;
  IF sfunc_name IS NULL THEN
    RAISE EXCEPTION 'could not find internal sfunc for running_avg';
  END IF;
  BEGIN
    EXECUTE format('SELECT %I(NULL::internal, 1.0::float8)', sfunc_name);
    RAISE EXCEPTION 'expected cannot_coerce error calling running_avg internal sfunc directly';
  EXCEPTION WHEN cannot_coerce THEN
    caught_state := SQLSTATE;
  END;
  IF caught_state <> '42846' THEN
    RAISE EXCEPTION 'unexpected SQLSTATE for running_avg sfunc: %', caught_state;
  END IF;

  RAISE NOTICE 'direct_sfunc_0a000_verified=true';
END $$;

-- 9. Forced parallel aggregation verification (plan check + serial == parallel equality)
-- Note: regular table required because PostgreSQL does not parallelize scans on TEMP tables.
CREATE TABLE agg_par_data AS
SELECT i::bigint AS b, (i % 100)::float8 AS f, 'lbl_' || lpad((i % 200)::text, 4, '0') AS lbl
FROM generate_series(1, 100000) AS i;
ANALYZE agg_par_data;

DO $$
DECLARE
  plan_line text;
  has_partial boolean := false;
  has_finalize boolean := false;
  s_sum bigint;
  p_sum bigint;
  s_avg float8;
  p_avg float8;
  s_tk text;
  p_tk text;
BEGIN
  -- Serial baseline
  PERFORM set_config('max_parallel_workers_per_gather', '0', true);
  SELECT my_sum(b), running_avg(f), top_k(lbl, 3) INTO s_sum, s_avg, s_tk FROM agg_par_data;

  -- Force parallel aggregation
  PERFORM set_config('max_parallel_workers_per_gather', '2', true);
  PERFORM set_config('parallel_setup_cost', '0', true);
  PERFORM set_config('parallel_tuple_cost', '0', true);
  PERFORM set_config('min_parallel_table_scan_size', '0', true);
  PERFORM set_config('enable_parallel_append', 'on', true);

  FOR plan_line IN EXPLAIN (COSTS OFF) SELECT my_sum(b), running_avg(f), top_k(lbl, 3) FROM agg_par_data LOOP
    IF plan_line LIKE '%Partial Aggregate%' THEN
      has_partial := true;
    END IF;
    IF plan_line LIKE '%Finalize Aggregate%' THEN
      has_finalize := true;
    END IF;
  END LOOP;

  IF NOT (has_partial AND has_finalize) THEN
    RAISE EXCEPTION 'expected Partial Aggregate and Finalize Aggregate in parallel plan';
  END IF;

  SELECT my_sum(b), running_avg(f), top_k(lbl, 3) INTO p_sum, p_avg, p_tk FROM agg_par_data;

  IF s_sum IS DISTINCT FROM p_sum THEN
    RAISE EXCEPTION 'my_sum mismatch: serial=% parallel=%', s_sum, p_sum;
  END IF;
  IF abs(s_avg - p_avg) > 1e-9 THEN
    RAISE EXCEPTION 'running_avg mismatch: serial=% parallel=%', s_avg, p_avg;
  END IF;
  IF s_tk IS DISTINCT FROM p_tk THEN
    RAISE EXCEPTION 'top_k mismatch: serial=% parallel=%', s_tk, p_tk;
  END IF;

  RAISE NOTICE 'parallel_agg_verified=true sum=% avg=% topk=%', p_sum, p_avg, p_tk;
END $$;

DROP TABLE agg_par_data;
