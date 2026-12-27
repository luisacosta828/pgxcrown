-- =============================================================================
-- Example 01: Key-Value Cache, TTL, Conditional Writes (NX/XX), MSET/MGET & LRU
-- =============================================================================
-- Demonstrates basic KV-style string caching in PostgreSQL shared memory:
--   - PING, SET, GET, GETSET, DEL, EXISTS
--   - NX (insert only if absent) and XX (update only if present)
--   - MSET / MGET / KEYS glob matching
--   - EXPIRE, PTTL, TTL, PERSIST
--   - Deterministic per-shard LRU eviction via pg_kv.max_keys_per_shard

SELECT kv_flushall();
SELECT kv_ping() AS ping_default, kv_ping('hello-kv_cache') AS ping_echo;

-- Basic SET / GET and NX / XX semantics
SELECT kv_set('user:1001:name', 'Alice', 0, 'NX') AS insert_nx_ok;
SELECT kv_set('user:1001:name', 'Bob', 0, 'NX')   AS overwrite_nx_blocked;
SELECT kv_set('user:1001:name', 'Alice Cooper', 0, 'XX') AS update_xx_ok;
SELECT kv_set('user:missing', 'ghost', 0, 'XX')   AS update_missing_xx_blocked;
SELECT kv_get('user:1001:name') AS user_name;

-- Atomic GETSET
SELECT kv_getset('user:1001:name', 'Alice C.') AS prev_name;
SELECT kv_get('user:1001:name') AS current_name;

-- Batch MSET / MGET and glob KEYS
SELECT kv_mset(
  ARRAY['cfg:env', 'cfg:region', 'cfg:version'],
  ARRAY['prod', 'us-east-1', '1.0.0']
) AS mset_count;

SELECT * FROM kv_mget(ARRAY['cfg:env', 'cfg:missing', 'cfg:version']);
SELECT * FROM kv_keys('cfg:*');

-- TTL, PTTL, EXPIRE, PERSIST
SELECT kv_set('session:tmp', 'tok-xyz', 5000) AS set_with_ttl;
SELECT kv_pttl('session:tmp') BETWEEN 1 AND 5000 AS pttl_in_range;
SELECT kv_ttl('session:tmp')  BETWEEN 0 AND 5    AS ttl_in_range;
SELECT kv_persist('session:tmp') AS persisted_ok;
SELECT kv_pttl('session:tmp')    AS pttl_after_persist; -- -1 = no expiration
SELECT kv_pttl('never:created')  AS pttl_missing;       -- -2 = missing

-- Short TTL expiration
SELECT kv_set('flash:code', '9911', 120) AS set_short_ttl;
SELECT pg_sleep(0.18);
SELECT kv_get('flash:code')    AS after_expiry_is_null;
SELECT kv_exists('flash:code') AS exists_after_expiry;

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
    IF kv_key_shard(cand) = target_shard THEN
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
  -- Touch k1 so k2 becomes Least Recently Used (LRU)
  PERFORM kv_get(k1);
  -- Inserting k3 into the same shard evicts k2, keeping k1 and k3
  PERFORM kv_set(k3, 'v3');

  IF kv_get(k1) IS DISTINCT FROM 'v1' THEN
    RAISE EXCEPTION 'Expected k1 (%) to survive LRU eviction', k1;
  END IF;
  IF kv_get(k2) IS NOT NULL THEN
    RAISE EXCEPTION 'Expected k2 (%) to be evicted by LRU', k2;
  END IF;
  IF kv_get(k3) IS DISTINCT FROM 'v3' THEN
    RAISE EXCEPTION 'Expected k3 (%) to be retained', k3;
  END IF;

  RAISE NOTICE 'LRU eviction verified on shard 0: kept %, % and evicted %', k1, k3, k2;
END $$;

SELECT kv_del('user:1001:name') AS deleted_ok;
