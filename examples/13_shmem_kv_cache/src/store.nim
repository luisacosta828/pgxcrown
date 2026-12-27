## Shared-memory POD layout (`KvCacheShmem`), 20-lock `LWLock` tranche indices,
## exported SQL row composites, and internal hashing/clock/LRU helpers.
## See Lesson 10 for `{.pgxShmem.}` and `requestNamedTranche` fundamentals.

import pgxcrown

const
  KV_SHMEM_NAME* = "kv_cache_shmem_state"
  KV_TRANCHE_NAME* = "kv_cache_locks"

  KV_SHARDS* = 16
  LOCK_HASH* = 16
  LOCK_LIST* = 17
  LOCK_SET_ZSET* = 18
  LOCK_STREAM_PUBSUB* = 19
  KV_NUM_LOCKS* = 20

  KV_SHARD_CAP* = 256
  KV_EMPTY* = 0'u8
  KV_OCCUPIED* = 1'u8

  KIND_STRING* = 0'u8
  KIND_INT* = 1'u8
  KIND_LOCK* = 2'u8
  KIND_BUCKET* = 3'u8

  HASH_SLOTS* = 2048
  LIST_MAX_QUEUES* = 32
  LIST_CAP* = 128
  SET_SLOTS* = 1024
  ZSET_SLOTS* = 1024
  STREAM_MAX* = 16
  STREAM_CAP* = 128

type
  KvEntry* {.pgxShmem, bycopy.} = object
    key*: FixedString[96]
    val*: FixedString[256]
    expiresAtMs*: int64
    lastAccessSeq*: uint64
    hash*: uint64
    intVal*: int64
    auxVal*: int64
    state*: uint8
    kind*: uint8
    pad*: array[6, uint8]

  KvShard* {.pgxShmem, bycopy.} = object
    liveCount*: uint32
    pad*: uint32
    entries*: array[KV_SHARD_CAP, KvEntry]

  HashEntry* {.pgxShmem, bycopy.} = object
    key*: FixedString[64]
    field*: FixedString[64]
    val*: FixedString[128]
    keyHash*: uint64
    expiresAtMs*: int64
    state*: uint8
    pad*: array[7, uint8]

  ListQueue* {.pgxShmem, bycopy.} = object
    name*: FixedString[64]
    nameHash*: uint64
    head*: uint32
    count*: uint32
    active*: uint8
    pad*: array[7, uint8]
    items*: array[LIST_CAP, FixedString[128]]

  SetEntry* {.pgxShmem, bycopy.} = object
    key*: FixedString[64]
    member*: FixedString[96]
    keyHash*: uint64
    state*: uint8
    pad*: array[7, uint8]

  ZSetEntry* {.pgxShmem, bycopy.} = object
    key*: FixedString[64]
    member*: FixedString[64]
    keyHash*: uint64
    score*: float64
    state*: uint8
    pad*: array[7, uint8]

  StreamEntry* {.pgxShmem, bycopy.} = object
    idMs*: int64
    idSeq*: uint32
    pad*: uint32
    payload*: FixedString[160]

  StreamQueue* {.pgxShmem, bycopy.} = object
    name*: FixedString[64]
    nameHash*: uint64
    head*: uint32
    count*: uint32
    totalAdded*: uint64
    lastMs*: int64
    lastSeq*: uint32
    active*: uint8
    pad*: array[3, uint8]
    entries*: array[STREAM_CAP, StreamEntry]

  KvCacheShmem* {.pgxShmem, bycopy.} = object
    hits*: pg_atomic_uint64
    misses*: pg_atomic_uint64
    sets*: pg_atomic_uint64
    dels*: pg_atomic_uint64
    evictions*: pg_atomic_uint64
    expirations*: pg_atomic_uint64
    sweeperRuns*: pg_atomic_uint64
    publishedMsgs*: pg_atomic_uint64
    lruClock*: pg_atomic_uint64
    startedAtMs*: int64
    shards*: array[KV_SHARDS, KvShard]
    hashes*: array[HASH_SLOTS, HashEntry]
    lists*: array[LIST_MAX_QUEUES, ListQueue]
    setsPool*: array[SET_SLOTS, SetEntry]
    zsets*: array[ZSET_SLOTS, ZSetEntry]
    streams*: array[STREAM_MAX, StreamQueue]

  # Exported SQL composite return types
  kv_entry_row* = object
    field*: string
    value*: string

  kv_zset_row* = object
    member*: string
    score*: float64
    rank*: int32

  kv_stream_row* = object
    entry_id*: string
    payload*: string

  kv_stats_row* = object
    hits*: int64
    misses*: int64
    sets*: int64
    dels*: int64
    evictions*: int64
    expirations*: int64
    sweeper_runs*: int64
    published_msgs*: int64
    active_keys*: int64
    active_hash_fields*: int64
    active_lists*: int64
    active_set_members*: int64
    active_zset_members*: int64
    active_stream_entries*: int64

var
  gKvState* {.global.}: ptr KvCacheShmem = nil
  gMaxKeysPerShard*: GucVar[int32]
  gDefaultTtlMs*: GucVar[int32]
  gSweeperIntervalMs*: GucVar[int32]

proc fnv1a64*(s: string): uint64 {.noSql, inline.} =
  var h = 0xcbf29ce484222325'u64
  for ch in s:
    h = h xor uint64(ord(ch))
    h = h * 0x100000001b3'u64
  h

proc shardIndex*(h: uint64): int {.noSql, inline.} =
  int(h and uint64(KV_SHARDS - 1))

proc nowMs*(): int64 {.noSql, inline.} =
  pgxCurrentTimeMs()

proc fixedEq*[N: static int](fs: FixedString[N], s: string): bool {.noSql, inline.} =
  if int(fs.len) != s.len:
    return false
  if s.len == 0:
    return true
  equalMem(unsafeAddr fs.data[0], unsafeAddr s[0], s.len)

proc isExpired*(expiresAtMs: int64, now: int64): bool {.noSql, inline.} =
  expiresAtMs > 0'i64 and now >= expiresAtMs

proc nextLruSeq*(st: ptr KvCacheShmem): uint64 {.noSql, inline.} =
  (addr st.lruClock).addFetch(1'i64)

proc validateKey*(key: string, maxLen: int, label: string) {.noSql.} =
  if key.len == 0:
    raise newException(ValueError, label & " must not be empty")
  if key.len >= maxLen:
    raise newException(ValueError, label & " length (" & $key.len & ") exceeds max " & $(maxLen - 1) & " bytes")

proc validateVal*(val: string, maxLen: int, label: string) {.noSql.} =
  if val.len >= maxLen:
    raise newException(ValueError, label & " length (" & $val.len & ") exceeds max " & $(maxLen - 1) & " bytes")

proc initKvShmemCb*(s: ptr KvCacheShmem) {.noSql.} =
  (addr s.hits).init(0'u64)
  (addr s.misses).init(0'u64)
  (addr s.sets).init(0'u64)
  (addr s.dels).init(0'u64)
  (addr s.evictions).init(0'u64)
  (addr s.expirations).init(0'u64)
  (addr s.sweeperRuns).init(0'u64)
  (addr s.publishedMsgs).init(0'u64)
  (addr s.lruClock).init(0'u64)
  s.startedAtMs = nowMs()

proc requireTranche*(): LWLockTranche {.noSql.} =
  let tr = getNamedTranche(KV_TRANCHE_NAME)
  if tr == nil:
    raise newException(
      ValueError,
      "13_shmem_kv_cache requires shared_preload_libraries = '13_shmem_kv_cache' and a PostgreSQL restart"
    )
  tr

proc kvLock*(idx: int): ptr LWLock {.noSql, inline.} =
  requireTranche()[idx]

proc ensureKvState*(): ptr KvCacheShmem {.noSql.} =
  discard requireTranche()
  if gKvState == nil:
    let (st, _) = initShmemStruct[KvCacheShmem](KV_SHMEM_NAME, initKvShmemCb)
    gKvState = st
  gKvState

proc maxShardLimit*(): uint32 {.noSql, inline.} =
  if not gMaxKeysPerShard.isInitialized():
    return uint32(KV_SHARD_CAP)
  let raw = gMaxKeysPerShard.get()
  if raw < 1'i32:
    return 1'u32
  if raw > int32(KV_SHARD_CAP):
    return uint32(KV_SHARD_CAP)
  uint32(raw)

proc defaultTtlMs*(): int64 {.noSql, inline.} =
  if not gDefaultTtlMs.isInitialized():
    return 0'i64
  let raw = gDefaultTtlMs.get()
  if raw <= 0'i32:
    return 0'i64
  int64(raw)

proc clearKvEntry*(e: var KvEntry) {.noSql, inline.} =
  e.state = KV_EMPTY
  e.kind = KIND_STRING
  e.key.len = 0
  e.key.data[0] = '\0'
  e.val.len = 0
  e.val.data[0] = '\0'
  e.expiresAtMs = 0'i64
  e.lastAccessSeq = 0'u64
  e.hash = 0'u64
  e.intVal = 0'i64
  e.auxVal = 0'i64

proc findKvSlot*(
  st: ptr KvCacheShmem,
  shardIdx: int,
  h: uint64,
  key: string,
  now: int64,
  reclaimExpired: bool
): tuple[found: int, firstFree: int] {.noSql.} =
  var found = -1
  var firstFree = -1
  let shard = addr st.shards[shardIdx]
  for i in 0 ..< KV_SHARD_CAP:
    if shard.entries[i].state == KV_EMPTY:
      if firstFree < 0:
        firstFree = i
    else:
      if isExpired(shard.entries[i].expiresAtMs, now):
        if reclaimExpired:
          clearKvEntry(shard.entries[i])
          if shard.liveCount > 0'u32:
            dec shard.liveCount
          discard (addr st.expirations).addFetch(1'i64)
          if firstFree < 0:
            firstFree = i
      elif shard.entries[i].hash == h and fixedEq(shard.entries[i].key, key):
        found = i
        break
  (found: found, firstFree: firstFree)

proc evictLruIfNeeded*(st: ptr KvCacheShmem, shardIdx: int, now: int64): int {.noSql.} =
  let limit = maxShardLimit()
  let shard = addr st.shards[shardIdx]
  var freedSlot = -1

  # Reclaim any remaining expired slots before evicting live LRU keys.
  if shard.liveCount >= limit:
    for i in 0 ..< KV_SHARD_CAP:
      if shard.entries[i].state == KV_OCCUPIED and isExpired(shard.entries[i].expiresAtMs, now):
        clearKvEntry(shard.entries[i])
        if shard.liveCount > 0'u32:
          dec shard.liveCount
        discard (addr st.expirations).addFetch(1'i64)
        if freedSlot < 0:
          freedSlot = i

  while shard.liveCount >= limit:
    var victimIdx = -1
    var minSeq = uint64.high
    for i in 0 ..< KV_SHARD_CAP:
      if shard.entries[i].state == KV_OCCUPIED:
        if victimIdx < 0 or shard.entries[i].lastAccessSeq < minSeq:
          minSeq = shard.entries[i].lastAccessSeq
          victimIdx = i
    if victimIdx < 0:
      break
    clearKvEntry(shard.entries[victimIdx])
    if shard.liveCount > 0'u32:
      dec shard.liveCount
    discard (addr st.evictions).addFetch(1'i64)
    freedSlot = victimIdx

  freedSlot

proc globMatch*(pattern, text: string): bool {.noSql.} =
  var pi = 0
  var ti = 0
  var starIdx = -1
  var matchIdx = 0
  while ti < text.len:
    if pi < pattern.len and (pattern[pi] == '?' or pattern[pi] == text[ti]):
      inc pi
      inc ti
    elif pi < pattern.len and pattern[pi] == '*':
      starIdx = pi
      matchIdx = ti
      inc pi
    elif starIdx != -1:
      pi = starIdx + 1
      inc matchIdx
      ti = matchIdx
    else:
      return false
  while pi < pattern.len and pattern[pi] == '*':
    inc pi
  pi == pattern.len

proc sortStrings*(a: var seq[string]) {.noSql.} =
  const gaps = [701, 301, 132, 57, 23, 10, 4, 1]
  for g in gaps:
    for i in g ..< a.len:
      var tmp = move(a[i])
      var j = i
      while j >= g and cmp(a[j - g], tmp) > 0:
        a[j] = move(a[j - g])
        j -= g
      a[j] = move(tmp)

proc sortKvRows*(a: var seq[kv_entry_row]) {.noSql.} =
  const gaps = [701, 301, 132, 57, 23, 10, 4, 1]
  for g in gaps:
    for i in g ..< a.len:
      var tmp = move(a[i])
      var j = i
      while j >= g and cmp(a[j - g].field, tmp.field) > 0:
        a[j] = move(a[j - g])
        j -= g
      a[j] = move(tmp)

proc cmpZSetRows*(a, b: kv_zset_row, descOrder: bool): int {.noSql, inline.} =
  if a.score < b.score:
    return if descOrder: 1 else: -1
  if a.score > b.score:
    return if descOrder: -1 else: 1
  cmp(a.member, b.member)

proc sortZSetRows*(a: var seq[kv_zset_row], descOrder: bool) {.noSql.} =
  const gaps = [701, 301, 132, 57, 23, 10, 4, 1]
  for g in gaps:
    for i in g ..< a.len:
      var tmp = move(a[i])
      var j = i
      while j >= g and cmpZSetRows(a[j - g], tmp, descOrder) > 0:
        a[j] = move(a[j - g])
        j -= g
      a[j] = move(tmp)

proc sweepAllExpired*(st: ptr KvCacheShmem): int64 {.noSql.} =
  let now = nowMs()
  var purged: int64 = 0
  for sIdx in 0 ..< KV_SHARDS:
    withLock(kvLock(sIdx), lwExclusive):
      let shard = addr st.shards[sIdx]
      for i in 0 ..< KV_SHARD_CAP:
        if shard.entries[i].state == KV_OCCUPIED and isExpired(shard.entries[i].expiresAtMs, now):
          clearKvEntry(shard.entries[i])
          if shard.liveCount > 0'u32:
            dec shard.liveCount
          discard (addr st.expirations).addFetch(1'i64)
          inc purged
  withLock(kvLock(LOCK_HASH), lwExclusive):
    for i in 0 ..< HASH_SLOTS:
      if st.hashes[i].state == KV_OCCUPIED and isExpired(st.hashes[i].expiresAtMs, now):
        st.hashes[i].state = KV_EMPTY
        st.hashes[i].key.len = 0
        st.hashes[i].field.len = 0
        st.hashes[i].val.len = 0
        st.hashes[i].expiresAtMs = 0'i64
        discard (addr st.expirations).addFetch(1'i64)
        inc purged
  purged
