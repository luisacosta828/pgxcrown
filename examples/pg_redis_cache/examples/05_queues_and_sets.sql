-- =============================================================================
-- Example 05: Job Queues (Lists) & Unique Tags / Online Users (Sets)
-- =============================================================================
-- Demonstrates:
--   - FIFO worker queue with RPUSH + LPOP + LLEN + LRANGE (including negative indices)
--   - LIFO stack with LPUSH + LPOP
--   - Unique presence/tag tracking with SADD, SREM, SISMEMBER, SCARD, SMEMBERS

SELECT redis_flushall();

-- 1. FIFO Queue (emails:pending)
SELECT redis_rpush('emails:pending', 'job-1:welcome')  AS len_1;
SELECT redis_rpush('emails:pending', 'job-2:receipt')  AS len_2;
SELECT redis_rpush('emails:pending', 'job-3:reminder') AS len_3;

SELECT redis_llen('emails:pending') AS queue_depth;
SELECT * FROM redis_lrange('emails:pending', 0, -1) AS full_queue;
SELECT * FROM redis_lrange('emails:pending', -2, -1) AS last_two_jobs;

SELECT
  redis_lpop('emails:pending') AS pop_fifo_1,
  redis_lpop('emails:pending') AS pop_fifo_2,
  redis_rpop('emails:pending') AS pop_tail_3,
  redis_lpop('emails:pending') AS pop_empty_is_null;

-- 2. LIFO Stack (undo:history)
SELECT redis_lpush('undo:history', 'step-1') AS s1;
SELECT redis_lpush('undo:history', 'step-2') AS s2;
SELECT redis_lpop('undo:history')            AS undo_last_first;

-- 3. Sets for unique active users
SELECT
  redis_sadd('online:room:lobby', 'alice') AS add_alice,
  redis_sadd('online:room:lobby', 'bob')   AS add_bob,
  redis_sadd('online:room:lobby', 'alice') AS dup_alice_ignored,
  redis_sadd('online:room:lobby', 'carol') AS add_carol;

SELECT
  redis_scard('online:room:lobby')               AS online_count,
  redis_sismember('online:room:lobby', 'bob')    AS bob_online,
  redis_sismember('online:room:lobby', 'mallory') AS mallory_online;

SELECT * FROM redis_smembers('online:room:lobby');
SELECT redis_srem('online:room:lobby', 'bob') AS bob_left;
SELECT * FROM redis_smembers('online:room:lobby');
