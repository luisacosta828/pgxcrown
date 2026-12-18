-- =============================================================================
-- Example 06: Real-Time Game Leaderboards with Sorted Sets (ZSET)
-- =============================================================================
-- Demonstrates ZADD, ZINCRBY, ZSCORE, ZCARD, ZRANK, ZRANGE, ZREVRANGE, ZREM.

SELECT redis_flushall();

SELECT redis_zadd('lb:season1', 1200.0, 'alice')   AS added_alice;
SELECT redis_zadd('lb:season1', 1850.0, 'bob')     AS added_bob;
SELECT redis_zadd('lb:season1', 1850.0, 'aaron')   AS added_aaron; -- tie-break: aaron < bob
SELECT redis_zadd('lb:season1', 950.0,  'carol')   AS added_carol;

-- Update existing player score (+700 puts alice in #1 with 1900)
SELECT redis_zincrby('lb:season1', 700.0, 'alice') AS alice_new_score;

SELECT
  redis_zcard('lb:season1')                     AS player_count,
  redis_zscore('lb:season1', 'alice')           AS alice_score,
  redis_zscore('lb:season1', 'unknown')         AS missing_score,
  redis_zrank('lb:season1', 'alice', true)      AS alice_top_rank_zero_based,
  redis_zrank('lb:season1', 'carol', false)     AS carol_asc_rank;

-- Top 3 players descending
SELECT rank, member, score
FROM redis_zrevrange('lb:season1', 0, 2);

-- Full ranking ascending
SELECT rank, member, score
FROM redis_zrange('lb:season1', 0, -1);

SELECT redis_zrem('lb:season1', 'carol') AS removed_carol;
SELECT redis_zcard('lb:season1')         AS remaining_players;
