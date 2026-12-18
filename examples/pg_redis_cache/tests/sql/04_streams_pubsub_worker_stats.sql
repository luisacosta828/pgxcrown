\set VERBOSITY terse

SHOW shared_preload_libraries;
SELECT redis_flushall();

-- 1. Verify named shared memory allocation in pg_shmem_allocations
SELECT name, allocated_size >= size AS valid_shmem
FROM pg_shmem_allocations
WHERE name = 'pg_redis_cache_state';

-- 2. Verify no {.pgxShmem.} internal struct leaked into pg_type
SELECT count(*) AS leaked_shmem_types
FROM pg_type
WHERE lower(typname) IN (
  'kventry', 'kvshard', 'hashentry', 'listqueue',
  'setentry', 'zsetentry', 'streamentry', 'streamqueue', 'pgredisshmem'
);

-- 3. Streams (bounded ring buffer + monotonic IDs)
SELECT redis_xadd('st:ev', '{"ev":"a"}') ~ '^[0-9]+-[0-9]+$' AS id1_valid;
SELECT redis_xadd('st:ev', '{"ev":"b"}') ~ '^[0-9]+-[0-9]+$' AS id2_valid;
SELECT redis_xlen('st:ev') AS stream_len;
SELECT entry_id ~ '^[0-9]+-[0-9]+$' AS valid_id, payload
FROM redis_xrange('st:ev', 10);

-- 4. Pub/Sub publish counter
SELECT redis_publish('pgredis_ch', 'msg-1') AS pub_count_1;
SELECT (redis_stats()).published_msgs AS published_total;

-- 5. Background TTL sweeper lifecycle & automatic expiration sweep
SELECT redis_start_sweeper() > 0 AS sweeper_started;
SELECT redis_set('ttl:bg:ephemeral', 'temp', 120) AS bg_key_set;

DO $$
DECLARE
  i int;
BEGIN
  FOR i IN 1..50 LOOP
    EXIT WHEN (redis_stats()).sweeper_runs > 0
      AND NOT redis_exists('ttl:bg:ephemeral')
      AND EXISTS (
        SELECT 1 FROM pg_stat_activity
        WHERE backend_type = 'pg_redis_sweeper_worker'
      );
    PERFORM pg_sleep(0.1);
  END LOOP;
END $$;

SELECT redis_sweeper_status() AS status_running;
SELECT redis_exists('ttl:bg:ephemeral') AS swept_away_is_false;
SELECT (redis_stats()).sweeper_runs > 0 AS sweeper_ran;
SELECT redis_stop_sweeper() AS sweeper_stopped;
SELECT redis_sweeper_status() AS status_stopped;

-- 6. Stats & INFO sanity check (exercise formatFloat with non-zero hit ratio)
SELECT
  redis_set('k:info', '1') AS info_set,
  redis_get('k:info') AS info_hit,
  redis_get('k:miss') IS NULL AS info_miss_null;

SELECT
  (s).sets > 0 AS has_sets,
  (s).active_stream_entries = 2 AS stream_entries_2,
  redis_info() LIKE '%pg_redis_cache_version:0.1.0%' AS info_ok,
  redis_info() LIKE '%hit_ratio_pct:50.00%' AS hit_ratio_ok
FROM (SELECT redis_stats() AS s) q;
