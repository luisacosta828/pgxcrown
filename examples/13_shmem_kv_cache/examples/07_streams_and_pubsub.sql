-- =============================================================================
-- Example 07: Bounded Event Streams (XADD/XLEN/XRANGE) & Transactional Pub/Sub
-- =============================================================================
-- Demonstrates:
--   - Bounded shared-memory event streams with monotonic "<ms>-<seq>" IDs
--   - PostgreSQL LISTEN / NOTIFY powered by kv_publish(channel, payload)
--   - Transactional guarantee: COMMIT delivers, ROLLBACK suppresses

SELECT kv_flushall();

-- 1. Bounded Streams (ring buffer MAXLEN = 128)
SELECT kv_xadd('events:orders', '{"type":"created","order_id":101}') AS id1;
SELECT kv_xadd('events:orders', '{"type":"paid","order_id":101}')    AS id2;
SELECT kv_xadd('events:orders', '{"type":"shipped","order_id":101}') AS id3;

SELECT kv_xlen('events:orders') AS stream_len;
SELECT entry_id, payload FROM kv_xrange('events:orders', 10);

-- 2. Transactional Pub/Sub
LISTEN order_alerts;

-- Rolled-back publish is NEVER delivered to listeners
BEGIN;
  SELECT kv_publish('order_alerts', 'ghost-event-rolled-back') AS published_in_tx;
ROLLBACK;

-- Committed publish IS delivered cleanly as an Asynchronous notification
BEGIN;
  SELECT kv_publish('order_alerts', '{"order_id":101,"status":"shipped"}') AS published_total;
COMMIT;

-- Drain/unlisten cleanly
UNLISTEN order_alerts;
SELECT (kv_stats()).published_msgs AS recorded_publishes;
