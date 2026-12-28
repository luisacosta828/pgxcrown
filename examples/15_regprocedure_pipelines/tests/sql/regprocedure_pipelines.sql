-- Helper SQL/PLpgSQL functions exercising C built-ins, rules, NULLs, factories, and pipelines
CREATE FUNCTION ex15_inc(x bigint) RETURNS bigint
  LANGUAGE sql IMMUTABLE STRICT AS $$ SELECT x + 1 $$;

CREATE FUNCTION ex15_double(x bigint) RETURNS bigint
  LANGUAGE sql IMMUTABLE STRICT AS $$ SELECT x * 2 $$;

CREATE FUNCTION ex15_maybe_neg(x bigint) RETURNS bigint
  LANGUAGE sql IMMUTABLE STRICT AS $$ SELECT CASE WHEN x < 0 THEN NULL::bigint ELSE x END $$;

CREATE FUNCTION ex15_pick_op(tag text) RETURNS regprocedure
  LANGUAGE plpgsql IMMUTABLE STRICT AS $$
BEGIN
  IF tag = 'double' THEN
    RETURN 'ex15_double(bigint)'::regprocedure;
  END IF;
  RETURN 'ex15_inc(bigint)'::regprocedure;
END $$;

CREATE FUNCTION ex15_tag_source(doc jsonb) RETURNS jsonb
  LANGUAGE sql IMMUTABLE STRICT AS $$ SELECT doc || '{"stage":"tagged"}'::jsonb $$;

CREATE FUNCTION ex15_bump_score(doc jsonb) RETURNS jsonb
  LANGUAGE sql IMMUTABLE STRICT AS $$
    SELECT jsonb_set(doc, '{score}', to_jsonb(COALESCE((doc->>'score')::int, 0) + 10))
  $$;

-- 1. Built-in C function (`abs(bigint)`) and SQL function mapping
SELECT ex15_map_i64(ARRAY[-3, 0, 5]::bigint[], 'abs(bigint)'::regprocedure);
SELECT ex15_map_i64(ARRAY[1, 2, 3]::bigint[], 'ex15_double(bigint)'::regprocedure);

-- 2. `.callOpt` handling SQL NULL cleanly
SELECT ex15_apply_opt(7, 'ex15_maybe_neg(bigint)'::regprocedure);
SELECT ex15_apply_opt(-7, 'ex15_maybe_neg(bigint)'::regprocedure);

-- 3. Higher-order function returning a `regprocedure`
SELECT ex15_select_and_run('double', 21, 'ex15_pick_op(text)'::regprocedure);
SELECT ex15_select_and_run('inc', 21, 'ex15_pick_op(text)'::regprocedure);

-- 4. `PgRegClass` exact-OID reference
CREATE TABLE ex15_events (id int, payload jsonb);
SELECT ex15_rel_oid('ex15_events'::regclass) = 'ex15_events'::regclass::oid::bigint AS oid_match;

-- 5. Table-driven `jsonb` pipeline via Binary SPI + streaming `iterator` SRF
CREATE TABLE ex15_steps (
  step_order int PRIMARY KEY,
  source_rel regclass NOT NULL,
  fn regprocedure NOT NULL
);

INSERT INTO ex15_steps (step_order, source_rel, fn) VALUES
  (1, 'ex15_events'::regclass, 'ex15_tag_source(jsonb)'::regprocedure),
  (2, 'ex15_events'::regclass, 'ex15_bump_score(jsonb)'::regprocedure);

SELECT ex15_run_pipeline(ARRAY[
  '{"id":1,"score":5}'::jsonb,
  '{"id":2,"score":20}'::jsonb
]);

-- Early LIMIT short-circuit on streaming iterator
SELECT ex15_run_pipeline(ARRAY[
  '{"id":1,"score":5}'::jsonb,
  '{"id":2,"score":20}'::jsonb
]) LIMIT 1;

-- 6. Exact OID signature mismatch guard (SQLSTATE 42804)
DO $$
BEGIN
  PERFORM ex15_map_i64(ARRAY[1]::bigint[], 'lower(text)'::regprocedure);
  RAISE EXCEPTION 'Expected datatype_mismatch (42804)';
EXCEPTION WHEN datatype_mismatch THEN
  RAISE NOTICE 'caught_42804=true';
END $$;

DROP TABLE ex15_steps, ex15_events;
DROP FUNCTION ex15_bump_score(jsonb), ex15_tag_source(jsonb), ex15_pick_op(text),
              ex15_maybe_neg(bigint), ex15_double(bigint), ex15_inc(bigint);
