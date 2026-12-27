import std/[algorithm, options, strutils]
import pgxcrown

pgxExtension:
  version = "0.1.0"
  comment = "Custom Aggregates v1 E2E verification suite"
  relocatable = true
  trusted = true

# 1a. distinct Scalar: MySum (initcond = "0", combine, parallelSafe, no finalize)
type MySum* {.pgxAggregate(initcond = "0", parallelSafe = true).} = distinct int64

proc step*(s: var MySum, v: int64) =
  s = MySum(int64(s) + v)

proc combine*(dst: var MySum, src: MySum) =
  dst = MySum(int64(dst) + int64(src))

# 1b. distinct string varlena state
type JoinText* {.pgxAggregate(initcond = "", parallelSafe = true).} = distinct string

proc step*(s: var JoinText, v: string) =
  if string(s).len == 0:
    s = JoinText(v)
  else:
    s = JoinText(string(s) & "," & v)

proc combine*(dst: var JoinText, src: JoinText) =
  if string(dst).len == 0:
    dst = src
  elif string(src).len > 0:
    dst = JoinText(string(dst) & "," & string(src))

# 2. object POD: RunningAvg (auto POD serialize/deserialize, parallelSafe)
type RunningAvg* {.pgxAggregate(parallelSafe = true).} = object
  total: float64
  count: int64

proc step*(s: var RunningAvg, v: float64) =
  s.total += v
  s.count += 1

proc combine*(dst: var RunningAvg, src: RunningAvg) =
  dst.total += src.total
  dst.count += src.count

proc finalize*(s: RunningAvg): float64 =
  s.total / float64(s.count)

# 3. object with custom init + onEmpty (empty table returns non-NULL default)
type BoundedSum* {.pgxAggregate(parallelSafe = true).} = object
  total: int64
  hasRow: bool

proc init*(_: typedesc[BoundedSum]): BoundedSum =
  BoundedSum(total: 100'i64, hasRow: false)

proc onEmpty*(_: typedesc[BoundedSum]): int64 =
  -1'i64

proc step*(s: var BoundedSum, v: int64) =
  s.total += v
  s.hasRow = true

proc combine*(dst: var BoundedSum, src: BoundedSum) =
  if src.hasRow:
    if not dst.hasRow:
      dst = src
    else:
      dst.total += (src.total - 100'i64)

proc finalize*(s: BoundedSum): int64 =
  s.total

# 4. object with ARC fields: TopK (seq[string], Option[string], custom serialize/deserialize, multi-arg)
type TopK* {.pgxAggregate(parallelSafe = true).} = object
  limitK: int32
  items: seq[string]
  best: Option[string]

proc trimTopK(s: var TopK) =
  if s.items.len > 1:
    s.items.sort(proc(a, b: string): int = cmp(b, a))
  let k = max(1'i32, s.limitK)
  if s.items.len > int(k):
    s.items.setLen(int(k))
  if s.items.len > 0:
    s.best = some(s.items[0])
  else:
    s.best = none(string)

proc step*(s: var TopK, label: string, k: int32) =
  if s.limitK <= 0'i32 or k > s.limitK:
    s.limitK = k
  s.items.add(label)
  trimTopK(s)

proc combine*(dst: var TopK, src: TopK) =
  if src.limitK > dst.limitK:
    dst.limitK = src.limitK
  for it in src.items:
    dst.items.add(it)
  trimTopK(dst)

proc finalize*(s: TopK): string =
  let head = if s.best.isSome: s.best.get else: "<none>"
  head & ":" & s.items.join("|")

proc appendU32(buf: var seq[byte], v: uint32) =
  buf.add(byte(v and 0xff'u32))
  buf.add(byte((v shr 8) and 0xff'u32))
  buf.add(byte((v shr 16) and 0xff'u32))
  buf.add(byte((v shr 24) and 0xff'u32))

proc readU32(data: seq[byte], pos: var int): uint32 =
  if pos + 4 > data.len:
    raise newException(ValueError, "truncated TopK serialized state")
  result = uint32(data[pos]) or
           (uint32(data[pos + 1]) shl 8) or
           (uint32(data[pos + 2]) shl 16) or
           (uint32(data[pos + 3]) shl 24)
  pos += 4

proc serialize*(s: TopK): PgBytea =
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

proc deserialize*(buf: PgBytea, dst: var TopK) =
  let data = buf.toBytes()
  var pos = 0
  dst.limitK = int32(readU32(data, pos))
  let count = int(readU32(data, pos))
  dst.items = newSeq[string](count)
  for i in 0 ..< count:
    let slen = int(readU32(data, pos))
    if pos + slen > data.len:
      raise newException(ValueError, "truncated TopK item")
    var s = newString(slen)
    for j in 0 ..< slen:
      s[j] = char(data[pos + j])
    pos += slen
    dst.items[i] = s
  if pos >= data.len:
    raise newException(ValueError, "truncated TopK best flag")
  let hasBest = data[pos] != 0'u8
  pos += 1
  if hasBest:
    let blen = int(readU32(data, pos))
    if pos + blen > data.len:
      raise newException(ValueError, "truncated TopK best")
    var b = newString(blen)
    for j in 0 ..< blen:
      b[j] = char(data[pos + j])
    pos += blen
    dst.best = some(b)
  else:
    dst.best = none(string)

# 5. object with finalfuncModify = "read_write" returning Option[seq[string]]
type UniqueTags* {.pgxAggregate(finalfuncModify = "read_write").} = object
  tags: seq[string]

proc step*(s: var UniqueTags, tag: string) =
  if tag notin s.tags:
    s.tags.add(tag)

proc finalize*(s: var UniqueTags): Option[seq[string]] =
  if s.tags.len == 0:
    return none(seq[string])
  s.tags.sort()
  return some(s.tags)

# 6. 0-arg aggregate (*)
type RowCounter* {.pgxAggregate(initcond = "0", parallelSafe = true).} = distinct int64

proc step*(s: var RowCounter) =
  s = RowCounter(int64(s) + 1'i64)

proc combine*(dst: var RowCounter, src: RowCounter) =
  dst = RowCounter(int64(dst) + int64(src))

# 7. Overloaded aggregates (same SQL name, different input types)
type AggTotalI64* {.pgxAggregate(name = "agg_total", initcond = "0", parallelSafe = true).} = distinct int64
type AggTotalF64* {.pgxAggregate(name = "agg_total", initcond = "0", parallelSafe = true).} = distinct float64

proc step*(s: var AggTotalI64, v: int64) =
  s = AggTotalI64(int64(s) + v)

proc combine*(dst: var AggTotalI64, src: AggTotalI64) =
  dst = AggTotalI64(int64(dst) + int64(src))

proc step*(s: var AggTotalF64, v: float64) =
  s = AggTotalF64(float64(s) + v)

proc combine*(dst: var AggTotalF64, src: AggTotalF64) =
  dst = AggTotalF64(float64(dst) + float64(src))

# Helper UDF for forced ERROR abort test during TopK aggregation
proc agg_fail_on_sentinel*(v: int32): string {.immutable, parallelSafe.} =
  if v == 42'i32:
    raise newException(ValueError, "forced abort during aggregate")
  "val_" & align($v, 4, '0')
