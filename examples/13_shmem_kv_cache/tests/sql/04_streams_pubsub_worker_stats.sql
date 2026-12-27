\set VERBOSITY terse

SHOW shared_preload_libraries;
SELECT kv_flushall();

-- 1. Verify named shared memory allocation in pg_shmem_allocations
SELECT name, allocated_size >= size AS valid_shmem
FROM pg_shmem_allocations
WHERE name = 'kv_cache_shmem_state';

-- 2. Verify no {.pgxShmem.} internal struct leaked into pg_type
SELECT count(*) AS leaked_shmem_types
FROM pg_type
WHERE lower(typname) IN (
  'kventry', 'kvshard', 'hashentry', 'listqueue',
  'setentry', 'zsetentry', 'streamentry', 'streamqueue', 'kvcacheshmem'
);

-- 3. Streams (bounded ring buffer + monotonic IDs)
SELECT kv_xadd('st:ev', '{"ev":"a"}') ~ '^[0-9]+-[0-9]+$' AS id1_valid;
SELECT kv_xadd('st:ev', '{"ev":"b"}') ~ '^[0-9]+-[0-9]+$' AS id2_valid;
SELECT kv_xlen('st:ev') AS stream_len;
SELECT entry_id ~ '^[0-9]+-[0-9]+$' AS valid_id, payload
FROM kv_xrange('st:ev', 10);

-- 4. Pub/Sub publish counter
SELECT kv_publish('kv_cache_ch', 'msg-1') AS pub_count_1;
SELECT (kv_stats()).published_msgs AS published_total;

-- 5. Background TTL sweeper lifecycle & automatic expiration sweep
SELECT kv_start_sweeper() > 0 AS sweeper_started;
SELECT kv_set('ttl:bg:ephemeral', 'temp', 120) AS bg_key_set;

DO $$
DECLARE
  i int;
BEGIN
  FOR i IN 1..50 LOOP
    EXIT WHEN (kv_stats()).sweeper_runs > 0
      AND NOT kv_exists('ttl:bg:ephemeral')
      AND EXISTS (
        SELECT 1 FROM pg_stat_activity
        WHERE backend_type = 'kv_cache_sweeper_worker'
      );
    PERFORM pg_sleep(0.1);
  END LOOP;
END $$;

SELECT kv_sweeper_status() AS status_running;
SELECT kv_exists('ttl:bg:ephemeral') AS swept_away_is_false;
SELECT (kv_stats()).sweeper_runs > 0 AS sweeper_ran;
SELECT kv_stop_sweeper() AS sweeper_stopped;
SELECT kv_sweeper_status() AS status_stopped;

-- 6. Stats & INFO sanity check (exercise formatFloat with non-zero hit ratio)
SELECT
  kv_set('k:info', '1') AS info_set,
  kv_get('k:info') AS info_hit,
  kv_get('k:miss') IS NULL AS info_miss_null;

SELECT
  (s).sets > 0 AS has_sets,
  (s).active_stream_entries = 2 AS stream_entries_2,
  kv_info() LIKE '%kv_cache_version:0.1.0%' AS info_ok,
  kv_info() LIKE '%hit_ratio_pct:50.00%' AS hit_ratio_ok
FROM (SELECT kv_stats() AS s) q;
