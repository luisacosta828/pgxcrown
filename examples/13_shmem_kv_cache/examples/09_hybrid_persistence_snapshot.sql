-- =============================================================================
-- Example 09: Hybrid Cache + PostgreSQL WAL Persistence (SQL Snapshot & Write-Through)
-- =============================================================================
-- Demonstrates how to combine shared-memory speed with PostgreSQL durability:
--   1. Write-through durability: `kv_set_durable` writes both to a WAL-logged
--      PostgreSQL table and to shared memory. On transaction ROLLBACK, the durable
--      table stays clean while successful COMMITs persist across server restarts.
--   2. Point-in-time SQL Snapshot & Restore: `kv_snapshot_save()` captures live keys
--      (preserving remaining TTL via `kv_pttl`) and leaderboards (`lb:persist`),
--      and `kv_snapshot_restore()` warms shared memory cleanly after restart,
--      skipping keys whose expiration timestamp has already elapsed.

SELECT kv_flushall();

CREATE TABLE IF NOT EXISTS public.demo_kv_store (
  k          text PRIMARY KEY,
  v          text NOT NULL,
  expires_at timestamptz
);

CREATE TABLE IF NOT EXISTS public.demo_kv_zset_store (
  zkey   text NOT NULL,
  member text NOT NULL,
  score  float8 NOT NULL,
  PRIMARY KEY (zkey, member)
);

TRUNCATE public.demo_kv_store, public.demo_kv_zset_store;

CREATE OR REPLACE FUNCTION public.kv_set_durable(
  p_key    text,
  p_val    text,
  p_ttl_ms bigint DEFAULT 0
)
RETURNS boolean
LANGUAGE plpgsql
AS $$
DECLARE
  v_exp timestamptz := NULL;
BEGIN
  IF p_ttl_ms > 0 THEN
    v_exp := clock_timestamp() + (p_ttl_ms || ' milliseconds')::interval;
  END IF;

  INSERT INTO public.demo_kv_store (k, v, expires_at)
  VALUES (p_key, p_val, v_exp)
  ON CONFLICT (k) DO UPDATE
    SET v = EXCLUDED.v,
        expires_at = EXCLUDED.expires_at;

  RETURN kv_set(p_key, p_val, p_ttl_ms);
END;
$$;

CREATE OR REPLACE FUNCTION public.kv_snapshot_save()
RETURNS integer
LANGUAGE plpgsql
AS $$
DECLARE
  v_key     text;
  v_val     text;
  v_pttl    bigint;
  v_exp     timestamptz;
  v_saved   int := 0;
  zrec      record;
BEGIN
  DELETE FROM public.demo_kv_store;
  DELETE FROM public.demo_kv_zset_store;

  FOR v_key IN SELECT k FROM kv_keys('*') AS t(k) LOOP
    v_pttl := kv_pttl(v_key);
    -- Skip already-expired keys (-2)
    IF v_pttl = -2 THEN
      CONTINUE;
    END IF;
    v_val := kv_get(v_key);
    IF v_val IS NULL THEN
      CONTINUE;
    END IF;
    IF v_pttl > 0 THEN
      v_exp := clock_timestamp() + (v_pttl || ' milliseconds')::interval;
    ELSE
      v_exp := NULL;
    END IF;

    INSERT INTO public.demo_kv_store (k, v, expires_at)
    VALUES (v_key, v_val, v_exp)
    ON CONFLICT (k) DO UPDATE
      SET v = EXCLUDED.v,
          expires_at = EXCLUDED.expires_at;
    v_saved := v_saved + 1;
  END LOOP;

  FOR zrec IN SELECT member, score FROM kv_zrange('lb:persist', 0, -1) LOOP
    INSERT INTO public.demo_kv_zset_store (zkey, member, score)
    VALUES ('lb:persist', zrec.member, zrec.score)
    ON CONFLICT (zkey, member) DO UPDATE
      SET score = EXCLUDED.score;
    v_saved := v_saved + 1;
  END LOOP;

  RETURN v_saved;
END;
$$;

CREATE OR REPLACE FUNCTION public.kv_snapshot_restore()
RETURNS integer
LANGUAGE plpgsql
AS $$
DECLARE
  rec        record;
  v_rem_ms   bigint;
  v_restored int := 0;
BEGIN
  FOR rec IN SELECT k, v, expires_at FROM public.demo_kv_store LOOP
    IF rec.expires_at IS NULL THEN
      PERFORM kv_set(rec.k, rec.v, 0);
      v_restored := v_restored + 1;
    ELSIF rec.expires_at > clock_timestamp() THEN
      v_rem_ms := GREATEST(1, FLOOR(EXTRACT(EPOCH FROM (rec.expires_at - clock_timestamp())) * 1000))::bigint;
      PERFORM kv_set(rec.k, rec.v, v_rem_ms);
      v_restored := v_restored + 1;
    END IF;
  END LOOP;

  FOR rec IN SELECT zkey, member, score FROM public.demo_kv_zset_store LOOP
    PERFORM kv_zadd(rec.zkey, rec.score, rec.member);
    v_restored := v_restored + 1;
  END LOOP;

  RETURN v_restored;
END;
$$;

-- 1. Populate cache (persistent, long-TTL, short-TTL, write-through, leaderboard)
SELECT kv_set('flag:checkout_v2', 'enabled')   AS set_flag;
SELECT kv_set('rate:usd_eur', '0.92', 60000)   AS set_fx_long_ttl;
SELECT kv_set('otp:ephemeral', '884422', 120)  AS set_otp_short_ttl;
SELECT public.kv_set_durable('cfg:tier', 'pro', 0) AS set_durable_tier;
SELECT kv_zadd('lb:persist', 1500.0, 'alice')  AS zadd_alice;
SELECT kv_zadd('lb:persist', 2100.0, 'bob')    AS zadd_bob;

-- 2. Save full point-in-time snapshot into WAL-logged PostgreSQL tables
SELECT public.kv_snapshot_save() AS snapshot_saved_items;

-- 3. Sleep past short TTL (120 ms), then wipe shared memory (simulating PG restart)
SELECT pg_sleep(0.18);
SELECT kv_flushall() AS simulated_restart_wipe;
SELECT kv_exists('flag:checkout_v2') AS cache_empty_after_restart;

-- 4. Warm cache from durable snapshot (expired otp:ephemeral is automatically skipped)
SELECT public.kv_snapshot_restore() AS restored_items;

SELECT
  kv_get('flag:checkout_v2')          AS flag_restored,
  kv_get('rate:usd_eur')              AS fx_restored,
  kv_pttl('rate:usd_eur') > 0         AS fx_ttl_preserved,
  kv_get('cfg:tier')                  AS tier_restored,
  kv_get('otp:ephemeral') IS NULL     AS expired_otp_skipped;

SELECT rank, member, score
FROM kv_zrevrange('lb:persist', 0, -1);

-- 5. Transactional durability guarantee on write-through store: ROLLBACK leaves no orphan row
BEGIN;
  SELECT public.kv_set_durable('tx:temp', 'val', 60000) AS write_in_rolled_back_tx;
ROLLBACK;

SELECT count(*) AS tx_temp_rows_in_wal_table
FROM public.demo_kv_store
WHERE k = 'tx:temp';

-- Cleanup demo functions & tables
DROP FUNCTION IF EXISTS public.kv_snapshot_restore();
DROP FUNCTION IF EXISTS public.kv_snapshot_save();
DROP FUNCTION IF EXISTS public.kv_set_durable(text, text, bigint);
DROP TABLE IF EXISTS public.demo_kv_zset_store;
DROP TABLE IF EXISTS public.demo_kv_store;
