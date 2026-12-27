## Atomic 64-bit integer counters, fixed-window & token-bucket rate limiters,
## and owner-verified lease locks built on sharded `LWLock` critical sections.
## Builds on Lessons 01, 02 (`ValueError` Panic Shield), and 10 (`withLock`).

import pgxcrown
import std/strutils
import ./store

proc kv_incrby*(key: string, delta: int64, ttlMs: int64 = 0): int64 {.volatile.} =
  ## Atomically increments (or initializes to 0 + delta) an integer counter key.
  validateKey(key, 96, "key")
  if ttlMs < 0'i64:
    raise newException(ValueError, "ttlMs must be >= 0")

  let st = ensureKvState()
  let h = fnv1a64(key)
  let sIdx = shardIndex(h)
  let now = nowMs()

  var outVal = 0'i64
  withLock(kvLock(sIdx), lwExclusive):
    let shard = addr st.shards[sIdx]
    let (found, firstFree) = findKvSlot(st, sIdx, h, key, now, reclaimExpired = true)
    if found >= 0:
      let entry = addr shard.entries[found]
      var curVal: int64
      if entry.kind == KIND_INT:
        curVal = entry.intVal
      elif entry.kind == KIND_STRING:
        try:
          curVal = parseBiggestInt($entry.val)
        except ValueError:
          raise newException(ValueError, "WRONGTYPE / value at key '" & key & "' is not an integer")
      else:
        raise newException(ValueError, "WRONGTYPE: key '" & key & "' cannot be incremented")

      if (delta > 0'i64 and curVal > int64.high - delta) or
         (delta < 0'i64 and curVal < int64.low - delta):
        raise newException(ValueError, "increment would overflow 64-bit integer")

      let nextVal = curVal + delta
      entry.kind = KIND_INT
      entry.intVal = nextVal
      entry.val.setStr($nextVal)
      entry.lastAccessSeq = nextLruSeq(st)
      discard (addr st.sets).addFetch(1'i64)
      outVal = nextVal
    else:
      var slot = firstFree
      if shard.liveCount >= maxShardLimit() or slot < 0:
        let evicted = evictLruIfNeeded(st, sIdx, now)
        if slot < 0:
          slot = evicted
      if slot < 0:
        raise newException(ValueError, "KV shard " & $sIdx & " is full")
      let effTtl = if ttlMs > 0'i64: ttlMs else: defaultTtlMs()
      let expiresAt = if effTtl > 0'i64: now + effTtl else: 0'i64
      let entry = addr shard.entries[slot]
      entry.state = KV_OCCUPIED
      entry.kind = KIND_INT
      entry.hash = h
      entry.key.setStr(key)
      entry.intVal = delta
      entry.auxVal = 0'i64
      entry.val.setStr($delta)
      entry.expiresAtMs = expiresAt
      entry.lastAccessSeq = nextLruSeq(st)
      inc shard.liveCount
      discard (addr st.sets).addFetch(1'i64)
      outVal = delta
  outVal

proc kv_incr*(key: string, ttlMs: int64 = 0): int64 {.volatile.} =
  ## Atomically increments a counter by 1.
  kv_incrby(key, 1'i64, ttlMs)

proc kv_decr*(key: string): int64 {.volatile.} =
  ## Atomically decrements a counter by 1.
  kv_incrby(key, -1'i64, 0'i64)

proc kv_decrby*(key: string, delta: int64): int64 {.volatile.} =
  ## Atomically decrements a counter by delta.
  if delta == int64.low:
    raise newException(ValueError, "decrement delta out of range")
  kv_incrby(key, -delta, 0'i64)

proc kv_rate_limit*(key: string, maxRequests: int64, windowMs: int64): bool {.volatile.} =
  ## Fixed-window rate limiter: allows up to maxRequests hits per windowMs.
  validateKey(key, 96, "key")
  if maxRequests <= 0'i64:
    raise newException(ValueError, "maxRequests must be > 0")
  if windowMs <= 0'i64:
    raise newException(ValueError, "windowMs must be > 0")

  let st = ensureKvState()
  let h = fnv1a64(key)
  let sIdx = shardIndex(h)
  let now = nowMs()

  var allowed = false
  withLock(kvLock(sIdx), lwExclusive):
    let shard = addr st.shards[sIdx]
    let (found, firstFree) = findKvSlot(st, sIdx, h, key, now, reclaimExpired = true)
    if found >= 0:
      let entry = addr shard.entries[found]
      if entry.kind != KIND_INT:
        raise newException(ValueError, "rate limit key '" & key & "' holds non-counter data")
      entry.lastAccessSeq = nextLruSeq(st)
      if entry.intVal < maxRequests:
        inc entry.intVal
        entry.val.setStr($entry.intVal)
        allowed = true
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
      entry.kind = KIND_INT
      entry.hash = h
      entry.key.setStr(key)
      entry.intVal = 1'i64
      entry.auxVal = 0'i64
      entry.val.setStr("1")
      entry.expiresAtMs = now + windowMs
      entry.lastAccessSeq = nextLruSeq(st)
      inc shard.liveCount
      discard (addr st.sets).addFetch(1'i64)
      allowed = true
  allowed

proc kv_token_bucket*(key: string, capacity: int64, refillPerSec: int64, cost: int64 = 1): bool {.volatile.} =
  ## Token-bucket rate limiter (fixed-point milli-tokens for smooth sub-second refill).
  validateKey(key, 96, "key")
  if capacity <= 0'i64:
    raise newException(ValueError, "capacity must be > 0")
  if refillPerSec < 0'i64:
    raise newException(ValueError, "refillPerSec must be >= 0")
  if cost <= 0'i64:
    raise newException(ValueError, "cost must be > 0")
  if capacity > int64.high div 1000'i64 or cost > int64.high div 1000'i64:
    raise newException(ValueError, "capacity or cost exceeds fixed-point range")

  let capMilli = capacity * 1000'i64
  let costMilli = cost * 1000'i64
  if costMilli > capMilli:
    return false

  let st = ensureKvState()
  let h = fnv1a64(key)
  let sIdx = shardIndex(h)
  let now = nowMs()

  var allowed = false
  withLock(kvLock(sIdx), lwExclusive):
    let shard = addr st.shards[sIdx]
    let (found, firstFree) = findKvSlot(st, sIdx, h, key, now, reclaimExpired = true)
    if found >= 0:
      let entry = addr shard.entries[found]
      if entry.kind != KIND_BUCKET:
        raise newException(ValueError, "token bucket key '" & key & "' holds non-bucket data")
      var tokens = entry.intVal
      let elapsedMs = max(0'i64, now - entry.auxVal)
      if elapsedMs > 0'i64 and refillPerSec > 0'i64:
        let added =
          if elapsedMs > (capMilli div max(1'i64, refillPerSec)) + 1'i64:
            capMilli
          else:
            elapsedMs * refillPerSec
        tokens = min(capMilli, tokens + added)
        entry.auxVal = now
      entry.lastAccessSeq = nextLruSeq(st)
      if tokens < costMilli:
        entry.intVal = tokens
      else:
        tokens -= costMilli
        entry.intVal = tokens
        entry.val.setStr($(tokens div 1000'i64))
        allowed = true
    else:
      var slot = firstFree
      if shard.liveCount >= maxShardLimit() or slot < 0:
        let evicted = evictLruIfNeeded(st, sIdx, now)
        if slot < 0:
          slot = evicted
      if slot < 0:
        raise newException(ValueError, "KV shard " & $sIdx & " is full")
      let remaining = capMilli - costMilli
      let entry = addr shard.entries[slot]
      entry.state = KV_OCCUPIED
      entry.kind = KIND_BUCKET
      entry.hash = h
      entry.key.setStr(key)
      entry.intVal = remaining
      entry.auxVal = now
      entry.val.setStr($(remaining div 1000'i64))
      entry.expiresAtMs = 0'i64
      entry.lastAccessSeq = nextLruSeq(st)
      inc shard.liveCount
      discard (addr st.sets).addFetch(1'i64)
      allowed = true
  allowed

proc kv_lock*(resource: string, owner: string, ttlMs: int64): bool {.volatile.} =
  ## Distributed lease lock (SET resource owner NX PX ttlMs).
  validateKey(resource, 96, "resource")
  validateKey(owner, 256, "owner")
  if ttlMs <= 0'i64:
    raise newException(ValueError, "ttlMs must be > 0")

  let st = ensureKvState()
  let h = fnv1a64(resource)
  let sIdx = shardIndex(h)
  let now = nowMs()

  var acquired = false
  withLock(kvLock(sIdx), lwExclusive):
    let shard = addr st.shards[sIdx]
    let (found, firstFree) = findKvSlot(st, sIdx, h, resource, now, reclaimExpired = true)
    if found < 0:
      var slot = firstFree
      if shard.liveCount >= maxShardLimit() or slot < 0:
        let evicted = evictLruIfNeeded(st, sIdx, now)
        if slot < 0:
          slot = evicted
      if slot < 0:
        raise newException(ValueError, "KV shard " & $sIdx & " is full")
      let entry = addr shard.entries[slot]
      entry.state = KV_OCCUPIED
      entry.kind = KIND_LOCK
      entry.hash = h
      entry.key.setStr(resource)
      entry.val.setStr(owner)
      entry.intVal = 0'i64
      entry.auxVal = 0'i64
      entry.expiresAtMs = now + ttlMs
      entry.lastAccessSeq = nextLruSeq(st)
      inc shard.liveCount
      discard (addr st.sets).addFetch(1'i64)
      acquired = true
  acquired

proc kv_lock_renew*(resource: string, owner: string, ttlMs: int64): bool {.volatile.} =
  ## Extends a distributed lock lease only if still held by owner.
  validateKey(resource, 96, "resource")
  validateKey(owner, 256, "owner")
  if ttlMs <= 0'i64:
    raise newException(ValueError, "ttlMs must be > 0")

  let st = ensureKvState()
  let h = fnv1a64(resource)
  let sIdx = shardIndex(h)
  let now = nowMs()

  var renewed = false
  withLock(kvLock(sIdx), lwExclusive):
    let shard = addr st.shards[sIdx]
    let (found, _) = findKvSlot(st, sIdx, h, resource, now, reclaimExpired = true)
    if found >= 0:
      let entry = addr shard.entries[found]
      if entry.kind == KIND_LOCK and fixedEq(entry.val, owner):
        entry.expiresAtMs = now + ttlMs
        entry.lastAccessSeq = nextLruSeq(st)
        renewed = true
  renewed

proc kv_unlock*(resource: string, owner: string): bool {.volatile.} =
  ## Safely releases a distributed lock only if held by the specified owner.
  validateKey(resource, 96, "resource")
  validateKey(owner, 256, "owner")

  let st = ensureKvState()
  let h = fnv1a64(resource)
  let sIdx = shardIndex(h)
  let now = nowMs()

  var unlocked = false
  withLock(kvLock(sIdx), lwExclusive):
    let shard = addr st.shards[sIdx]
    let (found, _) = findKvSlot(st, sIdx, h, resource, now, reclaimExpired = true)
    if found >= 0:
      let entry = addr shard.entries[found]
      if entry.kind == KIND_LOCK and fixedEq(entry.val, owner):
        clearKvEntry(shard.entries[found])
        if shard.liveCount > 0'u32:
          dec shard.liveCount
        discard (addr st.dels).addFetch(1'i64)
        unlocked = true
  unlocked
