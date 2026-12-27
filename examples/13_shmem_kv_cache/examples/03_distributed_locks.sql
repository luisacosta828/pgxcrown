-- =============================================================================
-- Example 03: Distributed Lease Locks (Owner Verification + Renew + Auto Expiry)
-- =============================================================================
-- Demonstrates a lease-lock pattern for single-instance shared-memory leasing:
--   - Acquire lock with owner token and TTL (kv_lock)
--   - Contention blocks competing workers
--   - Wrong owner cannot renew or unlock
--   - Valid owner renews and unlocks cleanly
--   - Expired lease is automatically reclaimable by another worker

SELECT kv_flushall();

-- Worker A acquires lease for 500 ms
SELECT kv_lock('lock:billing:close_month', 'worker-A-uuid', 500) AS worker_a_acquired;

-- Worker B fails while Worker A holds the lease
SELECT kv_lock('lock:billing:close_month', 'worker-B-uuid', 500) AS worker_b_blocked;

-- Worker B cannot unlock or renew Worker A's lock
SELECT kv_unlock('lock:billing:close_month', 'worker-B-uuid')          AS rogue_unlock_rejected;
SELECT kv_lock_renew('lock:billing:close_month', 'worker-B-uuid', 500) AS rogue_renew_rejected;

-- Worker A renews lease, then releases it
SELECT kv_lock_renew('lock:billing:close_month', 'worker-A-uuid', 1000) AS owner_renew_ok;
SELECT kv_unlock('lock:billing:close_month', 'worker-A-uuid')           AS owner_unlock_ok;

-- Now Worker B acquires a short 120 ms lease and crashes (never unlocks)
SELECT kv_lock('lock:billing:close_month', 'worker-B-uuid', 120) AS worker_b_short_lock;
SELECT pg_sleep(0.18);

-- After lease expires, Worker C safely takes over
SELECT kv_lock('lock:billing:close_month', 'worker-C-uuid', 500) AS worker_c_takeover_ok;
SELECT kv_unlock('lock:billing:close_month', 'worker-C-uuid')      AS worker_c_unlock_ok;
