# `13_shmem_kv_cache` — In-Memory Key-Value Cache in PostgreSQL Shared Memory

> [← Prev: 12 — Plugins & Custom Templates](../12_plugins_and_custom_templates/README.md) · [Examples Index](../README.md) · Capstone Complete

A self-contained capstone extension built with **Pgxcrown (Nim + C)** that brings core key-value data structures, TTL expiration, per-shard LRU eviction, rate limiting, distributed lease locks, bounded streams, and transactional Pub/Sub directly inside **PostgreSQL 14–18 shared memory**—with zero external cache servers or network hops.

---

## How This Capstone Integrates Lessons 01–12

| Module | Role | Builds on Lessons |
| :--- | :--- | :--- |
| [`src/main.nim`](src/main.nim) | `pgxExtension:` metadata, `pg_kv.*` GUCs, shared-memory hooks, dynamic background TTL sweeper, admin/stats UDFs | 01, 02, 03, 07, 10, 11 |
| [`src/store.nim`](src/store.nim) | Fixed-size POD `{.pgxShmem.}` structs, 20-lock `LWLock` tranche layout, row composites, sorting & clock helpers | 03, 07, 10 |
| [`src/kv_ops.nim`](src/kv_ops.nim) | Sharded key-value strings, `DEFAULT` params, `Option[T]` nulls, TTL/LRU eviction, streaming `SETOF` scans | 01, 02, 06, 10 |
| [`src/counters_and_locks.nim`](src/counters_and_locks.nim) | Atomic integer counters, fixed-window & token-bucket rate limiters, owner-checked lease locks | 01, 02, 10 |
| [`src/structures.nim`](src/structures.nim) | Shared-memory hashes, ring-buffer lists, sets, and sorted sets returning composite `SETOF` rows | 03, 06, 10 |
| [`src/pubsub_and_streams.nim`](src/pubsub_and_streams.nim) | Bounded event streams and transactional `Async_Notify` Pub/Sub integrated with PostgreSQL `LISTEN`/`NOTIFY` | 06, 09, 10 |

---

## Architecture

```text
  SQL Backends (any session / connection)       Dynamic Background Worker
  ─────────────────────────────────────────       ─────────────────────────
  SELECT kv_set(...), kv_zrevrange(...)     kv_cache_sweeper_worker
                 │                                           │
                 ▼                                           ▼
     ┌──────────────────────────────────────────────────────────────┐
     │   PostgreSQL Named LWLock Tranche ("kv_cache_locks", 20)     │
     │   • Locks 0..15  : 16 independent KV shards (256 keys each)  │
     │   • Lock  16     : Hash pool (2,048 fields)                  │
     │   • Lock  17     : Lists / Ring-buffer queues (32 × 128)     │
     │   • Lock  18     : Sets (1,024) & Sorted Sets (1,024)        │
     │   • Lock  19     : Bounded Event Streams (16 × 128)          │
     └──────────────────────────┬───────────────────────────────────┘
                                │
                                ▼
     ┌──────────────────────────────────────────────────────────────┐
     │   POD Shared Memory ("kv_cache_shmem_state", ~3.5 MB)        │
     │   + Lock-free pg_atomic_uint64 metrics (hits, misses, LRU)   │
     │   + Transactional Pub/Sub via PostgreSQL Async_Notify        │
     └──────────────────────────────────────────────────────────────┘
```

- **Zero network round-trips:** reads/writes execute in-process at shared-memory speed protected by sharded PostgreSQL `LWLock`s (`lwShared` / `lwExclusive`).
- **Two-tier expiration:** lazy eviction on key access + an optional asynchronous background TTL sweeper (`kv_cache_sweeper_worker`).
- **ACID integration:** triggers and `PL/pgSQL` functions can invalidate keys on SQL `UPDATE`/`DELETE`, and `kv_publish()` leverages `LISTEN`/`NOTIFY` so notifications only fire when a transaction `COMMIT`s.

---

## Command Reference

### Key-Value Strings, TTL & LRU
| Command Equivalent | SQL Signature | Notes |
|---|---|---|
| `PING` | `kv_ping(msg text DEFAULT 'PONG') -> text` | Health check |
| `SET` / `SET NX` / `SET XX` | `kv_set(key text, val text, ttl_ms int8 DEFAULT 0, mode text DEFAULT '') -> bool` | TTL in ms; `mode`: `''`, `'NX'`, `'XX'` |
| `GET` | `kv_get(key text) -> text` | Returns `NULL` if missing/expired; updates LRU |
| `GETSET` | `kv_getset(key text, val text, ttl_ms int8 DEFAULT 0) -> text` | Atomic swap returning old value |
| `MSET` / `MGET` | `kv_mset(keys text[], vals text[], ttl_ms int8 DEFAULT 0) -> int4` / `kv_mget(keys text[]) -> SETOF text` | Batch set/get |
| `DEL` / `EXISTS` | `kv_del(key text) -> bool` / `kv_exists(key text) -> bool` | Key deletion & existence check |
| `PEXPIRE` / `PERSIST` | `kv_expire(key text, ttl_ms int8) -> bool` / `kv_persist(key text) -> bool` | Expiration control |
| `PTTL` / `TTL` | `kv_pttl(key text) -> int8` / `kv_ttl(key text) -> int8` | `-2` missing, `-1` persistent, `>= 0` remaining |
| `KEYS` | `kv_keys(pattern text DEFAULT '*') -> SETOF text` | Glob matching (`*`, `?`), sorted |
| `CLUSTER KEYSLOT` | `kv_key_shard(key text) -> int4` | Inspects shard `0..15` |

### Counters, Rate Limiters & Distributed Locks
| Use Case | SQL Signature | Notes |
|---|---|---|
| `INCR` / `DECR` / `INCRBY` / `DECRBY` | `kv_incr(key, ttl_ms DEFAULT 0)`, `kv_incrby(key, delta, ttl_ms DEFAULT 0)`, `kv_decr(key)`, `kv_decrby(key, delta)` | Atomic 64-bit integer operations |
| Fixed-Window Rate Limit | `kv_rate_limit(key text, max_requests int8, window_ms int8) -> bool` | Allows `max_requests` per window |
| Token Bucket | `kv_token_bucket(key text, capacity int8, refill_per_sec int8, cost int8 DEFAULT 1) -> bool` | Smooth sub-second refill |
| Lease Lock (`SET NX PX`) | `kv_lock(resource text, owner text, ttl_ms int8) -> bool` | Acquires lease if free/expired |
| Lease Renew / Unlock | `kv_lock_renew(resource, owner, ttl_ms) -> bool` / `kv_unlock(resource, owner) -> bool` | Owner-verified compare-and-update/delete |

### Hashes, Lists, Sets & Sorted Sets
| Structure | SQL Functions |
|---|---|
| **Hashes** | `kv_hset`, `kv_hget`, `kv_hdel`, `kv_hexists`, `kv_hincrby`, `kv_hlen`, `kv_hgetall(key)` |
| **Lists / Queues** | `kv_lpush`, `kv_rpush`, `kv_lpop`, `kv_rpop`, `kv_llen`, `kv_lrange(key, start_idx, stop_idx)` |
| **Sets** | `kv_sadd`, `kv_srem`, `kv_sismember`, `kv_scard`, `kv_smembers(key)` |
| **Sorted Sets** | `kv_zadd`, `kv_zincrby`, `kv_zscore`, `kv_zrem`, `kv_zcard`, `kv_zrank(key, member, desc_order DEFAULT false)`, `kv_zrange`, `kv_zrevrange` |

### Streams, Pub/Sub & Operations
| Feature | SQL Functions |
|---|---|
| **Streams** (`MAXLEN = 128`) | `kv_xadd(stream, payload) -> text`, `kv_xlen(stream) -> int4`, `kv_xrange(stream, limit_count DEFAULT 100)` |
| **Transactional Pub/Sub** | `kv_publish(channel, payload) -> int8` (pairs with SQL `LISTEN <channel>`) |
| **Background Sweeper** | `kv_start_sweeper() -> int4`, `kv_stop_sweeper() -> bool`, `kv_sweeper_status() -> text`, `kv_sweep_expired() -> int8` |
| **Admin / Observability** | `kv_flushall() -> text`, `kv_stats() -> kv_stats_row`, `kv_info() -> text` |

---

## Configuration GUCs

Registered with `reserveGucPrefix("pg_kv")`:

| GUC | Default | Range | Context | Description |
|---|---:|---|---|---|
| `pg_kv.max_keys_per_shard` | `256` | `1..256` | `SUSET` | Max keys per shard before LRU eviction runs |
| `pg_kv.default_ttl_ms` | `0` | `0..86400000` | `USERSET` | Default TTL (ms) when `ttl_ms = 0` (`0` = no expiry) |
| `pg_kv.sweeper_interval_ms` | `50` | `20..60000` | `SUSET` | Background TTL sweeper interval (ms) |

---

## Build, Security Audit & Test Instructions

### Prerequisites
- `pgxtool` (`v0.33.0+`) and Nim (`2.0+`)
- PostgreSQL server development headers (`pg_config`) for local builds
- Docker (with `pgxcrown:14`–`18` images or GHCR access) for isolated regression tests

### 1. Build the Extension
```bash
cd examples/13_shmem_kv_cache
pgxtool build-extension .
```
This compiles `13_shmem_kv_cache.so` and generates `13_shmem_kv_cache.control`, `13_shmem_kv_cache--0.1.0.sql`, `13_shmem_kv_cache.functions.json`, `13_shmem_kv_cache.integrity.json`, and `src/install.sh`.

### 2. Run Security v2 & Integrity Audit
```bash
pgxtool verify .
```

### 3. Run Automated Regression Tests (Docker)
Because `tests/preload` is present, `pgxtool test` automatically adds `13_shmem_kv_cache` to `shared_preload_libraries` and restarts PostgreSQL inside the container before executing `tests/sql/*.sql`:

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
ALTER SYSTEM SET shared_preload_libraries = '13_shmem_kv_cache';
-- Restart PostgreSQL server, then:
CREATE EXTENSION "13_shmem_kv_cache";
```

### 5. Run the 9 Standalone Use-Case Examples
Once `CREATE EXTENSION "13_shmem_kv_cache";` is installed on a database with `shared_preload_libraries = '13_shmem_kv_cache'`:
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

## Honest Scope vs. Standalone Cache Servers

This capstone showcases how far PostgreSQL shared memory can go with `pgxcrown`, while remaining transparent about architectural trade-offs:

- **Fixed-capacity POD memory (~3.5 MB):** Static PostgreSQL shared memory uses fixed-size POD structs (`4,096` KV slots, `2,048` hash fields, `32` lists × `128`, `1,024` set/zset items, `16` streams × `128`). Real production workloads requiring dynamic gigabyte caches should use `dsm_segment` + `shm_toc` or larger tuned capacities.
- **Volatile across server restarts (with optional SQL snapshot/write-through):** Shared memory resets on PostgreSQL restart rather than shipping a built-in binary dump/WAL format; when durability is needed, [`examples/09_hybrid_persistence_snapshot.sql`](examples/09_hybrid_persistence_snapshot.sql) demonstrates snapshotting live keys/TTLs/leaderboards and write-through persistence backed by WAL-logged PostgreSQL tables.
- **Single-node / SQL interface:** Accessed via PostgreSQL SQL queries rather than external TCP wire protocols or multi-node cluster replication.
- **Unique PostgreSQL advantage:** Zero serialization/network hop from SQL, triggers, and `PL/pgSQL`, plus ACID transactional `LISTEN`/`NOTIFY` and immediate trigger-driven cache invalidation.
