\set VERBOSITY terse

SELECT kv_flushall();
SELECT kv_ping() AS ping_default, kv_ping('ok') AS ping_custom;

-- Basic SET / GET / NX / XX / GETSET / DEL / EXISTS
SELECT kv_set('k:user', 'alice', 0, 'NX') AS nx_insert;
SELECT kv_set('k:user', 'bob', 0, 'NX')   AS nx_skip;
SELECT kv_set('k:user', 'alice2', 0, 'XX') AS xx_update;
SELECT kv_set('k:missing', 'x', 0, 'XX')   AS xx_skip;
SELECT kv_get('k:user')                    AS val_after_xx;
SELECT kv_getset('k:user', 'alice3')       AS prev_from_getset;
SELECT kv_get('k:user')                    AS val_after_getset;
SELECT kv_exists('k:user')                 AS exists_before_del;
SELECT kv_del('k:user')                    AS del_existing;
SELECT kv_del('k:user')                    AS del_missing;
SELECT kv_get('k:user') IS NULL            AS get_deleted_is_null;

-- MSET / MGET / KEYS glob
SELECT kv_mset(ARRAY['cfg:b', 'cfg:a', 'other:x'], ARRAY['2', '1', '9']) AS mset_cnt;
SELECT v FROM kv_mget(ARRAY['cfg:a', 'cfg:missing', 'cfg:b']) AS t(v);
SELECT k FROM kv_keys('cfg:*') AS t(k);

-- TTL / PTTL / EXPIRE / PERSIST
SELECT kv_set('ttl:perm', 'keep') AS set_perm;
SELECT kv_pttl('ttl:perm') AS pttl_perm, kv_ttl('ttl:perm') AS ttl_perm;
SELECT kv_pttl('ttl:nope') AS pttl_none, kv_ttl('ttl:nope') AS ttl_none;
SELECT kv_expire('ttl:perm', 5000) AS expire_ok;
SELECT kv_pttl('ttl:perm') BETWEEN 1 AND 5000 AS pttl_bounded;
SELECT kv_persist('ttl:perm') AS persist_ok;
SELECT kv_pttl('ttl:perm') AS pttl_after_persist;

SELECT kv_set('ttl:short', 'gone', 120) AS set_short;
SELECT pg_sleep(0.18);
SELECT kv_get('ttl:short') IS NULL AS expired_is_null;

-- Deterministic LRU eviction inside shard 0 (limit = 2)
DO $$
DECLARE
  k1 text := NULL;
  k2 text := NULL;
  k3 text := NULL;
  cand text;
  i int := 1;
BEGIN
  WHILE k3 IS NULL LOOP
    cand := 'lru:' || i;
    IF kv_key_shard(cand) = 0 THEN
      IF k1 IS NULL THEN k1 := cand;
      ELSIF k2 IS NULL THEN k2 := cand;
      ELSE k3 := cand;
      END IF;
    END IF;
    i := i + 1;
  END LOOP;

  SET LOCAL pg_kv.max_keys_per_shard = 2;
  PERFORM kv_set(k1, 'v1');
  PERFORM kv_set(k2, 'v2');
  PERFORM kv_get(k1); -- refresh k1 so k2 is LRU
  PERFORM kv_set(k3, 'v3');

  IF kv_get(k1) IS DISTINCT FROM 'v1' THEN
    RAISE EXCEPTION 'k1 missing after LRU eviction';
  END IF;
  IF kv_get(k2) IS NOT NULL THEN
    RAISE EXCEPTION 'k2 should have been evicted';
  END IF;
  IF kv_get(k3) IS DISTINCT FROM 'v3' THEN
    RAISE EXCEPTION 'k3 missing after LRU insert';
  END IF;
END $$;

SELECT (kv_stats()).evictions AS lru_evictions;
