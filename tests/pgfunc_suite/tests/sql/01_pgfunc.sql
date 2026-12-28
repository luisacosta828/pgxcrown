-- PgFunc0..3 and PgRegClass E2E verification suite (PG 14 & PG 18)
-- Output must be 100% deterministic across PostgreSQL versions (no raw OIDs printed).

-- Setup helper SQL, PL/pgSQL, PROCEDURE, AGGREGATE, volatility, NULL, error, and SECURITY DEFINER objects
CREATE FUNCTION pgfunc_sql_zero() RETURNS bigint LANGUAGE sql IMMUTABLE STRICT AS $$
  SELECT 42::bigint;
$$;

CREATE FUNCTION pgfunc_sql_inc(x bigint) RETURNS bigint LANGUAGE sql IMMUTABLE STRICT AS $$
  SELECT x + 1;
$$;

CREATE FUNCTION pgfunc_sql_square(x bigint) RETURNS bigint LANGUAGE sql IMMUTABLE STRICT AS $$
  SELECT x * x;
$$;

CREATE FUNCTION pgfunc_plpgsql_clamp(x bigint, lo bigint, hi bigint) RETURNS bigint
LANGUAGE plpgsql IMMUTABLE STRICT AS $$
BEGIN
  IF x < lo THEN
    RETURN lo;
  ELSIF x > hi THEN
    RETURN hi;
  ELSE
    RETURN x;
  END IF;
END;
$$;

CREATE FUNCTION pgfunc_imm_fn(x bigint) RETURNS bigint LANGUAGE sql IMMUTABLE STRICT AS $$
  SELECT x + 10;
$$;

CREATE FUNCTION pgfunc_stable_fn(x bigint) RETURNS bigint LANGUAGE sql STABLE STRICT AS $$
  SELECT x + 20;
$$;

CREATE FUNCTION pgfunc_vol_fn(x bigint) RETURNS bigint LANGUAGE sql VOLATILE STRICT AS $$
  SELECT x + 30;
$$;

CREATE FUNCTION pgfunc_non_strict_opt(x bigint) RETURNS bigint LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE WHEN x = 0 THEN NULL::bigint ELSE x * 3 END;
$$;

CREATE FUNCTION pgfunc_factory(kind text) RETURNS regprocedure LANGUAGE sql STABLE STRICT AS $$
  SELECT CASE kind
    WHEN 'inc' THEN 'pgfunc_sql_inc(bigint)'::regprocedure
    WHEN 'double' THEN 'pgfunc_nim_double(bigint)'::regprocedure
    ELSE 'pgfunc_sql_square(bigint)'::regprocedure
  END;
$$;

CREATE FUNCTION pgfunc_swap_pair(p pgfunc_pair) RETURNS pgfunc_pair LANGUAGE sql IMMUTABLE STRICT AS $$
  SELECT ROW(p.b + 1, p.a - 1)::pgfunc_pair;
$$;

CREATE FUNCTION pgfunc_enrich_json(doc jsonb) RETURNS jsonb LANGUAGE sql IMMUTABLE STRICT AS $$
  SELECT doc || jsonb_build_object('ok', true, 'n', COALESCE((doc->>'n')::int, 0) + 1);
$$;

CREATE FUNCTION pgfunc_raise_custom(x bigint) RETURNS bigint LANGUAGE plpgsql VOLATILE STRICT AS $$
BEGIN
  RAISE EXCEPTION 'custom boom %', x USING ERRCODE = 'P0001';
END;
$$;

CREATE PROCEDURE pgfunc_test_proc(x bigint) LANGUAGE plpgsql AS $$
BEGIN
  PERFORM x;
END;
$$;

CREATE FUNCTION pgfunc_test_agg_sfunc(s bigint, v bigint) RETURNS bigint LANGUAGE sql IMMUTABLE STRICT AS $$
  SELECT s + v;
$$;

CREATE AGGREGATE pgfunc_test_agg(bigint) (
  SFUNC = pgfunc_test_agg_sfunc,
  STYPE = bigint,
  INITCOND = '0'
);

CREATE TABLE pgfunc_steps (
  id int PRIMARY KEY,
  fn regprocedure NOT NULL,
  tbl regclass NOT NULL
);

INSERT INTO pgfunc_steps (id, fn, tbl) VALUES
  (1, 'pgfunc_sql_inc(bigint)'::regprocedure, 'pgfunc_steps'::regclass),
  (2, 'pgfunc_nim_double(bigint)'::regprocedure, 'pgfunc_steps'::regclass),
  (3, 'pgfunc_sql_square(bigint)'::regprocedure, 'pgfunc_steps'::regclass);

-- Restricted table + SECURITY DEFINER + unprivileged role for ACL tests
CREATE ROLE pgfunc_caller NOLOGIN;
CREATE TABLE pgfunc_secret_data (val text NOT NULL);
INSERT INTO pgfunc_secret_data VALUES ('top-secret');
REVOKE ALL ON pgfunc_secret_data FROM PUBLIC;

CREATE FUNCTION pgfunc_secdef_reader() RETURNS text
LANGUAGE sql SECURITY DEFINER STABLE AS $$
  SELECT val FROM pgfunc_secret_data LIMIT 1;
$$;
GRANT EXECUTE ON FUNCTION pgfunc_secdef_reader() TO pgfunc_caller;

CREATE FUNCTION pgfunc_secret_fn(x bigint) RETURNS bigint LANGUAGE sql IMMUTABLE STRICT AS $$
  SELECT x * 7;
$$;
REVOKE ALL ON FUNCTION pgfunc_secret_fn(bigint) FROM PUBLIC;

-- Grant extension UDFs needed by pgfunc_caller
GRANT EXECUTE ON FUNCTION pgfunc_call1(regprocedure, bigint) TO pgfunc_caller;
GRANT EXECUTE ON FUNCTION pgfunc_call1_secdef(regprocedure) TO pgfunc_caller;

-- 1. PgFunc0..3 calling C built-ins (abs, lower collation), SQL, PL/pgSQL, Nim UDFs
SELECT pgfunc_call0('pgfunc_sql_zero()'::regprocedure) AS c0_sql;
SELECT pgfunc_call1('abs(bigint)'::regprocedure, -99) AS c1_c_abs;
SELECT pgfunc_call1_text('lower(text)'::regprocedure, 'HeLLo WoRLd') AS c1_c_lower;
SELECT pgfunc_call1('pgfunc_sql_inc(bigint)'::regprocedure, 41) AS c1_sql;
SELECT pgfunc_call1('pgfunc_nim_double(bigint)'::regprocedure, 21) AS c1_nim;
SELECT pgfunc_call2('pgfunc_nim_add(bigint,bigint)'::regprocedure, 17, 25) AS c2_nim;
SELECT pgfunc_call3('pgfunc_plpgsql_clamp(bigint,bigint,bigint)'::regprocedure, 50, 0, 10) AS c3_clamp_hi;
SELECT pgfunc_call3('pgfunc_plpgsql_clamp(bigint,bigint,bigint)'::regprocedure, -5, 0, 10) AS c3_clamp_lo;
SELECT pgfunc_call3('pgfunc_plpgsql_clamp(bigint,bigint,bigint)'::regprocedure, 7, 0, 10) AS c3_clamp_mid;

-- SECURITY DEFINER under unprivileged role
BEGIN;
SET LOCAL ROLE pgfunc_caller;
SELECT pgfunc_call1_secdef('pgfunc_secdef_reader()'::regprocedure) AS c0_secdef;
ROLLBACK;

-- 2. Higher-order PgFunc returning PgFunc + UDF returning PgFunc1 (RETURNS regprocedure)
SELECT pgfunc_apply_factory('pgfunc_factory(text)'::regprocedure, 'inc', 10) AS ho_inc;
SELECT pgfunc_apply_factory('pgfunc_factory(text)'::regprocedure, 'double', 10) AS ho_double;
SELECT pgfunc_apply_factory('pgfunc_factory(text)'::regprocedure, 'square', 10) AS ho_square;
SELECT pgfunc_identity('pgfunc_sql_inc(bigint)'::regprocedure) = 'pgfunc_sql_inc(bigint)'::regprocedure AS echo_fn_eq;

-- 3. PgRegClass exact OID match + UDF returning PgRegClass
SELECT pgfunc_regclass_eq('pgfunc_steps'::regclass, 'pgfunc_steps'::regclass) AS rc_same;
SELECT pgfunc_regclass_eq('pgfunc_steps'::regclass, 'pgfunc_secret_data'::regclass) AS rc_diff;
SELECT pgfunc_regclass_echo('pgfunc_steps'::regclass) = 'pgfunc_steps'::regclass AS rc_echo_eq;

-- 4. Option[PgFunc1[...]] and seq[PgFunc1[...]] pipeline
SELECT pgfunc_opt_call(NULL, 5) AS opt_null;
SELECT pgfunc_opt_call('pgfunc_sql_inc(bigint)'::regprocedure, 5) AS opt_some;
SELECT pgfunc_opt_echo(NULL) IS NULL AS opt_echo_null;
SELECT pgfunc_opt_echo('pgfunc_sql_inc(bigint)'::regprocedure) = 'pgfunc_sql_inc(bigint)'::regprocedure AS opt_echo_some;
SELECT pgfunc_pipeline(ARRAY[
  'pgfunc_sql_inc(bigint)'::regprocedure,
  'pgfunc_nim_double(bigint)'::regprocedure,
  'pgfunc_sql_square(bigint)'::regprocedure
], 3) AS pipeline_64;

-- 5. SPI fetch[PgFuncStep] decoding regprocedure & regclass columns from a real table
SELECT pgfunc_spi_run_steps('pgfunc_steps'::regclass, 3) AS spi_steps;

-- 6. Streaming iterator SRF holding PgFunc1 across multiple yields + early LIMIT 1 cleanup
SELECT array_agg(v ORDER BY v) AS srf_all
FROM pgfunc_stream_apply('pgfunc_nim_double(bigint)'::regprocedure, 5) AS v;

SELECT v AS srf_limit1
FROM pgfunc_stream_apply('pgfunc_nim_double(bigint)'::regprocedure, 1000) AS v
LIMIT 1;

-- 7. Composite object and JsonNode (jsonb) passed through PgFunc1
SELECT (p).a AS pair_a, (p).b AS pair_b
FROM (SELECT pgfunc_call_pair('pgfunc_swap_pair(pgfunc_pair)'::regprocedure, ROW(10, 20)::pgfunc_pair) AS p) AS t;

SELECT pgfunc_call_json('pgfunc_enrich_json(jsonb)'::regprocedure, '{"n": 41, "k": "v"}'::jsonb) AS json_res;

-- 8. .call vs .callOpt on SQL NULL return + Option[R] return type
SELECT pgfunc_call_null_behavior('pgfunc_non_strict_opt(bigint)'::regprocedure, 0) AS null_case;
SELECT pgfunc_call_null_behavior('pgfunc_non_strict_opt(bigint)'::regprocedure, 5) AS nonnull_case;
SELECT pgfunc_call_opt_ret('pgfunc_non_strict_opt(bigint)'::regprocedure, 0) AS opt_ret_none;
SELECT pgfunc_call_opt_ret('pgfunc_non_strict_opt(bigint)'::regprocedure, 7) AS opt_ret_some;

-- 9. Introspection (.oid, .name, .volatility, .isStrict, .isValid)
SELECT pgfunc_introspect('pgfunc_sql_inc(bigint)'::regprocedure, 'pgfunc_sql_inc(bigint)'::regprocedure) AS intro_imm_strict;
SELECT pgfunc_introspect('pgfunc_non_strict_opt(bigint)'::regprocedure, 'pgfunc_non_strict_opt(bigint)'::regprocedure) AS intro_imm_nonstrict;
SELECT pgfunc_introspect('pgfunc_stable_fn(bigint)'::regprocedure, 'pgfunc_stable_fn(bigint)'::regprocedure) AS intro_stable;
SELECT pgfunc_introspect('pgfunc_vol_fn(bigint)'::regprocedure, 'pgfunc_vol_fn(bigint)'::regprocedure) AS intro_vol;

-- 10. Volatility hierarchy allowed calls
SELECT pgfunc_call1_imm('pgfunc_imm_fn(bigint)'::regprocedure, 5) AS vol_imm_on_imm;
SELECT pgfunc_call1_stable('pgfunc_imm_fn(bigint)'::regprocedure, 5) AS vol_imm_on_stable;
SELECT pgfunc_call1_stable('pgfunc_stable_fn(bigint)'::regprocedure, 5) AS vol_stable_on_stable;

-- 11. Error SQLSTATE checks (42804, 42883, 42809, 0A000, 42501, P0001 + finally)
DO $$
DECLARE
  st text;
  proc_oid regprocedure;
  agg_oid regprocedure;
BEGIN
  -- 11a. Exact OID mismatch (42804): abs(integer) passed where bigint->bigint expected
  BEGIN
    PERFORM pgfunc_call1('abs(integer)'::regprocedure, 1);
    RAISE EXCEPTION 'expected 42804';
  EXCEPTION WHEN datatype_mismatch THEN
    st := SQLSTATE;
  END;
  IF st <> '42804' THEN RAISE EXCEPTION 'mismatch got %', st; END IF;

  -- 11b. Missing OID (42883)
  BEGIN
    PERFORM pgfunc_call1(9999999::oid::regprocedure, 1);
    RAISE EXCEPTION 'expected 42883';
  EXCEPTION WHEN undefined_function THEN
    st := SQLSTATE;
  END;
  IF st <> '42883' THEN RAISE EXCEPTION 'missing got %', st; END IF;

  -- 11c. PROCEDURE (42809)
  SELECT p.oid::regprocedure INTO proc_oid
  FROM pg_proc p
  WHERE p.proname = 'pgfunc_test_proc'
  LIMIT 1;
  BEGIN
    PERFORM pgfunc_call1(proc_oid, 1);
    RAISE EXCEPTION 'expected 42809 for procedure';
  EXCEPTION WHEN wrong_object_type THEN
    st := SQLSTATE;
  END;
  IF st <> '42809' THEN RAISE EXCEPTION 'procedure got %', st; END IF;

  -- 11d. AGGREGATE (42809)
  SELECT p.oid::regprocedure INTO agg_oid
  FROM pg_proc p
  WHERE p.proname = 'pgfunc_test_agg'
  LIMIT 1;
  BEGIN
    PERFORM pgfunc_call1(agg_oid, 1);
    RAISE EXCEPTION 'expected 42809 for aggregate';
  EXCEPTION WHEN wrong_object_type THEN
    st := SQLSTATE;
  END;
  IF st <> '42809' THEN RAISE EXCEPTION 'aggregate got %', st; END IF;

  -- 11e. SRF (0A000)
  BEGIN
    PERFORM pgfunc_call2('generate_series(bigint,bigint)'::regprocedure, 1, 3);
    RAISE EXCEPTION 'expected 0A000 for SRF';
  EXCEPTION WHEN feature_not_supported THEN
    st := SQLSTATE;
  END;
  IF st <> '0A000' THEN RAISE EXCEPTION 'SRF got %', st; END IF;

  -- 11f. Volatility violations (0A000)
  BEGIN
    PERFORM pgfunc_call1_imm('pgfunc_stable_fn(bigint)'::regprocedure, 1);
    RAISE EXCEPTION 'expected 0A000 for stable in immutable';
  EXCEPTION WHEN feature_not_supported THEN
    st := SQLSTATE;
  END;
  IF st <> '0A000' THEN RAISE EXCEPTION 'vol s->i got %', st; END IF;

  BEGIN
    PERFORM pgfunc_call1_imm('pgfunc_vol_fn(bigint)'::regprocedure, 1);
    RAISE EXCEPTION 'expected 0A000 for volatile in immutable';
  EXCEPTION WHEN feature_not_supported THEN
    st := SQLSTATE;
  END;
  IF st <> '0A000' THEN RAISE EXCEPTION 'vol v->i got %', st; END IF;

  BEGIN
    PERFORM pgfunc_call1_stable('pgfunc_vol_fn(bigint)'::regprocedure, 1);
    RAISE EXCEPTION 'expected 0A000 for volatile in stable';
  EXCEPTION WHEN feature_not_supported THEN
    st := SQLSTATE;
  END;
  IF st <> '0A000' THEN RAISE EXCEPTION 'vol v->s got %', st; END IF;

  RAISE NOTICE 'ALL_CATALOG_AND_VOL_SQLSTATES_OK';
END $$;

-- 11g. REVOKE EXECUTE as unprivileged role (42501 — tests pg_proc_aclcheck on PG 14 & object_aclcheck on PG 18)
BEGIN;
SET LOCAL ROLE pgfunc_caller;
DO $$
DECLARE
  st text;
BEGIN
  BEGIN
    PERFORM pgfunc_call1('pgfunc_secret_fn(bigint)'::regprocedure, 1);
    RAISE EXCEPTION 'expected 42501';
  EXCEPTION WHEN insufficient_privilege THEN
    st := SQLSTATE;
  END;
  IF st <> '42501' THEN RAISE EXCEPTION 'acl got %', st; END IF;
  RAISE NOTICE 'ACL_42501_OK';
END $$;
ROLLBACK;

-- 11h. PG_TRY catching P0001 while preserving SQLSTATE and running Nim finally: cleanup
SELECT pgfunc_reset_finally() AS fin_reset;
SELECT pgfunc_call_finally_catch('pgfunc_raise_custom(bigint)'::regprocedure, 7) AS catch_msg;
SELECT pgfunc_finally_count() AS fin_after_catch;

DO $$
DECLARE
  st text;
BEGIN
  BEGIN
    PERFORM pgfunc_call_finally_rethrow('pgfunc_raise_custom(bigint)'::regprocedure, 9);
    RAISE EXCEPTION 'expected P0001';
  EXCEPTION WHEN raise_exception THEN
    st := SQLSTATE;
  END;
  IF st <> 'P0001' THEN RAISE EXCEPTION 'rethrow got %', st; END IF;
  RAISE NOTICE 'RETHROW_P0001_OK';
END $$;
SELECT pgfunc_finally_count() AS fin_after_rethrow;

-- Cleanup role (table/functions drop automatically with schema or stay clean)
REVOKE EXECUTE ON FUNCTION pgfunc_call1(regprocedure, bigint) FROM pgfunc_caller;
REVOKE EXECUTE ON FUNCTION pgfunc_call1_secdef(regprocedure) FROM pgfunc_caller;
DROP FUNCTION pgfunc_secret_fn(bigint);
DROP FUNCTION pgfunc_secdef_reader();
DROP TABLE pgfunc_secret_data;
DROP ROLE pgfunc_caller;
