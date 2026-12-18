-- =============================================================================
-- Example 07: Bounded Event Streams (XADD/XLEN/XRANGE) & Transactional Pub/Sub
-- =============================================================================
-- Demonstrates:
--   - Bounded shared-memory event streams with monotonic "<ms>-<seq>" IDs
--   - PostgreSQL LISTEN / NOTIFY powered by redis_publish(channel, payload)
--   - Transactional guarantee: COMMIT delivers, ROLLBACK suppresses

SELECT redis_flushall();

-- 1. Bounded Streams (ring buffer MAXLEN = 128)
SELECT redis_xadd('events:orders', '{"type":"created","order_id":101}') AS id1;
SELECT redis_xadd('events:orders', '{"type":"paid","order_id":101}')    AS id2;
SELECT redis_xadd('events:orders', '{"type":"shipped","order_id":101}') AS id3;

SELECT redis_xlen('events:orders') AS stream_len;
SELECT entry_id, payload FROM redis_xrange('events:orders', 10);

-- 2. Transactional Pub/Sub
LISTEN order_alerts;

-- Rolled-back publish is NEVER delivered to listeners
BEGIN;
  SELECT redis_publish('order_alerts', 'ghost-event-rolled-back') AS published_in_tx;
ROLLBACK;

-- Committed publish IS delivered cleanly as an Asynchronous notification
BEGIN;
  SELECT redis_publish('order_alerts', '{"order_id":101,"status":"shipped"}') AS published_total;
COMMIT;

-- Drain/unlisten cleanly
UNLISTEN order_alerts;
SELECT (redis_stats()).published_msgs AS recorded_publishes;
