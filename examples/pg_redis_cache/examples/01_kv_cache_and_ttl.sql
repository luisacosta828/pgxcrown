-- =============================================================================
-- Example 01: Key-Value Cache, TTL, Conditional Writes (NX/XX), MSET/MGET & LRU
-- =============================================================================
-- Demonstrates basic Redis-style string caching in PostgreSQL shared memory:
--   - PING, SET, GET, GETSET, DEL, EXISTS
--   - NX (insert only if absent) and XX (update only if present)
--   - MSET / MGET / KEYS glob matching
--   - EXPIRE, PTTL, TTL, PERSIST
--   - Deterministic per-shard LRU eviction via pg_redis.max_keys_per_shard

SELECT redis_flushall();
SELECT redis_ping() AS ping_default, redis_ping('hello-pgredis') AS ping_echo;

-- Basic SET / GET and NX / XX semantics
SELECT redis_set('user:1001:name', 'Alice', 0, 'NX') AS insert_nx_ok;
SELECT redis_set('user:1001:name', 'Bob', 0, 'NX')   AS overwrite_nx_blocked;
SELECT redis_set('user:1001:name', 'Alice Cooper', 0, 'XX') AS update_xx_ok;
SELECT redis_set('user:missing', 'ghost', 0, 'XX')   AS update_missing_xx_blocked;
SELECT redis_get('user:1001:name') AS user_name;

-- Atomic GETSET
SELECT redis_getset('user:1001:name', 'Alice C.') AS prev_name;
SELECT redis_get('user:1001:name') AS current_name;

-- Batch MSET / MGET and glob KEYS
SELECT redis_mset(
  ARRAY['cfg:env', 'cfg:region', 'cfg:version'],
  ARRAY['prod', 'us-east-1', '1.0.0']
) AS mset_count;

SELECT * FROM redis_mget(ARRAY['cfg:env', 'cfg:missing', 'cfg:version']);
SELECT * FROM redis_keys('cfg:*');

-- TTL, PTTL, EXPIRE, PERSIST
SELECT redis_set('session:tmp', 'tok-xyz', 5000) AS set_with_ttl;
SELECT redis_pttl('session:tmp') BETWEEN 1 AND 5000 AS pttl_in_range;
SELECT redis_ttl('session:tmp')  BETWEEN 0 AND 5    AS ttl_in_range;
SELECT redis_persist('session:tmp') AS persisted_ok;
SELECT redis_pttl('session:tmp')    AS pttl_after_persist; -- -1 = no expiration
SELECT redis_pttl('never:created')  AS pttl_missing;       -- -2 = missing

-- Short TTL expiration
SELECT redis_set('flash:code', '9911', 120) AS set_short_ttl;
SELECT pg_sleep(0.18);
SELECT redis_get('flash:code')    AS after_expiry_is_null;
SELECT redis_exists('flash:code') AS exists_after_expiry;

-- Per-shard LRU eviction demo (3 keys mapped to the same shard, max_keys_per_shard = 2)
DO $$
DECLARE
  target_shard int := 0;
  k1 text := NULL;
  k2 text := NULL;
  k3 text := NULL;
  cand text;
  i int := 1;
BEGIN
  WHILE k3 IS NULL LOOP
    cand := 'lru:item:' || i;
    IF redis_key_shard(cand) = target_shard THEN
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
  -- Touch k1 so k2 becomes Least Recently Used (LRU)
  PERFORM redis_get(k1);
  -- Inserting k3 into the same shard evicts k2, keeping k1 and k3
  PERFORM redis_set(k3, 'v3');

  IF redis_get(k1) IS DISTINCT FROM 'v1' THEN
    RAISE EXCEPTION 'Expected k1 (%) to survive LRU eviction', k1;
  END IF;
  IF redis_get(k2) IS NOT NULL THEN
    RAISE EXCEPTION 'Expected k2 (%) to be evicted by LRU', k2;
  END IF;
  IF redis_get(k3) IS DISTINCT FROM 'v3' THEN
    RAISE EXCEPTION 'Expected k3 (%) to be retained', k3;
  END IF;

  RAISE NOTICE 'LRU eviction verified on shard 0: kept %, % and evicted %', k1, k3, k2;
END $$;

SELECT redis_del('user:1001:name') AS deleted_ok;
