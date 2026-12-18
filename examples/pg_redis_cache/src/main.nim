import pgxcrown
import std/[options, strutils]
import ./store
import ./kv_ops
import ./counters_and_locks
import ./structures
import ./pubsub_and_streams

pgxExtension:
  version = "0.1.0"
  comment = "In-memory Redis-like cache and data structures in PostgreSQL shared memory"
  relocatable = true
  trusted = false

proc onRedisShmemRequest() =
  requestShmemSpace[PgRedisShmem](1024.csize_t)
  requestNamedTranche(REDIS_TRANCHE_NAME, REDIS_NUM_LOCKS)

proc onRedisShmemStartup() =
  let (st, _) = initShmemStruct[PgRedisShmem](REDIS_SHMEM_NAME, initRedisShmemCb)
  gRedisState = st

proc pg_redis_init*() {.pgxInit.} =
  gMaxKeysPerShard = defineGucInt(
    "pg_redis.max_keys_per_shard",
    "Maximum keys per KV shard before LRU eviction triggers",
    "Per-shard capacity limit (1..256) used to demonstrate deterministic LRU eviction across 16 shards",
    bootValue = KV_SHARD_CAP,
    minVal = 1,
    maxVal = KV_SHARD_CAP,
    context = gcSuset
  )
  gDefaultTtlMs = defineGucInt(
    "pg_redis.default_ttl_ms",
    "Default TTL in milliseconds applied when ttl_ms = 0",
    "0 disables automatic expiration unless ttl_ms > 0 is passed explicitly",
    bootValue = 0,
    minVal = 0,
    maxVal = 86_400_000,
    context = gcUserset
  )
  gSweeperIntervalMs = defineGucInt(
    "pg_redis.sweeper_interval_ms",
    "Background TTL sweeper tick interval in milliseconds",
    "Polling sleep duration for pg_redis_sweeper_worker between expiration sweeps",
    bootValue = 50,
    minVal = 20,
    maxVal = 60_000,
    context = gcSuset
  )
  reserveGucPrefix("pg_redis")

  if isSharedPreloadInProgress():
    installShmemHooks(onRedisShmemRequest, onRedisShmemStartup)
  else:
    pgWarning("pg_redis_cache is not loaded via shared_preload_libraries; shared-memory cache calls will fail until preloaded and restarted")

# =============================================================================
# Background TTL Sweeper Worker
# =============================================================================

proc pg_redis_sweeper_worker*() {.pgxWorker.} =
  ## Background worker periodically purging expired KV and Hash entries.
  workerInit("postgres")
  let st = ensureRedisState()
  let tickMs =
    if gSweeperIntervalMs.isInitialized():
      max(20, int(gSweeperIntervalMs.get()))
    else:
      50
  runWorkerLoop(intervalMs = tickMs):
    workerActivity("pg_redis_sweeper_worker sweep"):
      discard (addr st.sweeperRuns).addFetch(1'i64)
      discard sweepAllExpired(st)

proc redis_start_sweeper*(): int32 {.volatile.} =
  ## Starts the dynamic background TTL sweeper worker and returns its PID (or -1).
  discard ensureRedisState()
  let cfg = bgWorker("pg_redis_sweeper_worker"):
    library "pg_redis_cache"
    entrypoint "pg_redis_sweeper_worker"
    database "postgres"
    restart 30
  let handle = registerDynamicWorker(cfg)
  if handle.isSome:
    let (status, pid) = handle.get.waitForStartup()
    if status == bgwStarted:
      trackWorkerStarted("pg_redis_sweeper_worker", pid)
      return pid.int32
  -1'i32

proc redis_stop_sweeper*(): bool {.volatile.} =
  ## Stops the dynamic background TTL sweeper worker if running.
  stopWorkerByName("pg_redis_sweeper_worker")

proc redis_sweeper_status*(): string {.volatile.} =
  ## Returns the live status of the background TTL sweeper ('running', 'stopped', 'not_registered').
  getWorkerStatusByName("pg_redis_sweeper_worker")

# =============================================================================
# Admin & Observability Commands
# =============================================================================

proc redis_ping*(msg: string = "PONG"): string {.volatile.} =
  ## Returns msg ("PONG" by default) as a basic connectivity check.
  msg

proc redis_sweep_expired*(): int64 {.volatile.} =
  ## Synchronously sweeps expired KV and Hash entries and returns the purged count.
  sweepAllExpired(ensureRedisState())

proc redis_flushall*(): string {.volatile.} =
  ## Clears all KV shards, hashes, lists, sets, sorted sets, streams, and counters.
  let st = ensureRedisState()

  for sIdx in 0 ..< REDIS_SHARDS:
    withLock(redisLock(sIdx), lwExclusive):
      let shard = addr st.shards[sIdx]
      for i in 0 ..< KV_SHARD_CAP:
        clearKvEntry(shard.entries[i])
      shard.liveCount = 0'u32

  withLock(redisLock(LOCK_HASH), lwExclusive):
    for i in 0 ..< HASH_SLOTS:
      st.hashes[i].state = KV_EMPTY
      st.hashes[i].key.len = 0
      st.hashes[i].field.len = 0
      st.hashes[i].val.len = 0
      st.hashes[i].keyHash = 0'u64
      st.hashes[i].expiresAtMs = 0'i64

  withLock(redisLock(LOCK_LIST), lwExclusive):
    for i in 0 ..< LIST_MAX_QUEUES:
      st.lists[i].active = KV_EMPTY
      st.lists[i].name.len = 0
      st.lists[i].nameHash = 0'u64
      st.lists[i].head = 0'u32
      st.lists[i].count = 0'u32

  withLock(redisLock(LOCK_SET_ZSET), lwExclusive):
    for i in 0 ..< SET_SLOTS:
      st.setsPool[i].state = KV_EMPTY
      st.setsPool[i].key.len = 0
      st.setsPool[i].member.len = 0
      st.setsPool[i].keyHash = 0'u64
    for i in 0 ..< ZSET_SLOTS:
      st.zsets[i].state = KV_EMPTY
      st.zsets[i].key.len = 0
      st.zsets[i].member.len = 0
      st.zsets[i].keyHash = 0'u64
      st.zsets[i].score = 0.0

  withLock(redisLock(LOCK_STREAM_PUBSUB), lwExclusive):
    for i in 0 ..< STREAM_MAX:
      st.streams[i].active = KV_EMPTY
      st.streams[i].name.len = 0
      st.streams[i].nameHash = 0'u64
      st.streams[i].head = 0'u32
      st.streams[i].count = 0'u32
      st.streams[i].totalAdded = 0'u64
      st.streams[i].lastMs = 0'i64
      st.streams[i].lastSeq = 0'u32

  (addr st.hits).store(0'u64)
  (addr st.misses).store(0'u64)
  (addr st.sets).store(0'u64)
  (addr st.dels).store(0'u64)
  (addr st.evictions).store(0'u64)
  (addr st.expirations).store(0'u64)
  (addr st.sweeperRuns).store(0'u64)
  (addr st.publishedMsgs).store(0'u64)
  (addr st.lruClock).store(0'u64)
  "OK"

proc collectRedisStats(): redis_stats_row {.noSql.} =
  let st = ensureRedisState()
  let now = nowMs()

  var activeKeys = 0'i64
  for sIdx in 0 ..< REDIS_SHARDS:
    withLock(redisLock(sIdx), lwShared):
      let shard = addr st.shards[sIdx]
      for i in 0 ..< KV_SHARD_CAP:
        if shard.entries[i].state == KV_OCCUPIED and not isExpired(shard.entries[i].expiresAtMs, now):
          inc activeKeys

  var activeHashes = 0'i64
  withLock(redisLock(LOCK_HASH), lwShared):
    for i in 0 ..< HASH_SLOTS:
      if st.hashes[i].state == KV_OCCUPIED and not isExpired(st.hashes[i].expiresAtMs, now):
        inc activeHashes

  var activeLists = 0'i64
  withLock(redisLock(LOCK_LIST), lwShared):
    for i in 0 ..< LIST_MAX_QUEUES:
      if st.lists[i].active == KV_OCCUPIED and st.lists[i].count > 0'u32:
        inc activeLists

  var activeSets = 0'i64
  var activeZSets = 0'i64
  withLock(redisLock(LOCK_SET_ZSET), lwShared):
    for i in 0 ..< SET_SLOTS:
      if st.setsPool[i].state == KV_OCCUPIED:
        inc activeSets
    for i in 0 ..< ZSET_SLOTS:
      if st.zsets[i].state == KV_OCCUPIED:
        inc activeZSets

  var activeStreamEntries = 0'i64
  withLock(redisLock(LOCK_STREAM_PUBSUB), lwShared):
    for i in 0 ..< STREAM_MAX:
      if st.streams[i].active == KV_OCCUPIED:
        activeStreamEntries += int64(st.streams[i].count)

  redis_stats_row(
    hits: int64((addr st.hits).load()),
    misses: int64((addr st.misses).load()),
    sets: int64((addr st.sets).load()),
    dels: int64((addr st.dels).load()),
    evictions: int64((addr st.evictions).load()),
    expirations: int64((addr st.expirations).load()),
    sweeper_runs: int64((addr st.sweeperRuns).load()),
    published_msgs: int64((addr st.publishedMsgs).load()),
    active_keys: activeKeys,
    active_hash_fields: activeHashes,
    active_lists: activeLists,
    active_set_members: activeSets,
    active_zset_members: activeZSets,
    active_stream_entries: activeStreamEntries
  )

proc redis_stats*(): redis_stats_row {.volatile.} =
  ## Returns live shared-memory counters and active entry counts across all structures.
  collectRedisStats()

proc redis_info*(): string {.volatile.} =
  ## Returns a human-readable Redis-style INFO report for the shared-memory cache.
  let s = collectRedisStats()
  let totalReads = s.hits + s.misses
  let hitRatio =
    if totalReads > 0'i64:
      formatFloat((float64(s.hits) * 100.0) / float64(totalReads), ffDecimal, 2)
    else:
      "0.00"
  [
    "# Server",
    "pg_redis_cache_version:0.1.0",
    "kv_shards:" & $REDIS_SHARDS,
    "kv_shard_capacity:" & $KV_SHARD_CAP,
    "max_keys_per_shard:" & $maxShardLimit(),
    "default_ttl_ms:" & $defaultTtlMs(),
    "# Stats",
    "hits:" & $s.hits,
    "misses:" & $s.misses,
    "hit_ratio_pct:" & hitRatio,
    "sets:" & $s.sets,
    "dels:" & $s.dels,
    "evictions:" & $s.evictions,
    "expirations:" & $s.expirations,
    "sweeper_runs:" & $s.sweeper_runs,
    "published_msgs:" & $s.published_msgs,
    "# Keyspace",
    "active_keys:" & $s.active_keys,
    "active_hash_fields:" & $s.active_hash_fields,
    "active_lists:" & $s.active_lists,
    "active_set_members:" & $s.active_set_members,
    "active_zset_members:" & $s.active_zset_members,
    "active_stream_entries:" & $s.active_stream_entries
  ].join("\n")
