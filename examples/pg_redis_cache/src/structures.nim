import pgxcrown
import std/[math, options, strutils]
import ./store

proc clearHashSlot(h: var HashEntry) {.noSql, inline.} =
  h.state = KV_EMPTY
  h.keyHash = 0'u64
  h.expiresAtMs = 0'i64
  h.key.len = 0
  h.field.len = 0
  h.val.len = 0

proc findHashSlot(
  st: ptr PgRedisShmem,
  kh: uint64,
  key, field: string,
  now: int64,
  reclaimExpired: bool
): tuple[found: int, firstFree: int] {.noSql.} =
  var found = -1
  var firstFree = -1
  for i in 0 ..< HASH_SLOTS:
    if st.hashes[i].state == KV_EMPTY:
      if firstFree < 0:
        firstFree = i
    elif isExpired(st.hashes[i].expiresAtMs, now):
      if reclaimExpired:
        clearHashSlot(st.hashes[i])
        discard (addr st.expirations).addFetch(1'i64)
        if firstFree < 0:
          firstFree = i
    elif st.hashes[i].keyHash == kh and fixedEq(st.hashes[i].key, key) and fixedEq(st.hashes[i].field, field):
      found = i
      break
  (found: found, firstFree: firstFree)

# =============================================================================
# Hashes (HSET, HGET, HDEL, HEXISTS, HINCRBY, HLEN, HGETALL)
# =============================================================================

proc redis_hset*(key: string, field: string, val: string, ttlMs: int64 = 0): bool {.volatile.} =
  ## Sets field in hash stored at key. Returns true if new field, false if updated.
  validateKey(key, 64, "key")
  validateKey(field, 64, "field")
  validateVal(val, 128, "value")
  if ttlMs < 0'i64:
    raise newException(ValueError, "ttlMs must be >= 0")

  let st = ensureRedisState()
  let kh = fnv1a64(key)
  let now = nowMs()
  let expiresAt = if ttlMs > 0'i64: now + ttlMs else: 0'i64

  var insertedNew = false
  withLock(redisLock(LOCK_HASH), lwExclusive):
    let (found, firstFree) = findHashSlot(st, kh, key, field, now, reclaimExpired = true)
    if found >= 0:
      st.hashes[found].val.setStr(val)
      st.hashes[found].expiresAtMs = expiresAt
      discard (addr st.sets).addFetch(1'i64)
    else:
      if firstFree < 0:
        raise newException(ValueError, "Hash pool is full (max " & $HASH_SLOTS & " fields)")
      let slot = addr st.hashes[firstFree]
      slot.state = KV_OCCUPIED
      slot.keyHash = kh
      slot.key.setStr(key)
      slot.field.setStr(field)
      slot.val.setStr(val)
      slot.expiresAtMs = expiresAt
      discard (addr st.sets).addFetch(1'i64)
      insertedNew = true
  insertedNew

proc redis_hget*(key: string, field: string): Option[string] {.volatile.} =
  ## Gets field value from hash stored at key (or NULL if missing/expired).
  validateKey(key, 64, "key")
  validateKey(field, 64, "field")

  let st = ensureRedisState()
  let kh = fnv1a64(key)
  let now = nowMs()

  var outVal = none(string)
  withLock(redisLock(LOCK_HASH), lwExclusive):
    let (found, _) = findHashSlot(st, kh, key, field, now, reclaimExpired = true)
    if found < 0:
      discard (addr st.misses).addFetch(1'i64)
    else:
      discard (addr st.hits).addFetch(1'i64)
      outVal = some($st.hashes[found].val)
  outVal

proc redis_hdel*(key: string, field: string): bool {.volatile.} =
  ## Deletes a field from a hash stored at key.
  validateKey(key, 64, "key")
  validateKey(field, 64, "field")

  let st = ensureRedisState()
  let kh = fnv1a64(key)
  let now = nowMs()

  var deleted = false
  withLock(redisLock(LOCK_HASH), lwExclusive):
    let (found, _) = findHashSlot(st, kh, key, field, now, reclaimExpired = true)
    if found >= 0:
      clearHashSlot(st.hashes[found])
      discard (addr st.dels).addFetch(1'i64)
      deleted = true
  deleted

proc redis_hexists*(key: string, field: string): bool {.volatile.} =
  ## Returns true if field exists in hash stored at key.
  validateKey(key, 64, "key")
  validateKey(field, 64, "field")

  let st = ensureRedisState()
  let kh = fnv1a64(key)
  let now = nowMs()

  var ok = false
  withLock(redisLock(LOCK_HASH), lwExclusive):
    let (found, _) = findHashSlot(st, kh, key, field, now, reclaimExpired = true)
    ok = found >= 0
  ok

proc redis_hincrby*(key: string, field: string, delta: int64): int64 {.volatile.} =
  ## Increments the integer value of a hash field by delta.
  validateKey(key, 64, "key")
  validateKey(field, 64, "field")

  let st = ensureRedisState()
  let kh = fnv1a64(key)
  let now = nowMs()

  var outVal = 0'i64
  withLock(redisLock(LOCK_HASH), lwExclusive):
    let (found, firstFree) = findHashSlot(st, kh, key, field, now, reclaimExpired = true)
    if found >= 0:
      let curStr = $st.hashes[found].val
      var curVal: int64
      try:
        curVal = parseBiggestInt(curStr)
      except ValueError:
        raise newException(ValueError, "hash field '" & field & "' value is not an integer")
      if (delta > 0'i64 and curVal > int64.high - delta) or
         (delta < 0'i64 and curVal < int64.low - delta):
        raise newException(ValueError, "hash increment overflow")
      let nextVal = curVal + delta
      st.hashes[found].val.setStr($nextVal)
      discard (addr st.sets).addFetch(1'i64)
      outVal = nextVal
    else:
      if firstFree < 0:
        raise newException(ValueError, "Hash pool is full (max " & $HASH_SLOTS & " fields)")
      let slot = addr st.hashes[firstFree]
      slot.state = KV_OCCUPIED
      slot.keyHash = kh
      slot.key.setStr(key)
      slot.field.setStr(field)
      slot.val.setStr($delta)
      slot.expiresAtMs = 0'i64
      discard (addr st.sets).addFetch(1'i64)
      outVal = delta
  outVal

proc redis_hlen*(key: string): int32 {.volatile.} =
  ## Returns the number of live fields in hash stored at key.
  validateKey(key, 64, "key")
  let st = ensureRedisState()
  let kh = fnv1a64(key)
  let now = nowMs()
  var cnt = 0'i32

  withLock(redisLock(LOCK_HASH), lwExclusive):
    for i in 0 ..< HASH_SLOTS:
      if st.hashes[i].state == KV_OCCUPIED:
        if isExpired(st.hashes[i].expiresAtMs, now):
          clearHashSlot(st.hashes[i])
          discard (addr st.expirations).addFetch(1'i64)
        elif st.hashes[i].keyHash == kh and fixedEq(st.hashes[i].key, key):
          inc cnt
  cnt

proc collectHashRows(key: string): seq[redis_kv_row] {.noSql, trusted.} =
  validateKey(key, 64, "key")
  let st = ensureRedisState()
  let kh = fnv1a64(key)
  let now = nowMs()
  var rows: seq[redis_kv_row] = @[]

  withLock(redisLock(LOCK_HASH), lwExclusive):
    for i in 0 ..< HASH_SLOTS:
      if st.hashes[i].state == KV_OCCUPIED:
        if isExpired(st.hashes[i].expiresAtMs, now):
          clearHashSlot(st.hashes[i])
          discard (addr st.expirations).addFetch(1'i64)
        elif st.hashes[i].keyHash == kh and fixedEq(st.hashes[i].key, key):
          rows.add(redis_kv_row(field: $st.hashes[i].field, value: $st.hashes[i].val))

  sortKvRows(rows)
  rows

iterator redis_hgetall*(key: string): redis_kv_row {.volatile.} =
  ## Returns all (field, value) pairs in a hash sorted by field name.
  let rows = collectHashRows(key)
  for r in rows:
    yield r

# =============================================================================
# Lists / Queues (LPUSH, RPUSH, LPOP, RPOP, LLEN, LRANGE)
# =============================================================================

proc findOrAllocList(st: ptr PgRedisShmem, nh: uint64, key: string, createIfMissing: bool): int {.noSql.} =
  var freeIdx = -1
  for i in 0 ..< LIST_MAX_QUEUES:
    if st.lists[i].active == KV_EMPTY:
      if freeIdx < 0:
        freeIdx = i
    elif st.lists[i].nameHash == nh and fixedEq(st.lists[i].name, key):
      return i
  if not createIfMissing:
    return -1
  if freeIdx < 0:
    raise newException(ValueError, "Maximum number of active lists (" & $LIST_MAX_QUEUES & ") reached")
  let q = addr st.lists[freeIdx]
  q.active = KV_OCCUPIED
  q.nameHash = nh
  q.name.setStr(key)
  q.head = 0'u32
  q.count = 0'u32
  freeIdx

proc redis_lpush*(key: string, val: string): int32 {.volatile.} =
  ## Prepends value to the head of list key and returns the new length.
  validateKey(key, 64, "key")
  validateVal(val, 128, "value")
  let st = ensureRedisState()
  let nh = fnv1a64(key)

  var newLen = 0'i32
  withLock(redisLock(LOCK_LIST), lwExclusive):
    let idx = findOrAllocList(st, nh, key, createIfMissing = true)
    let q = addr st.lists[idx]
    if int(q.count) >= LIST_CAP:
      raise newException(ValueError, "List '" & key & "' is full (max " & $LIST_CAP & " items)")
    if q.count == 0'u32:
      q.head = 0'u32
    else:
      q.head = uint32((int(q.head) + LIST_CAP - 1) mod LIST_CAP)
    q.items[int(q.head)].setStr(val)
    inc q.count
    discard (addr st.sets).addFetch(1'i64)
    newLen = int32(q.count)
  newLen

proc redis_rpush*(key: string, val: string): int32 {.volatile.} =
  ## Appends value to the tail of list key and returns the new length.
  validateKey(key, 64, "key")
  validateVal(val, 128, "value")
  let st = ensureRedisState()
  let nh = fnv1a64(key)

  var newLen = 0'i32
  withLock(redisLock(LOCK_LIST), lwExclusive):
    let idx = findOrAllocList(st, nh, key, createIfMissing = true)
    let q = addr st.lists[idx]
    if int(q.count) >= LIST_CAP:
      raise newException(ValueError, "List '" & key & "' is full (max " & $LIST_CAP & " items)")
    let tailIdx = (int(q.head) + int(q.count)) mod LIST_CAP
    q.items[tailIdx].setStr(val)
    inc q.count
    discard (addr st.sets).addFetch(1'i64)
    newLen = int32(q.count)
  newLen

proc redis_lpop*(key: string): Option[string] {.volatile.} =
  ## Removes and returns the first element of list key (or NULL if empty).
  validateKey(key, 64, "key")
  let st = ensureRedisState()
  let nh = fnv1a64(key)

  var popped = none(string)
  withLock(redisLock(LOCK_LIST), lwExclusive):
    let idx = findOrAllocList(st, nh, key, createIfMissing = false)
    if idx >= 0:
      let q = addr st.lists[idx]
      if q.count > 0'u32:
        let v = $q.items[int(q.head)]
        q.items[int(q.head)].len = 0
        q.head = uint32((int(q.head) + 1) mod LIST_CAP)
        dec q.count
        if q.count == 0'u32:
          q.active = KV_EMPTY
          q.head = 0'u32
        discard (addr st.dels).addFetch(1'i64)
        popped = some(v)
  popped

proc redis_rpop*(key: string): Option[string] {.volatile.} =
  ## Removes and returns the last element of list key (or NULL if empty).
  validateKey(key, 64, "key")
  let st = ensureRedisState()
  let nh = fnv1a64(key)

  var popped = none(string)
  withLock(redisLock(LOCK_LIST), lwExclusive):
    let idx = findOrAllocList(st, nh, key, createIfMissing = false)
    if idx >= 0:
      let q = addr st.lists[idx]
      if q.count > 0'u32:
        let tailIdx = (int(q.head) + int(q.count) - 1) mod LIST_CAP
        let v = $q.items[tailIdx]
        q.items[tailIdx].len = 0
        dec q.count
        if q.count == 0'u32:
          q.active = KV_EMPTY
          q.head = 0'u32
        discard (addr st.dels).addFetch(1'i64)
        popped = some(v)
  popped

proc redis_llen*(key: string): int32 {.volatile.} =
  ## Returns the length of list key (0 if missing).
  validateKey(key, 64, "key")
  let st = ensureRedisState()
  let nh = fnv1a64(key)

  var curLen = 0'i32
  withLock(redisLock(LOCK_LIST), lwShared):
    let idx = findOrAllocList(st, nh, key, createIfMissing = false)
    if idx >= 0:
      curLen = int32(st.lists[idx].count)
  curLen

proc normalizeSlice(totalLen: int, startIdx, stopIdx: int32): tuple[ok: bool, s, e: int] {.noSql.} =
  if totalLen <= 0:
    return (ok: false, s: 0, e: -1)
  var s = int(startIdx)
  var e = int(stopIdx)
  if s < 0: s = totalLen + s
  if e < 0: e = totalLen + e
  if s < 0: s = 0
  if e >= totalLen: e = totalLen - 1
  if s > e or s >= totalLen or e < 0:
    return (ok: false, s: 0, e: -1)
  (ok: true, s: s, e: e)

proc collectListSlice(key: string, startIdx, stopIdx: int32): seq[string] {.noSql, trusted.} =
  validateKey(key, 64, "key")
  let st = ensureRedisState()
  let nh = fnv1a64(key)
  var itemsOut: seq[string] = @[]

  withLock(redisLock(LOCK_LIST), lwShared):
    let idx = findOrAllocList(st, nh, key, createIfMissing = false)
    if idx >= 0:
      let q = addr st.lists[idx]
      let n = int(q.count)
      let sl = normalizeSlice(n, startIdx, stopIdx)
      if sl.ok:
        for offset in sl.s .. sl.e:
          let pos = (int(q.head) + offset) mod LIST_CAP
          itemsOut.add($q.items[pos])
  itemsOut

iterator redis_lrange*(key: string, startIdx: int32, stopIdx: int32): string {.volatile.} =
  ## Returns elements from list key between startIdx and stopIdx (supports negative indices).
  let itemsOut = collectListSlice(key, startIdx, stopIdx)
  for item in itemsOut:
    yield item

# =============================================================================
# Sets (SADD, SREM, SISMEMBER, SCARD, SMEMBERS)
# =============================================================================

proc redis_sadd*(key: string, member: string): bool {.volatile.} =
  ## Adds member to set key. Returns true if newly added, false if already present.
  validateKey(key, 64, "key")
  validateKey(member, 96, "member")
  let st = ensureRedisState()
  let kh = fnv1a64(key)

  var added = false
  withLock(redisLock(LOCK_SET_ZSET), lwExclusive):
    var firstFree = -1
    var alreadyExists = false
    for i in 0 ..< SET_SLOTS:
      if st.setsPool[i].state == KV_EMPTY:
        if firstFree < 0:
          firstFree = i
      elif st.setsPool[i].keyHash == kh and fixedEq(st.setsPool[i].key, key) and fixedEq(st.setsPool[i].member, member):
        alreadyExists = true
        break
    if not alreadyExists:
      if firstFree < 0:
        raise newException(ValueError, "Set pool is full (max " & $SET_SLOTS & " members)")
      let slot = addr st.setsPool[firstFree]
      slot.state = KV_OCCUPIED
      slot.keyHash = kh
      slot.key.setStr(key)
      slot.member.setStr(member)
      discard (addr st.sets).addFetch(1'i64)
      added = true
  added

proc redis_srem*(key: string, member: string): bool {.volatile.} =
  ## Removes member from set key.
  validateKey(key, 64, "key")
  validateKey(member, 96, "member")
  let st = ensureRedisState()
  let kh = fnv1a64(key)

  var removed = false
  withLock(redisLock(LOCK_SET_ZSET), lwExclusive):
    for i in 0 ..< SET_SLOTS:
      if st.setsPool[i].state == KV_OCCUPIED and st.setsPool[i].keyHash == kh and
         fixedEq(st.setsPool[i].key, key) and fixedEq(st.setsPool[i].member, member):
        st.setsPool[i].state = KV_EMPTY
        st.setsPool[i].key.len = 0
        st.setsPool[i].member.len = 0
        discard (addr st.dels).addFetch(1'i64)
        removed = true
        break
  removed

proc redis_sismember*(key: string, member: string): bool {.volatile.} =
  ## Returns true if member is present in set key.
  validateKey(key, 64, "key")
  validateKey(member, 96, "member")
  let st = ensureRedisState()
  let kh = fnv1a64(key)

  var present = false
  withLock(redisLock(LOCK_SET_ZSET), lwShared):
    for i in 0 ..< SET_SLOTS:
      if st.setsPool[i].state == KV_OCCUPIED and st.setsPool[i].keyHash == kh and
         fixedEq(st.setsPool[i].key, key) and fixedEq(st.setsPool[i].member, member):
        present = true
        break
  present

proc redis_scard*(key: string): int32 {.volatile.} =
  ## Returns cardinality (member count) of set key.
  validateKey(key, 64, "key")
  let st = ensureRedisState()
  let kh = fnv1a64(key)
  var cnt = 0'i32

  withLock(redisLock(LOCK_SET_ZSET), lwShared):
    for i in 0 ..< SET_SLOTS:
      if st.setsPool[i].state == KV_OCCUPIED and st.setsPool[i].keyHash == kh and fixedEq(st.setsPool[i].key, key):
        inc cnt
  cnt

proc collectSetMembers(key: string): seq[string] {.noSql, trusted.} =
  validateKey(key, 64, "key")
  let st = ensureRedisState()
  let kh = fnv1a64(key)
  var members: seq[string] = @[]

  withLock(redisLock(LOCK_SET_ZSET), lwShared):
    for i in 0 ..< SET_SLOTS:
      if st.setsPool[i].state == KV_OCCUPIED and st.setsPool[i].keyHash == kh and fixedEq(st.setsPool[i].key, key):
        members.add($st.setsPool[i].member)

  sortStrings(members)
  members

iterator redis_smembers*(key: string): string {.volatile.} =
  ## Returns all members of set key sorted alphabetically.
  let members = collectSetMembers(key)
  for m in members:
    yield m

# =============================================================================
# Sorted Sets / Leaderboards (ZADD, ZINCRBY, ZSCORE, ZREM, ZCARD, ZRANK, ZRANGE, ZREVRANGE)
# =============================================================================

proc snapshotZSetSorted(st: ptr PgRedisShmem, kh: uint64, key: string, descOrder: bool): seq[redis_zset_row] {.noSql.} =
  var rows: seq[redis_zset_row] = @[]
  withLock(redisLock(LOCK_SET_ZSET), lwShared):
    for i in 0 ..< ZSET_SLOTS:
      if st.zsets[i].state == KV_OCCUPIED and st.zsets[i].keyHash == kh and fixedEq(st.zsets[i].key, key):
        rows.add(redis_zset_row(member: $st.zsets[i].member, score: st.zsets[i].score, rank: 0'i32))
  sortZSetRows(rows, descOrder)
  for i in 0 ..< rows.len:
    rows[i].rank = int32(i)
  rows

proc redis_zadd*(key: string, score: float64, member: string): bool {.volatile.} =
  ## Adds or updates a member's score in a sorted set. Returns true if newly added.
  validateKey(key, 64, "key")
  validateKey(member, 64, "member")
  if classify(score) in {fcNan, fcInf, fcNegInf}:
    raise newException(ValueError, "sorted set score must be finite")

  let st = ensureRedisState()
  let kh = fnv1a64(key)

  var addedNew = false
  withLock(redisLock(LOCK_SET_ZSET), lwExclusive):
    var firstFree = -1
    var foundIdx = -1
    for i in 0 ..< ZSET_SLOTS:
      if st.zsets[i].state == KV_EMPTY:
        if firstFree < 0:
          firstFree = i
      elif st.zsets[i].keyHash == kh and fixedEq(st.zsets[i].key, key) and fixedEq(st.zsets[i].member, member):
        foundIdx = i
        break
    if foundIdx >= 0:
      st.zsets[foundIdx].score = score
      discard (addr st.sets).addFetch(1'i64)
    else:
      if firstFree < 0:
        raise newException(ValueError, "Sorted set pool is full (max " & $ZSET_SLOTS & " entries)")
      let slot = addr st.zsets[firstFree]
      slot.state = KV_OCCUPIED
      slot.keyHash = kh
      slot.key.setStr(key)
      slot.member.setStr(member)
      slot.score = score
      discard (addr st.sets).addFetch(1'i64)
      addedNew = true
  addedNew

proc redis_zincrby*(key: string, delta: float64, member: string): float64 {.volatile.} =
  ## Increments member's score in sorted set key by delta (creating if absent).
  validateKey(key, 64, "key")
  validateKey(member, 64, "member")
  if classify(delta) in {fcNan, fcInf, fcNegInf}:
    raise newException(ValueError, "sorted set delta must be finite")

  let st = ensureRedisState()
  let kh = fnv1a64(key)

  var outScore = 0.0
  withLock(redisLock(LOCK_SET_ZSET), lwExclusive):
    var firstFree = -1
    var foundIdx = -1
    for i in 0 ..< ZSET_SLOTS:
      if st.zsets[i].state == KV_EMPTY:
        if firstFree < 0:
          firstFree = i
      elif st.zsets[i].keyHash == kh and fixedEq(st.zsets[i].key, key) and fixedEq(st.zsets[i].member, member):
        foundIdx = i
        break
    if foundIdx >= 0:
      let nextScore = st.zsets[foundIdx].score + delta
      if classify(nextScore) in {fcNan, fcInf, fcNegInf}:
        raise newException(ValueError, "sorted set score overflow")
      st.zsets[foundIdx].score = nextScore
      discard (addr st.sets).addFetch(1'i64)
      outScore = nextScore
    else:
      if firstFree < 0:
        raise newException(ValueError, "Sorted set pool is full (max " & $ZSET_SLOTS & " entries)")
      let slot = addr st.zsets[firstFree]
      slot.state = KV_OCCUPIED
      slot.keyHash = kh
      slot.key.setStr(key)
      slot.member.setStr(member)
      slot.score = delta
      discard (addr st.sets).addFetch(1'i64)
      outScore = delta
  outScore

proc redis_zscore*(key: string, member: string): Option[float64] {.volatile.} =
  ## Returns the score of member in sorted set key, or NULL if absent.
  validateKey(key, 64, "key")
  validateKey(member, 64, "member")
  let st = ensureRedisState()
  let kh = fnv1a64(key)

  var outScore = none(float64)
  withLock(redisLock(LOCK_SET_ZSET), lwShared):
    for i in 0 ..< ZSET_SLOTS:
      if st.zsets[i].state == KV_OCCUPIED and st.zsets[i].keyHash == kh and
         fixedEq(st.zsets[i].key, key) and fixedEq(st.zsets[i].member, member):
        outScore = some(st.zsets[i].score)
        break
  outScore

proc redis_zrem*(key: string, member: string): bool {.volatile.} =
  ## Removes member from sorted set key.
  validateKey(key, 64, "key")
  validateKey(member, 64, "member")
  let st = ensureRedisState()
  let kh = fnv1a64(key)

  var removed = false
  withLock(redisLock(LOCK_SET_ZSET), lwExclusive):
    for i in 0 ..< ZSET_SLOTS:
      if st.zsets[i].state == KV_OCCUPIED and st.zsets[i].keyHash == kh and
         fixedEq(st.zsets[i].key, key) and fixedEq(st.zsets[i].member, member):
        st.zsets[i].state = KV_EMPTY
        st.zsets[i].key.len = 0
        st.zsets[i].member.len = 0
        st.zsets[i].score = 0.0
        discard (addr st.dels).addFetch(1'i64)
        removed = true
        break
  removed

proc redis_zcard*(key: string): int32 {.volatile.} =
  ## Returns cardinality of sorted set key.
  validateKey(key, 64, "key")
  let st = ensureRedisState()
  let kh = fnv1a64(key)
  var cnt = 0'i32

  withLock(redisLock(LOCK_SET_ZSET), lwShared):
    for i in 0 ..< ZSET_SLOTS:
      if st.zsets[i].state == KV_OCCUPIED and st.zsets[i].keyHash == kh and fixedEq(st.zsets[i].key, key):
        inc cnt
  cnt

proc redis_zrank*(key: string, member: string, descOrder: bool = false): Option[int32] {.volatile.} =
  ## Returns 0-based rank of member in sorted set (ascending by default, or descending if descOrder=true).
  validateKey(key, 64, "key")
  validateKey(member, 64, "member")
  let st = ensureRedisState()
  let kh = fnv1a64(key)
  let rows = snapshotZSetSorted(st, kh, key, descOrder)
  for r in rows:
    if r.member == member:
      return some(r.rank)
  none(int32)

proc collectZSetSlice(key: string, startIdx, stopIdx: int32, descOrder: bool): seq[redis_zset_row] {.noSql, trusted.} =
  validateKey(key, 64, "key")
  let st = ensureRedisState()
  let kh = fnv1a64(key)
  let rows = snapshotZSetSorted(st, kh, key, descOrder)
  let sl = normalizeSlice(rows.len, startIdx, stopIdx)
  var outRows: seq[redis_zset_row] = @[]
  if sl.ok:
    for i in sl.s .. sl.e:
      outRows.add(rows[i])
  outRows

iterator redis_zrange*(key: string, startIdx: int32, stopIdx: int32): redis_zset_row {.volatile.} =
  ## Returns sorted set entries by ascending score (supports negative indices).
  let rows = collectZSetSlice(key, startIdx, stopIdx, descOrder = false)
  for r in rows:
    yield r

iterator redis_zrevrange*(key: string, startIdx: int32, stopIdx: int32): redis_zset_row {.volatile.} =
  ## Returns sorted set entries by descending score (supports negative indices).
  let rows = collectZSetSlice(key, startIdx, stopIdx, descOrder = true)
  for r in rows:
    yield r
