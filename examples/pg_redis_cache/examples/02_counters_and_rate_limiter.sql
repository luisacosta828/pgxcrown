-- =============================================================================
-- Example 02: Atomic Counters & API Rate Limiting (Fixed Window + Token Bucket)
-- =============================================================================
-- Demonstrates:
--   - INCR, INCRBY, DECR, DECRBY
--   - Fixed-window rate limiter (redis_rate_limit)
--   - Token-bucket rate limiter with sub-second refill (redis_token_bucket)

SELECT redis_flushall();

-- 1. Atomic counters
SELECT redis_incr('page:views:home')      AS view_1;
SELECT redis_incr('page:views:home')      AS view_2;
SELECT redis_incrby('page:views:home', 8) AS view_10;
SELECT redis_decr('page:views:home')      AS view_9;
SELECT redis_decrby('page:views:home', 4) AS view_5;
SELECT redis_get('page:views:home')       AS counter_as_text;

-- 2. Fixed-window rate limiter: max 3 requests per 200 ms window
SELECT
  redis_rate_limit('rl:ip:10.0.0.5', 3, 200) AS req1_allowed,
  redis_rate_limit('rl:ip:10.0.0.5', 3, 200) AS req2_allowed,
  redis_rate_limit('rl:ip:10.0.0.5', 3, 200) AS req3_allowed,
  redis_rate_limit('rl:ip:10.0.0.5', 3, 200) AS req4_throttled;

SELECT pg_sleep(0.25);
SELECT redis_rate_limit('rl:ip:10.0.0.5', 3, 200) AS req5_new_window_allowed;

-- 3. Token bucket: capacity=2, refill=5 tokens/sec (1 token every 200ms)
SELECT
  redis_token_bucket('tb:api:tenant42', 2, 5, 1) AS burst1_ok,
  redis_token_bucket('tb:api:tenant42', 2, 5, 1) AS burst2_ok,
  redis_token_bucket('tb:api:tenant42', 2, 5, 1) AS burst3_empty;

SELECT pg_sleep(0.25);
SELECT redis_token_bucket('tb:api:tenant42', 2, 5, 1) AS after_refill_ok;
