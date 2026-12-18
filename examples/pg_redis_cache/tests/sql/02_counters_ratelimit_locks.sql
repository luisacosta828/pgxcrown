\set VERBOSITY terse

SELECT redis_flushall();

-- Atomic counters: INCR / INCRBY / DECR / DECRBY
SELECT redis_incr('cnt:hits')      AS incr_1;
SELECT redis_incr('cnt:hits')      AS incr_2;
SELECT redis_incrby('cnt:hits', 8) AS incrby_10;
SELECT redis_decr('cnt:hits')      AS decr_9;
SELECT redis_decrby('cnt:hits', 4) AS decrby_5;
SELECT redis_get('cnt:hits')       AS cnt_str;

-- Incrementing existing numeric string works cleanly
SELECT redis_set('cnt:from_str', '40') AS set_str;
SELECT redis_incrby('cnt:from_str', 2) AS incr_from_str;

-- Fixed-window rate limiter (3 requests per 180 ms)
SELECT
  redis_rate_limit('rl:u1', 3, 180) AS r1,
  redis_rate_limit('rl:u1', 3, 180) AS r2,
  redis_rate_limit('rl:u1', 3, 180) AS r3,
  redis_rate_limit('rl:u1', 3, 180) AS r4_blocked;
SELECT pg_sleep(0.24);
SELECT redis_rate_limit('rl:u1', 3, 180) AS r5_new_window;

-- Token bucket rate limiter (capacity=2, refill=5/sec)
SELECT
  redis_token_bucket('tb:u1', 2, 5, 1) AS b1,
  redis_token_bucket('tb:u1', 2, 5, 1) AS b2,
  redis_token_bucket('tb:u1', 2, 5, 1) AS b3_empty;
SELECT pg_sleep(0.25);
SELECT redis_token_bucket('tb:u1', 2, 5, 1) AS b4_refilled;

-- Distributed locks with owner check, renewal, unlock, and expiry takeover
SELECT redis_lock('lock:job1', 'owner-A', 500)       AS lock_a;
SELECT redis_lock('lock:job1', 'owner-B', 500)       AS lock_b_blocked;
SELECT redis_unlock('lock:job1', 'owner-B')          AS unlock_b_blocked;
SELECT redis_lock_renew('lock:job1', 'owner-B', 500) AS renew_b_blocked;
SELECT redis_lock_renew('lock:job1', 'owner-A', 500) AS renew_a_ok;
SELECT redis_unlock('lock:job1', 'owner-A')          AS unlock_a_ok;

SELECT redis_lock('lock:job2', 'owner-A', 120)       AS short_lock_a;
SELECT pg_sleep(0.18);
SELECT redis_lock('lock:job2', 'owner-B', 500)       AS takeover_b_ok;
SELECT redis_unlock('lock:job2', 'owner-B')          AS unlock_b_ok;
