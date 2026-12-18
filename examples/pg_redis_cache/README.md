# `pg_redis_cache` — In-Memory Redis-Like Cache in PostgreSQL Shared Memory

A self-contained, shareable showcase extension built with **Pgxcrown (Nim + C)** that brings core Redis data structures, TTL expiration, per-shard LRU eviction, rate limiting, distributed lease locks, bounded streams, and transactional Pub/Sub directly inside **PostgreSQL 14–18 shared memory**—with zero external cache servers or network hops.

---

## Architecture

```text
  SQL Backends (any session / connection)       Dynamic Background Worker
  ─────────────────────────────────────────       ─────────────────────────
  SELECT redis_set(...), redis_zrevrange(...)     pg_redis_sweeper_worker
                 │                                           │
                 ▼                                           ▼
     ┌──────────────────────────────────────────────────────────────┐
     │   PostgreSQL Named LWLock Tranche ("pg_redis_locks", 20)     │
     │   • Locks 0..15  : 16 independent KV shards (256 keys each)  │
     │   • Lock  16     : Hash pool (2,048 fields)                  │
     │   • Lock  17     : Lists / Ring-buffer queues (32 × 128)     │
     │   • Lock  18     : Sets (1,024) & Sorted Sets (1,024)        │
     │   • Lock  19     : Bounded Event Streams (16 × 128)          │
     └──────────────────────────┬───────────────────────────────────┘
                                │
                                ▼
     ┌──────────────────────────────────────────────────────────────┐
     │   POD Shared Memory ("pg_redis_cache_state", ~3.5 MB)        │
     │   + Lock-free pg_atomic_uint64 metrics (hits, misses, LRU)   │
     │   + Transactional Pub/Sub via PostgreSQL Async_Notify        │
     └──────────────────────────────────────────────────────────────┘
```

- **Zero network round-trips:** reads/writes execute in-process at shared-memory speed protected by sharded PostgreSQL `LWLock`s (`lwShared` / `lwExclusive`).
- **Two-tier expiration:** lazy eviction on key access + an optional asynchronous background TTL sweeper (`pg_redis_sweeper_worker`).
- **ACID integration:** triggers and `PL/pgSQL` functions can invalidate keys on SQL `UPDATE`/`DELETE`, and `redis_publish()` leverages `LISTEN`/`NOTIFY` so notifications only fire when a transaction `COMMIT`s.

---

## Command Reference

### Key-Value Strings, TTL & LRU
| Redis Equivalent | SQL Signature | Notes |
|---|---|---|
| `PING` | `redis_ping(msg text DEFAULT 'PONG') -> text` | Health check |
| `SET` / `SET NX` / `SET XX` | `redis_set(key text, val text, ttl_ms int8 DEFAULT 0, mode text DEFAULT '') -> bool` | TTL in ms; `mode`: `''`, `'NX'`, `'XX'` |
| `GET` | `redis_get(key text) -> text` | Returns `NULL` if missing/expired; updates LRU |
| `GETSET` | `redis_getset(key text, val text, ttl_ms int8 DEFAULT 0) -> text` | Atomic swap returning old value |
| `MSET` / `MGET` | `redis_mset(keys text[], vals text[], ttl_ms int8 DEFAULT 0) -> int4` / `redis_mget(keys text[]) -> SETOF text` | Batch set/get |
| `DEL` / `EXISTS` | `redis_del(key text) -> bool` / `redis_exists(key text) -> bool` | Key deletion & existence check |
| `PEXPIRE` / `PERSIST` | `redis_expire(key text, ttl_ms int8) -> bool` / `redis_persist(key text) -> bool` | Expiration control |
| `PTTL` / `TTL` | `redis_pttl(key text) -> int8` / `redis_ttl(key text) -> int8` | `-2` missing, `-1` persistent, `>= 0` remaining |
| `KEYS` | `redis_keys(pattern text DEFAULT '*') -> SETOF text` | Glob matching (`*`, `?`), sorted |
| `CLUSTER KEYSLOT` | `redis_key_shard(key text) -> int4` | Inspects shard `0..15` |

### Counters, Rate Limiters & Distributed Locks
| Use Case | SQL Signature | Notes |
|---|---|---|
| `INCR` / `DECR` / `INCRBY` / `DECRBY` | `redis_incr(key, ttl_ms DEFAULT 0)`, `redis_incrby(key, delta, ttl_ms DEFAULT 0)`, `redis_decr(key)`, `redis_decrby(key, delta)` | Atomic 64-bit integer operations |
| Fixed-Window Rate Limit | `redis_rate_limit(key text, max_requests int8, window_ms int8) -> bool` | Allows `max_requests` per window |
| Token Bucket | `redis_token_bucket(key text, capacity int8, refill_per_sec int8, cost int8 DEFAULT 1) -> bool` | Smooth sub-second refill |
| Lease Lock (`SET NX PX`) | `redis_lock(resource text, owner text, ttl_ms int8) -> bool` | Acquires lease if free/expired |
| Lease Renew / Unlock | `redis_lock_renew(resource, owner, ttl_ms) -> bool` / `redis_unlock(resource, owner) -> bool` | Owner-verified compare-and-update/delete |

### Hashes, Lists, Sets & Sorted Sets
| Structure | SQL Functions |
|---|---|
| **Hashes** | `redis_hset`, `redis_hget`, `redis_hdel`, `redis_hexists`, `redis_hincrby`, `redis_hlen`, `redis_hgetall(key)` |
| **Lists / Queues** | `redis_lpush`, `redis_rpush`, `redis_lpop`, `redis_rpop`, `redis_llen`, `redis_lrange(key, start_idx, stop_idx)` |
| **Sets** | `redis_sadd`, `redis_srem`, `redis_sismember`, `redis_scard`, `redis_smembers(key)` |
| **Sorted Sets** | `redis_zadd`, `redis_zincrby`, `redis_zscore`, `redis_zrem`, `redis_zcard`, `redis_zrank(key, member, desc_order DEFAULT false)`, `redis_zrange`, `redis_zrevrange` |

### Streams, Pub/Sub & Operations
| Feature | SQL Functions |
|---|---|
| **Streams** (`MAXLEN = 128`) | `redis_xadd(stream, payload) -> text`, `redis_xlen(stream) -> int4`, `redis_xrange(stream, limit_count DEFAULT 100)` |
| **Transactional Pub/Sub** | `redis_publish(channel, payload) -> int8` (pairs with SQL `LISTEN <channel>`) |
| **Background Sweeper** | `redis_start_sweeper() -> int4`, `redis_stop_sweeper() -> bool`, `redis_sweeper_status() -> text`, `redis_sweep_expired() -> int8` |
| **Admin / Observability** | `redis_flushall() -> text`, `redis_stats() -> redis_stats_row`, `redis_info() -> text` |

---

## Configuration GUCs

Registered with `reserveGucPrefix("pg_redis")`:

| GUC | Default | Range | Context | Description |
|---|---:|---|---|---|
| `pg_redis.max_keys_per_shard` | `256` | `1..256` | `SUSET` | Max keys per shard before LRU eviction runs |
| `pg_redis.default_ttl_ms` | `0` | `0..86400000` | `USERSET` | Default TTL (ms) when `ttl_ms = 0` (`0` = no expiry) |
| `pg_redis.sweeper_interval_ms` | `50` | `20..60000` | `SUSET` | Background TTL sweeper interval (ms) |

---

## Build, Security Audit & Test Instructions

### Prerequisites
- `pgxtool` (`v0.33.0+`) and Nim (`2.0+`)
- PostgreSQL server development headers (`pg_config`) for local builds
- Docker (with `pgxcrown:14`–`18` images or GHCR access) for isolated regression tests

### 1. Build the Extension
```bash
cd examples/pg_redis_cache
pgxtool build-extension .
```
This compiles `pg_redis_cache.so` and generates `pg_redis_cache.control`, `pg_redis_cache--0.1.0.sql`, `pg_redis_cache.functions.json`, `pg_redis_cache.integrity.json`, and `src/install.sh`.

### 2. Run Security v2 & Integrity Audit
```bash
pgxtool verify .
```

### 3. Run Automated Regression Tests (Docker)
Because `tests/preload` is present, `pgxtool test` automatically adds `pg_redis_cache` to `shared_preload_libraries` and restarts PostgreSQL inside the container before executing `tests/sql/*.sql`:

```bash
# Single PostgreSQL version
pgxtool test . --pg 18

# Full PostgreSQL 14-18 matrix
pgxtool test . --all
```

### 4. Manual Installation & Local `psql` Setup
```bash
sudo ./src/install.sh
```
Enable preloading in `postgresql.conf` (or via `ALTER SYSTEM`), restart PostgreSQL, and create the extension:
```sql
ALTER SYSTEM SET shared_preload_libraries = 'pg_redis_cache';
-- Restart PostgreSQL server, then:
CREATE EXTENSION pg_redis_cache;
```

### 5. Run the 9 Standalone Use-Case Examples
Once `CREATE EXTENSION pg_redis_cache;` is installed on a database with `shared_preload_libraries = 'pg_redis_cache'`:
```bash
psql -d postgres -v ON_ERROR_STOP=1 -f examples/01_kv_cache_and_ttl.sql
psql -d postgres -v ON_ERROR_STOP=1 -f examples/02_counters_and_rate_limiter.sql
psql -d postgres -v ON_ERROR_STOP=1 -f examples/03_distributed_locks.sql
psql -d postgres -v ON_ERROR_STOP=1 -f examples/04_sessions_and_hashes.sql
psql -d postgres -v ON_ERROR_STOP=1 -f examples/05_queues_and_sets.sql
psql -d postgres -v ON_ERROR_STOP=1 -f examples/06_leaderboards_sorted_sets.sql
psql -d postgres -v ON_ERROR_STOP=1 -f examples/07_streams_and_pubsub.sql
psql -d postgres -v ON_ERROR_STOP=1 -f examples/08_cache_aside_and_tx_invalidation.sql
psql -d postgres -v ON_ERROR_STOP=1 -f examples/09_hybrid_persistence_snapshot.sql
```

---

## Honest Scope vs. Standalone Redis

This example showcases how far PostgreSQL shared memory can go with `pgxcrown`, while remaining transparent about architectural trade-offs:

- **Fixed-capacity POD memory (~3.5 MB):** Static PostgreSQL shared memory uses fixed-size POD structs (`4,096` KV slots, `2,048` hash fields, `32` lists × `128`, `1,024` set/zset items, `16` streams × `128`). Real production workloads requiring dynamic gigabyte caches should use `dsm_segment` + `shm_toc` or larger tuned capacities.
- **Volatile across server restarts (with optional SQL snapshot/write-through):** Shared memory resets on PostgreSQL restart rather than shipping a built-in RDB/AOF binary format; when durability is needed, [`examples/09_hybrid_persistence_snapshot.sql`](examples/09_hybrid_persistence_snapshot.sql) demonstrates snapshotting live keys/TTLs/leaderboards and write-through persistence backed by WAL-logged PostgreSQL tables.
- **Single-node / SQL interface:** Accessed via PostgreSQL SQL queries rather than Redis's RESP TCP wire protocol or multi-node Redis Cluster replication.
- **Unique PostgreSQL advantage:** Zero serialization/network hop from SQL, triggers, and `PL/pgSQL`, plus ACID transactional `LISTEN`/`NOTIFY` and immediate trigger-driven cache invalidation.
