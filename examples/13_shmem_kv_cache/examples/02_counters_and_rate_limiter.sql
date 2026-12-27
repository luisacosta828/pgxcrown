-- =============================================================================
-- Example 02: Atomic Counters & API Rate Limiting (Fixed Window + Token Bucket)
-- =============================================================================
-- Demonstrates:
--   - INCR, INCRBY, DECR, DECRBY
--   - Fixed-window rate limiter (kv_rate_limit)
--   - Token-bucket rate limiter with sub-second refill (kv_token_bucket)

SELECT kv_flushall();

-- 1. Atomic counters
SELECT kv_incr('page:views:home')      AS view_1;
SELECT kv_incr('page:views:home')      AS view_2;
SELECT kv_incrby('page:views:home', 8) AS view_10;
SELECT kv_decr('page:views:home')      AS view_9;
SELECT kv_decrby('page:views:home', 4) AS view_5;
SELECT kv_get('page:views:home')       AS counter_as_text;

-- 2. Fixed-window rate limiter: max 3 requests per 200 ms window
SELECT
  kv_rate_limit('rl:ip:10.0.0.5', 3, 200) AS req1_allowed,
  kv_rate_limit('rl:ip:10.0.0.5', 3, 200) AS req2_allowed,
  kv_rate_limit('rl:ip:10.0.0.5', 3, 200) AS req3_allowed,
  kv_rate_limit('rl:ip:10.0.0.5', 3, 200) AS req4_throttled;

SELECT pg_sleep(0.25);
SELECT kv_rate_limit('rl:ip:10.0.0.5', 3, 200) AS req5_new_window_allowed;

-- 3. Token bucket: capacity=2, refill=5 tokens/sec (1 token every 200ms)
SELECT
  kv_token_bucket('tb:api:tenant42', 2, 5, 1) AS burst1_ok,
  kv_token_bucket('tb:api:tenant42', 2, 5, 1) AS burst2_ok,
  kv_token_bucket('tb:api:tenant42', 2, 5, 1) AS burst3_empty;

SELECT pg_sleep(0.25);
SELECT kv_token_bucket('tb:api:tenant42', 2, 5, 1) AS after_refill_ok;
