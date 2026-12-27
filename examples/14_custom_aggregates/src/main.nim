## ============================================================================
## Lesson 14: Declarative Custom Aggregates (`{.pgxAggregate.}`)
## ============================================================================
## Builds on : Lessons 03–06 (types, rich binary types, ARC lifetime)
## Teaches   : Defunctionalized closure aggregates with a single pragma:
##             - `distinct Scalar` direct `STYPE` (zero-alloc accumulator,
##               optional `finalize`, native `INITCOND` and `PARALLEL = SAFE`)
##             - `object` POD state (`STYPE = internal`, auto `copyMem`
##               serialization/deserialization for `PARALLEL = SAFE`)
##             - Custom `init` and `onEmpty` `mixin` hooks
##             - ARC-managed `object` state (`seq[string]`, `Option[string]`)
##               with custom `PgBytea` `serialize`/`deserialize`, safe
##               `aggcontext` switching, and `MemoryContextCallback` cleanup
## Next      : Lesson 14 complete — see examples/README.md for benchmarks.
## ============================================================================

import std/[algorithm, options, strutils]
import pgxcrown

pgxExtension:
  version = "0.1.0"
  comment = "Pgxcrown example 14: declarative custom aggregates"
  relocatable = true
  trusted = true

# 1. `distinct Scalar` direct STYPE (`bigint`, zero allocations per group)
#    `finalize` is optional — PostgreSQL returns the final `int64` directly.
type Ex14Sum* {.pgxAggregate(name = "ex14_sum", initcond = "0", parallelSafe = true).} = distinct int64

proc step*(s: var Ex14Sum, val: int64) =
  s = Ex14Sum(int64(s) + val)

proc combine*(dst: var Ex14Sum, src: Ex14Sum) =
  dst = Ex14Sum(int64(dst) + int64(src))

# 2. POD `object` (`STYPE = internal`) — `serialize`/`deserialize` are
#    auto-generated via `supportsCopyMem` so `PARALLEL = SAFE` works out of the box.
type Ex14Avg* {.pgxAggregate(name = "ex14_avg", parallelSafe = true).} = object
  total: float64
  count: int64

proc step*(s: var Ex14Avg, val: float64) =
  s.total += val
  s.count += 1

proc combine*(dst: var Ex14Avg, src: Ex14Avg) =
  dst.total += src.total
  dst.count += src.count

proc finalize*(s: Ex14Avg): float64 =
  s.total / float64(s.count)

# 3. Custom `init` + `onEmpty` `mixin` hooks
#    Returns `0.0` (instead of SQL `NULL`) on an empty group, ignoring <= 0 values.
type Ex14MinPos* {.pgxAggregate: "ex14_min_pos".} = object
  best: float64
  seen: bool

proc init*(_: typedesc[Ex14MinPos]): Ex14MinPos =
  Ex14MinPos(best: Inf, seen: false)

proc onEmpty*(_: typedesc[Ex14MinPos]): float64 =
  0.0

proc step*(s: var Ex14MinPos, val: float64) =
  if val > 0.0 and val < s.best:
    s.best = val
    s.seen = true

proc finalize*(s: Ex14MinPos): Option[float64] =
  if s.seen: some(s.best) else: none(float64)

# 4. ARC-managed `object` (`seq[string]` + `Option[string]`) with custom
#    `PgBytea` serialization for `PARALLEL = SAFE` and safe `=destroy` cleanup.
type Ex14TopK* {.pgxAggregate(name = "ex14_topk", parallelSafe = true).} = object
  limitK: int32
  items: seq[string]
  best: Option[string]

proc trimTopK(s: var Ex14TopK) =
  if s.items.len > 1:
    s.items.sort(proc(a, b: string): int = cmp(b, a))
  let k = max(1'i32, s.limitK)
  if s.items.len > int(k):
    s.items.setLen(int(k))
  if s.items.len > 0:
    s.best = some(s.items[0])
  else:
    s.best = none(string)

proc step*(s: var Ex14TopK, label: string, k: int32) =
  if s.limitK <= 0'i32 or k > s.limitK:
    s.limitK = k
  s.items.add(label)
  trimTopK(s)

proc combine*(dst: var Ex14TopK, src: Ex14TopK) =
  if src.limitK > dst.limitK:
    dst.limitK = src.limitK
  for item in src.items:
    dst.items.add(item)
  trimTopK(dst)

proc finalize*(s: Ex14TopK): string =
  let head = if s.best.isSome: s.best.get else: "<none>"
  head & ":" & s.items.join("|")

proc appendU32(buf: var seq[byte], v: uint32) =
  buf.add(byte(v and 0xff'u32))
  buf.add(byte((v shr 8) and 0xff'u32))
  buf.add(byte((v shr 16) and 0xff'u32))
  buf.add(byte((v shr 24) and 0xff'u32))

proc readU32(data: seq[byte], pos: var int): uint32 =
  if pos + 4 > data.len:
    raise newException(ValueError, "truncated Ex14TopK state")
  result = uint32(data[pos]) or
           (uint32(data[pos + 1]) shl 8) or
           (uint32(data[pos + 2]) shl 16) or
           (uint32(data[pos + 3]) shl 24)
  pos += 4

proc serialize*(s: Ex14TopK): PgBytea =
  var buf: seq[byte] = @[]
  appendU32(buf, uint32(s.limitK))
  appendU32(buf, uint32(s.items.len))
  for it in s.items:
    appendU32(buf, uint32(it.len))
    for ch in it:
      buf.add(byte(ord(ch)))
  if s.best.isSome:
    buf.add(1'u8)
    let b = s.best.get
    appendU32(buf, uint32(b.len))
    for ch in b:
      buf.add(byte(ord(ch)))
  else:
    buf.add(0'u8)
  toPgBytea(buf)

proc deserialize*(buf: PgBytea, dst: var Ex14TopK) =
  let data = buf.toBytes()
  var pos = 0
  dst.limitK = int32(readU32(data, pos))
  let count = int(readU32(data, pos))
  dst.items = newSeq[string](count)
  for i in 0 ..< count:
    let slen = int(readU32(data, pos))
    if pos + slen > data.len:
      raise newException(ValueError, "truncated Ex14TopK item")
    var item = newString(slen)
    for j in 0 ..< slen:
      item[j] = char(data[pos + j])
    pos += slen
    dst.items[i] = item
  if pos >= data.len:
    raise newException(ValueError, "truncated Ex14TopK best flag")
  let hasBest = data[pos] != 0'u8
  pos += 1
  if hasBest:
    let blen = int(readU32(data, pos))
    if pos + blen > data.len:
      raise newException(ValueError, "truncated Ex14TopK best")
    var best = newString(blen)
    for j in 0 ..< blen:
      best[j] = char(data[pos + j])
    pos += blen
    dst.best = some(best)
  else:
    dst.best = none(string)
