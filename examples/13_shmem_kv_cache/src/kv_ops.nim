## Sharded key-value string operations with TTL expiration, NX/XX modes,
## per-shard LRU eviction, batch MSET/MGET, and glob key scanning (`SETOF`).
## Builds on Lessons 01, 02 (`DEFAULT`/`Option`), 06 (SRFs), and 10 (`LWLock`).

import pgxcrown
import std/[options, strutils]
import ./store

proc kv_key_shard*(key: string): int32 {.volatile.} =
  ## Returns the shard index (0..15) for a given key (useful for inspecting sharding / LRU).
  validateKey(key, 96, "key")
  int32(shardIndex(fnv1a64(key)))

proc kv_set*(key: string, val: string, ttlMs: int64 = 0, mode: string = ""): bool {.volatile.} =
  ## Sets a string key with optional TTL in milliseconds and mode ("" | "NX" | "XX").
  validateKey(key, 96, "key")
  validateVal(val, 256, "value")
  if ttlMs < 0'i64:
    raise newException(ValueError, "ttlMs must be >= 0")

  let normMode = mode.strip().toUpperAscii()
  if normMode notin ["", "NX", "XX"]:
    raise newException(ValueError, "mode must be '', 'NX', or 'XX'")

  let st = ensureKvState()
  let h = fnv1a64(key)
  let sIdx = shardIndex(h)
  let now = nowMs()
  let effTtl = if ttlMs > 0'i64: ttlMs else: defaultTtlMs()
  let expiresAt = if effTtl > 0'i64: now + effTtl else: 0'i64

  var written = false
  withLock(kvLock(sIdx), lwExclusive):
    let shard = addr st.shards[sIdx]
    let (found, firstFree) = findKvSlot(st, sIdx, h, key, now, reclaimExpired = true)
    if found >= 0:
      if normMode != "NX":
        let entry = addr shard.entries[found]
        entry.kind = KIND_STRING
        entry.val.setStr(val)
        entry.intVal = 0'i64
        entry.auxVal = 0'i64
        entry.expiresAtMs = expiresAt
        entry.lastAccessSeq = nextLruSeq(st)
        discard (addr st.sets).addFetch(1'i64)
        written = true
    elif normMode != "XX":
      var slot = firstFree
      if shard.liveCount >= maxShardLimit() or slot < 0:
        let evicted = evictLruIfNeeded(st, sIdx, now)
        if slot < 0:
          slot = evicted
        if slot < 0:
          for i in 0 ..< KV_SHARD_CAP:
            if shard.entries[i].state == KV_EMPTY:
              slot = i
              break
      if slot < 0:
        raise newException(ValueError, "KV shard " & $sIdx & " is full")
      let entry = addr shard.entries[slot]
      entry.state = KV_OCCUPIED
      entry.kind = KIND_STRING
      entry.hash = h
      entry.key.setStr(key)
      entry.val.setStr(val)
      entry.intVal = 0'i64
      entry.auxVal = 0'i64
      entry.expiresAtMs = expiresAt
      entry.lastAccessSeq = nextLruSeq(st)
      inc shard.liveCount
      discard (addr st.sets).addFetch(1'i64)
      written = true
  written

proc kv_get*(key: string): Option[string] {.volatile.} =
  ## Gets a key value (updating LRU recency) or NULL if missing/expired.
  validateKey(key, 96, "key")
  let st = ensureKvState()
  let h = fnv1a64(key)
  let sIdx = shardIndex(h)
  let now = nowMs()

  var outVal = none(string)
  withLock(kvLock(sIdx), lwExclusive):
    let shard = addr st.shards[sIdx]
    let (found, _) = findKvSlot(st, sIdx, h, key, now, reclaimExpired = true)
    if found < 0:
      discard (addr st.misses).addFetch(1'i64)
    else:
      let entry = addr shard.entries[found]
      entry.lastAccessSeq = nextLruSeq(st)
      discard (addr st.hits).addFetch(1'i64)
      if entry.kind == KIND_INT:
        outVal = some($entry.intVal)
      else:
        outVal = some($entry.val)
  outVal

proc kv_getset*(key: string, val: string, ttlMs: int64 = 0): Option[string] {.volatile.} =
  ## Atomically replaces a key's value and returns the previous value (or NULL).
  validateKey(key, 96, "key")
  validateVal(val, 256, "value")
  if ttlMs < 0'i64:
    raise newException(ValueError, "ttlMs must be >= 0")

  let st = ensureKvState()
  let h = fnv1a64(key)
  let sIdx = shardIndex(h)
  let now = nowMs()
  let effTtl = if ttlMs > 0'i64: ttlMs else: defaultTtlMs()
  let expiresAt = if effTtl > 0'i64: now + effTtl else: 0'i64

  var prevVal = none(string)
  withLock(kvLock(sIdx), lwExclusive):
    let shard = addr st.shards[sIdx]
    let (found, firstFree) = findKvSlot(st, sIdx, h, key, now, reclaimExpired = true)
    if found >= 0:
      let entry = addr shard.entries[found]
      let prev = if entry.kind == KIND_INT: $entry.intVal else: $entry.val
      entry.kind = KIND_STRING
      entry.val.setStr(val)
      entry.intVal = 0'i64
      entry.auxVal = 0'i64
      entry.expiresAtMs = expiresAt
      entry.lastAccessSeq = nextLruSeq(st)
      discard (addr st.sets).addFetch(1'i64)
      prevVal = some(prev)
    else:
      var slot = firstFree
      if shard.liveCount >= maxShardLimit() or slot < 0:
        let evicted = evictLruIfNeeded(st, sIdx, now)
        if slot < 0:
          slot = evicted
      if slot < 0:
        raise newException(ValueError, "KV shard " & $sIdx & " is full")
      let entry = addr shard.entries[slot]
      entry.state = KV_OCCUPIED
      entry.kind = KIND_STRING
      entry.hash = h
      entry.key.setStr(key)
      entry.val.setStr(val)
      entry.intVal = 0'i64
      entry.auxVal = 0'i64
      entry.expiresAtMs = expiresAt
      entry.lastAccessSeq = nextLruSeq(st)
      inc shard.liveCount
      discard (addr st.sets).addFetch(1'i64)
  prevVal

proc kv_mset*(keys: seq[string], vals: seq[string], ttlMs: int64 = 0): int32 {.volatile.} =
  ## Sets multiple key/value pairs in order, returning count written.
  if keys.len != vals.len:
    raise newException(ValueError, "kv_mset: keys and vals arrays must have the same length")
  for i in 0 ..< keys.len:
    validateKey(keys[i], 96, "key")
    validateVal(vals[i], 256, "value")
  if ttlMs < 0'i64:
    raise newException(ValueError, "ttlMs must be >= 0")

  var count = 0'i32
  for i in 0 ..< keys.len:
    if kv_set(keys[i], vals[i], ttlMs, ""):
      inc count
  count

iterator kv_mget*(keys: seq[string]): Option[string] {.volatile.} =
  ## Streams values for each requested key in order (NULL for missing keys).
  for k in keys:
    yield kv_get(k)

proc kv_del*(key: string): bool {.volatile.} =
  ## Deletes a key if present and non-expired.
  validateKey(key, 96, "key")
  let st = ensureKvState()
  let h = fnv1a64(key)
  let sIdx = shardIndex(h)
  let now = nowMs()

  var deleted = false
  withLock(kvLock(sIdx), lwExclusive):
    let shard = addr st.shards[sIdx]
    let (found, _) = findKvSlot(st, sIdx, h, key, now, reclaimExpired = true)
    if found >= 0:
      clearKvEntry(shard.entries[found])
      if shard.liveCount > 0'u32:
        dec shard.liveCount
      discard (addr st.dels).addFetch(1'i64)
      deleted = true
  deleted

proc kv_exists*(key: string): bool {.volatile.} =
  ## Returns true if the key exists and has not expired.
  validateKey(key, 96, "key")
  let st = ensureKvState()
  let h = fnv1a64(key)
  let sIdx = shardIndex(h)
  let now = nowMs()

  var ok = false
  withLock(kvLock(sIdx), lwExclusive):
    let (found, _) = findKvSlot(st, sIdx, h, key, now, reclaimExpired = true)
    ok = found >= 0
  ok

proc kv_expire*(key: string, ttlMs: int64): bool {.volatile.} =
  ## Sets TTL in milliseconds on an existing key (ttlMs <= 0 deletes it immediately).
  validateKey(key, 96, "key")
  let st = ensureKvState()
  let h = fnv1a64(key)
  let sIdx = shardIndex(h)
  let now = nowMs()

  var ok = false
  withLock(kvLock(sIdx), lwExclusive):
    let shard = addr st.shards[sIdx]
    let (found, _) = findKvSlot(st, sIdx, h, key, now, reclaimExpired = true)
    if found >= 0:
      if ttlMs <= 0'i64:
        clearKvEntry(shard.entries[found])
        if shard.liveCount > 0'u32:
          dec shard.liveCount
        discard (addr st.dels).addFetch(1'i64)
      else:
        shard.entries[found].expiresAtMs = now + ttlMs
      ok = true
  ok

proc kv_persist*(key: string): bool {.volatile.} =
  ## Removes TTL from a key (returns true if the key existed and had a TTL).
  validateKey(key, 96, "key")
  let st = ensureKvState()
  let h = fnv1a64(key)
  let sIdx = shardIndex(h)
  let now = nowMs()

  var ok = false
  withLock(kvLock(sIdx), lwExclusive):
    let shard = addr st.shards[sIdx]
    let (found, _) = findKvSlot(st, sIdx, h, key, now, reclaimExpired = true)
    if found >= 0 and shard.entries[found].expiresAtMs != 0'i64:
      shard.entries[found].expiresAtMs = 0'i64
      ok = true
  ok

proc kv_pttl*(key: string): int64 {.volatile.} =
  ## Returns remaining TTL in ms (-2 if missing/expired, -1 if persistent).
  validateKey(key, 96, "key")
  let st = ensureKvState()
  let h = fnv1a64(key)
  let sIdx = shardIndex(h)
  let now = nowMs()

  var outPttl = -2'i64
  withLock(kvLock(sIdx), lwExclusive):
    let shard = addr st.shards[sIdx]
    let (found, _) = findKvSlot(st, sIdx, h, key, now, reclaimExpired = true)
    if found >= 0:
      let exp = shard.entries[found].expiresAtMs
      if exp <= 0'i64:
        outPttl = -1'i64
      else:
        let rem = exp - now
        outPttl = if rem < 0'i64: 0'i64 else: rem
  outPttl

proc kv_ttl*(key: string): int64 {.volatile.} =
  ## Returns remaining TTL in whole seconds (-2 if missing/expired, -1 if persistent).
  let p = kv_pttl(key)
  if p < 0'i64:
    return p
  p div 1000'i64

proc collectMatchingKeys(pattern: string): seq[string] {.noSql, trusted.} =
  let st = ensureKvState()
  let now = nowMs()
  var matched: seq[string] = @[]

  for sIdx in 0 ..< KV_SHARDS:
    withLock(kvLock(sIdx), lwExclusive):
      let shard = addr st.shards[sIdx]
      for i in 0 ..< KV_SHARD_CAP:
        if shard.entries[i].state == KV_OCCUPIED:
          if isExpired(shard.entries[i].expiresAtMs, now):
            clearKvEntry(shard.entries[i])
            if shard.liveCount > 0'u32:
              dec shard.liveCount
            discard (addr st.expirations).addFetch(1'i64)
          else:
            let k = $shard.entries[i].key
            if globMatch(pattern, k):
              matched.add(k)

  sortStrings(matched)
  matched

iterator kv_keys*(pattern: string = "*"): string {.volatile.} =
  ## Lists live KV keys matching a glob pattern (* and ?), sorted deterministically.
  let matched = collectMatchingKeys(pattern)
  for k in matched:
    yield k
