## Bounded ring-buffer event streams and transactional Pub/Sub via PostgreSQL's
## `Async_Notify` (`LISTEN`/`NOTIFY` fires only on transaction `COMMIT`).
## Builds on Lessons 06 (composite `SETOF`), 09 (transaction semantics), and 10.

import pgxcrown
import ./store

{.emit: """/*INCLUDESECTION*/
#include "postgres.h"
#include "commands/async.h"
""".}

{.emit: """
static void pgx_kv_async_notify(const char *channel, const char *payload) {
  Async_Notify(channel, payload);
}
""".}

proc cPgxKvAsyncNotify(channel, payload: cstring) {.importc: "pgx_kv_async_notify", nodecl.}

proc doAsyncNotify(ch, pl: string) {.noSql.} =
  try:
    pgTry:
      cPgxKvAsyncNotify(cstring(ch), cstring(pl))
  except PostgresError as e:
    raise newException(ValueError, e.msg)

proc kv_publish*(channel: string, payload: string): int64 {.volatile.} =
  ## Publishes a transactional notification using PostgreSQL LISTEN/NOTIFY (delivered on COMMIT).
  validateKey(channel, 64, "channel")
  if payload.len >= 8000:
    raise newException(ValueError, "payload length exceeds PostgreSQL NOTIFY limit (7999 bytes)")

  let st = ensureKvState()
  doAsyncNotify(channel, payload)

  int64((addr st.publishedMsgs).addFetch(1'i64))

proc findOrAllocStream(st: ptr KvCacheShmem, nh: uint64, stream: string, createIfMissing: bool): int {.noSql.} =
  var freeIdx = -1
  for i in 0 ..< STREAM_MAX:
    if st.streams[i].active == KV_EMPTY:
      if freeIdx < 0:
        freeIdx = i
    elif st.streams[i].nameHash == nh and fixedEq(st.streams[i].name, stream):
      return i
  if not createIfMissing:
    return -1
  if freeIdx < 0:
    raise newException(ValueError, "Maximum number of streams (" & $STREAM_MAX & ") reached")
  let q = addr st.streams[freeIdx]
  q.active = KV_OCCUPIED
  q.nameHash = nh
  q.name.setStr(stream)
  q.head = 0'u32
  q.count = 0'u32
  q.totalAdded = 0'u64
  q.lastMs = 0'i64
  q.lastSeq = 0'u32
  freeIdx

proc kv_xadd*(stream: string, payload: string): string {.volatile.} =
  ## Appends an event to a bounded ring-buffer stream (MAXLEN = 128), returning "<ms>-<seq>".
  validateKey(stream, 64, "stream")
  validateVal(payload, 160, "payload")
  let st = ensureKvState()
  let nh = fnv1a64(stream)
  let now = nowMs()

  var genId = ""
  withLock(kvLock(LOCK_STREAM_PUBSUB), lwExclusive):
    let idx = findOrAllocStream(st, nh, stream, createIfMissing = true)
    let q = addr st.streams[idx]
    var idMs = now
    var idSeq = 0'u32
    if q.totalAdded > 0'u64 and now <= q.lastMs:
      idMs = q.lastMs
      idSeq = q.lastSeq + 1'u32
    q.lastMs = idMs
    q.lastSeq = idSeq
    inc q.totalAdded

    var writeSlot: int
    if int(q.count) < STREAM_CAP:
      writeSlot = (int(q.head) + int(q.count)) mod STREAM_CAP
      inc q.count
    else:
      # Ring buffer full: overwrite oldest entry and advance head (MAXLEN behavior).
      writeSlot = int(q.head)
      q.head = uint32((int(q.head) + 1) mod STREAM_CAP)

    let ent = addr q.entries[writeSlot]
    ent.idMs = idMs
    ent.idSeq = idSeq
    ent.payload.setStr(payload)
    discard (addr st.sets).addFetch(1'i64)
    genId = $idMs & "-" & $idSeq
  genId

proc kv_xlen*(stream: string): int32 {.volatile.} =
  ## Returns the current number of buffered entries in a stream.
  validateKey(stream, 64, "stream")
  let st = ensureKvState()
  let nh = fnv1a64(stream)

  var curLen = 0'i32
  withLock(kvLock(LOCK_STREAM_PUBSUB), lwShared):
    let idx = findOrAllocStream(st, nh, stream, createIfMissing = false)
    if idx >= 0:
      curLen = int32(st.streams[idx].count)
  curLen

proc collectStreamRows(stream: string, limitCount: int32): seq[kv_stream_row] {.noSql, trusted.} =
  validateKey(stream, 64, "stream")
  if limitCount < 0'i32:
    raise newException(ValueError, "limitCount must be >= 0")

  let st = ensureKvState()
  let nh = fnv1a64(stream)
  var rows: seq[kv_stream_row] = @[]

  if limitCount > 0'i32:
    withLock(kvLock(LOCK_STREAM_PUBSUB), lwShared):
      let idx = findOrAllocStream(st, nh, stream, createIfMissing = false)
      if idx >= 0:
        let q = addr st.streams[idx]
        let toTake = min(int(q.count), int(limitCount))
        for i in 0 ..< toTake:
          let pos = (int(q.head) + i) mod STREAM_CAP
          let ent = addr q.entries[pos]
          rows.add(kv_stream_row(
            entry_id: $ent.idMs & "-" & $ent.idSeq,
            payload: $ent.payload
          ))
  rows

iterator kv_xrange*(stream: string, limitCount: int32 = 100): kv_stream_row {.volatile.} =
  ## Reads up to limitCount entries from a stream in chronological order.
  let rows = collectStreamRows(stream, limitCount)
  for r in rows:
    yield r
