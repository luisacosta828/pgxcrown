\set VERBOSITY terse

SELECT redis_flushall();
SELECT redis_ping() AS ping_default, redis_ping('ok') AS ping_custom;

-- Basic SET / GET / NX / XX / GETSET / DEL / EXISTS
SELECT redis_set('k:user', 'alice', 0, 'NX') AS nx_insert;
SELECT redis_set('k:user', 'bob', 0, 'NX')   AS nx_skip;
SELECT redis_set('k:user', 'alice2', 0, 'XX') AS xx_update;
SELECT redis_set('k:missing', 'x', 0, 'XX')   AS xx_skip;
SELECT redis_get('k:user')                    AS val_after_xx;
SELECT redis_getset('k:user', 'alice3')       AS prev_from_getset;
SELECT redis_get('k:user')                    AS val_after_getset;
SELECT redis_exists('k:user')                 AS exists_before_del;
SELECT redis_del('k:user')                    AS del_existing;
SELECT redis_del('k:user')                    AS del_missing;
SELECT redis_get('k:user') IS NULL            AS get_deleted_is_null;

-- MSET / MGET / KEYS glob
SELECT redis_mset(ARRAY['cfg:b', 'cfg:a', 'other:x'], ARRAY['2', '1', '9']) AS mset_cnt;
SELECT v FROM redis_mget(ARRAY['cfg:a', 'cfg:missing', 'cfg:b']) AS t(v);
SELECT k FROM redis_keys('cfg:*') AS t(k);

-- TTL / PTTL / EXPIRE / PERSIST
SELECT redis_set('ttl:perm', 'keep') AS set_perm;
SELECT redis_pttl('ttl:perm') AS pttl_perm, redis_ttl('ttl:perm') AS ttl_perm;
SELECT redis_pttl('ttl:nope') AS pttl_none, redis_ttl('ttl:nope') AS ttl_none;
SELECT redis_expire('ttl:perm', 5000) AS expire_ok;
SELECT redis_pttl('ttl:perm') BETWEEN 1 AND 5000 AS pttl_bounded;
SELECT redis_persist('ttl:perm') AS persist_ok;
SELECT redis_pttl('ttl:perm') AS pttl_after_persist;

SELECT redis_set('ttl:short', 'gone', 120) AS set_short;
SELECT pg_sleep(0.18);
SELECT redis_get('ttl:short') IS NULL AS expired_is_null;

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
    IF redis_key_shard(cand) = 0 THEN
      IF k1 IS NULL THEN k1 := cand;
      ELSIF k2 IS NULL THEN k2 := cand;
      ELSE k3 := cand;
      END IF;
    END IF;
    i := i + 1;
  END LOOP;

  SET LOCAL pg_redis.max_keys_per_shard = 2;
  PERFORM redis_set(k1, 'v1');
  PERFORM redis_set(k2, 'v2');
  PERFORM redis_get(k1); -- refresh k1 so k2 is LRU
  PERFORM redis_set(k3, 'v3');

  IF redis_get(k1) IS DISTINCT FROM 'v1' THEN
    RAISE EXCEPTION 'k1 missing after LRU eviction';
  END IF;
  IF redis_get(k2) IS NOT NULL THEN
    RAISE EXCEPTION 'k2 should have been evicted';
  END IF;
  IF redis_get(k3) IS DISTINCT FROM 'v3' THEN
    RAISE EXCEPTION 'k3 missing after LRU insert';
  END IF;
END $$;

SELECT (redis_stats()).evictions AS lru_evictions;
