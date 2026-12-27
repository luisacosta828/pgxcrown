## Zero-copy, NUL-safe binary buffer (`bytea`) for PostgreSQL in **Pgxcrown**.
##
## `PgBytea` is implemented as an **object variant** with private storage fields:
##
## - `pbsEmpty`: zero-length binary value (default initialized value).
## - `pbsBorrowed`: zero-copy borrowed view over detoasted PostgreSQL `bytea`
##   memory or a caller-owned buffer.
## - `pbsOwned`: ARC-managed `seq[byte]` buffer preserving embedded `0x00` bytes.

import std/[hashes, json, os]
import ./basic

const PgxCHeadersDir = currentSourcePath.parentDir.parentDir / "c_headers"
{.passC: "-I" & quoteShell(PgxCHeadersDir).}

{.push header: "pgx_types.h".}
proc pgx_detoast_bytea(d: Datum): pointer {.importc.}
proc pgx_bytea_len(p: pointer): csize_t {.importc.}
proc pgx_bytea_data(p: pointer): pointer {.importc.}
proc pgx_alloc_bytea(src: pointer, len: csize_t): Datum {.importc.}
{.pop.}

type
  PgByteaStorage* = enum
    ## Discriminator describing how a `PgBytea` stores its binary payload.
    pbsEmpty
    pbsBorrowed
    pbsOwned

  PgBytea* = object
    ## Binary PostgreSQL `bytea` value or zero-copy detoasted view.
    ## Embedded NUL (`0x00`) bytes are preserved in full.
    case storage*: PgByteaStorage
    of pbsEmpty:
      discard
    of pbsBorrowed:
      raw: pointer
      dataPtr: ptr UncheckedArray[byte]
      viewLen: int
    of pbsOwned:
      owned: seq[byte]

proc pgxByteaReadPtr(b: PgBytea): ptr UncheckedArray[byte] {.inline, noSideEffect, tags: [].} =
  case b.storage
  of pbsEmpty: nil
  of pbsBorrowed: b.dataPtr
  of pbsOwned:
    if b.owned.len > 0:
      cast[ptr UncheckedArray[byte]](unsafeAddr b.owned[0])
    else:
      nil

proc pgxByteaReadBuf*(b: PgBytea): lent array[0 .. 0x3fffffff, byte] {.inline, noSideEffect, tags: [].} =
  ## Internal read-only buffer helper returning a `lent` view so `toOpenArray`
  ## cannot mutate borrowed PostgreSQL buffers and never copies owned storage.
  var emptyDummy {.global.}: byte
  case b.storage
  of pbsEmpty:
    {.cast(noSideEffect).}:
      return cast[ptr array[0 .. 0x3fffffff, byte]](addr emptyDummy)[]
  of pbsBorrowed:
    if b.dataPtr != nil:
      return cast[ptr array[0 .. 0x3fffffff, byte]](b.dataPtr)[]
    {.cast(noSideEffect).}:
      return cast[ptr array[0 .. 0x3fffffff, byte]](addr emptyDummy)[]
  of pbsOwned:
    if b.owned.len > 0:
      return cast[ptr array[0 .. 0x3fffffff, byte]](unsafeAddr b.owned[0])[]
    {.cast(noSideEffect).}:
      return cast[ptr array[0 .. 0x3fffffff, byte]](addr emptyDummy)[]

proc initPgBytea*(): PgBytea {.inline, noSideEffect, tags: [].} =
  ## Initializes an empty `PgBytea`.
  PgBytea(storage: pbsEmpty)

proc initPgByteaView*(data: pointer, length: int): PgBytea {.inline, noSideEffect, tags: [].} =
  ## Wraps an existing buffer as a zero-copy borrowed `PgBytea` view.
  if length <= 0 or data == nil:
    return PgBytea(storage: pbsEmpty)
  PgBytea(storage: pbsBorrowed, raw: nil, dataPtr: cast[ptr UncheckedArray[byte]](data), viewLen: length)

proc toPgBytea*(bytes: openArray[byte]): PgBytea {.noSideEffect, tags: [].} =
  ## Copies an `openArray[byte]` into an owned, NUL-safe `PgBytea`.
  if bytes.len == 0:
    return PgBytea(storage: pbsEmpty)
  var buf = newSeq[byte](bytes.len)
  copyMem(addr buf[0], unsafeAddr bytes[0], bytes.len)
  PgBytea(storage: pbsOwned, owned: move(buf))

proc toPgBytea*(s: string): PgBytea {.noSideEffect, tags: [].} =
  ## Copies raw bytes from a Nim `string` (including embedded `\0` bytes) into an owned `PgBytea`.
  if s.len == 0:
    return PgBytea(storage: pbsEmpty)
  var buf = newSeq[byte](s.len)
  copyMem(addr buf[0], unsafeAddr s[0], s.len)
  PgBytea(storage: pbsOwned, owned: move(buf))

proc hexNibble(ch: char): int {.inline, noSideEffect, raises: [ValueError], tags: [].} =
  case ch
  of '0'..'9': ord(ch) - ord('0')
  of 'a'..'f': ord(ch) - ord('a') + 10
  of 'A'..'F': ord(ch) - ord('A') + 10
  else:
    raise newException(ValueError, "Invalid hexadecimal character in bytea literal: '" & ch & "'")

proc fromHexBytea*(hexStr: openArray[char]): PgBytea {.noSideEffect, raises: [ValueError], tags: [].} =
  ## Parses a PostgreSQL hex-encoded bytea literal (`\x...` or plain hex) into `PgBytea`.
  var startIdx = 0
  if hexStr.len >= 2 and hexStr[0] == '\\' and (hexStr[1] == 'x' or hexStr[1] == 'X'):
    startIdx = 2
  elif hexStr.len >= 3 and hexStr[0] == '\\' and hexStr[1] == '\\' and (hexStr[2] == 'x' or hexStr[2] == 'X'):
    startIdx = 3
  let digitCount = hexStr.len - startIdx
  if digitCount == 0:
    return PgBytea(storage: pbsEmpty)
  if (digitCount and 1) != 0:
    raise newException(ValueError, "Hex bytea string must have an even number of digits")
  let byteLen = digitCount shr 1
  var buf = newSeq[byte](byteLen)
  for i in 0 ..< byteLen:
    let hi = hexNibble(hexStr[startIdx + i * 2])
    let lo = hexNibble(hexStr[startIdx + i * 2 + 1])
    buf[i] = byte((hi shl 4) or lo)
  PgBytea(storage: pbsOwned, owned: move(buf))

proc len*(b: PgBytea): int {.inline, noSideEffect, tags: [].} =
  ## Returns the byte length of `b`.
  case b.storage
  of pbsEmpty: 0
  of pbsBorrowed: b.viewLen
  of pbsOwned: b.owned.len

template low*(b: PgBytea): int = 0
template high*(b: PgBytea): int = b.len - 1

proc isEmpty*(b: PgBytea): bool {.inline, noSideEffect, tags: [].} =
  ## Returns `true` when `b` holds zero bytes.
  b.len == 0

proc isBorrowed*(b: PgBytea): bool {.inline, noSideEffect, tags: [].} =
  ## Returns `true` when `b` borrows external memory without copying.
  b.storage == pbsBorrowed

proc isOwned*(b: PgBytea): bool {.inline, noSideEffect, tags: [].} =
  ## Returns `true` when `b` owns its byte buffer via ARC.
  b.storage == pbsOwned

proc `[]`*(b: PgBytea, idx: Natural): byte {.inline, noSideEffect, tags: [].} =
  ## Bounds-checked byte access. Raises `IndexDefect` when out of bounds.
  let total = b.len
  if idx >= total:
    raise newException(IndexDefect, "PgBytea index " & $idx & " out of bounds (len: " & $total & ")")
  let p = pgxByteaReadPtr(b)
  p[idx]

proc `[]`*(b: PgBytea, slice: HSlice[int, int]): PgBytea {.noSideEffect, tags: [].} =
  ## Returns a sub-slice of `b` (zero-copy when backed by borrowed memory).
  let total = b.len
  let a = max(0, slice.a)
  let c = min(total - 1, slice.b)
  if a > c or total == 0:
    return PgBytea(storage: pbsEmpty)
  let subLen = c - a + 1
  case b.storage
  of pbsEmpty:
    PgBytea(storage: pbsEmpty)
  of pbsOwned:
    toPgBytea(b.owned.toOpenArray(a, c))
  of pbsBorrowed:
    let subPtr = cast[ptr UncheckedArray[byte]](cast[uint](b.dataPtr) + cast[uint](a))
    PgBytea(storage: pbsBorrowed, raw: b.raw, dataPtr: subPtr, viewLen: subLen)

iterator items*(b: PgBytea): byte =
  let n = b.len
  let p = pgxByteaReadPtr(b)
  for i in 0 ..< n:
    yield p[i]

iterator pairs*(b: PgBytea): (int, byte) =
  let n = b.len
  let p = pgxByteaReadPtr(b)
  for i in 0 ..< n:
    yield (i, p[i])

template toOpenArray*(b: PgBytea, first, last: int): untyped =
  toOpenArray(pgxByteaReadBuf(b), first, last)

template toOpenArray*(b: PgBytea): untyped =
  when compiles(unsafeAddr(b)):
    toOpenArray(pgxByteaReadBuf(b), 0, b.len - 1)
  else:
    let pgxByteaTmp = b
    toOpenArray(pgxByteaReadBuf(pgxByteaTmp), 0, pgxByteaTmp.len - 1)

proc toBytes*(b: PgBytea): seq[byte] {.noSideEffect, tags: [].} =
  ## Materializes all bytes into a new `seq[byte]`, preserving embedded NULs.
  let n = b.len
  if n == 0:
    return @[]
  result = newSeq[byte](n)
  copyMem(addr result[0], pgxByteaReadPtr(b), n)

proc toRawString*(b: PgBytea): string {.noSideEffect, tags: [].} =
  ## Copies all bytes into a Nim `string` (embedded NUL bytes are preserved).
  let n = b.len
  if n == 0:
    return ""
  result = newString(n)
  copyMem(addr result[0], pgxByteaReadPtr(b), n)

const HexDigitsLower = "0123456789abcdef"

proc toHexBytea*(b: PgBytea, prefix: bool = true): string {.noSideEffect, tags: [].} =
  ## Formats `PgBytea` in PostgreSQL hex format (`\x...`) or raw lowercase hex.
  let n = b.len
  let offset = if prefix: 2 else: 0
  result = newString(offset + n * 2)
  if prefix:
    result[0] = '\\'
    result[1] = 'x'
  let p = pgxByteaReadPtr(b)
  for i in 0 ..< n:
    let val = int(p[i])
    result[offset + i * 2] = HexDigitsLower[(val shr 4) and 0xF]
    result[offset + i * 2 + 1] = HexDigitsLower[val and 0xF]

proc `$`*(b: PgBytea): string {.inline, noSideEffect, tags: [].} =
  toHexBytea(b, prefix = true)

proc `%`*(b: PgBytea): JsonNode {.inline, noSideEffect, tags: [].} =
  {.cast(tags: []).}:
    newJString(toHexBytea(b, prefix = true))

proc `==`*(a, b: PgBytea): bool {.noSideEffect, tags: [].} =
  let na = a.len
  if na != b.len: return false
  if na == 0: return true
  let pa = pgxByteaReadPtr(a)
  let pb = pgxByteaReadPtr(b)
  if pa == pb: return true
  equalMem(pa, pb, na)

proc `==`*(a: PgBytea, b: openArray[byte]): bool {.noSideEffect, tags: [].} =
  let na = a.len
  if na != b.len: return false
  if na == 0: return true
  equalMem(pgxByteaReadPtr(a), unsafeAddr b[0], na)

proc `==`*(a: openArray[byte], b: PgBytea): bool {.inline, noSideEffect, tags: [].} =
  b == a

proc `<`*(a, b: PgBytea): bool {.noSideEffect, tags: [].} =
  let na = a.len
  let nb = b.len
  let minLen = min(na, nb)
  if minLen > 0:
    let cmp = cmpMem(pgxByteaReadPtr(a), pgxByteaReadPtr(b), minLen)
    if cmp != 0: return cmp < 0
  na < nb

proc `<=`*(a, b: PgBytea): bool {.inline, noSideEffect, tags: [].} =
  (a == b) or (a < b)

proc hash*(b: PgBytea): Hash {.noSideEffect, tags: [].} =
  var h: Hash = 0
  let n = b.len
  let p = pgxByteaReadPtr(b)
  for i in 0 ..< n:
    h = h !& int(p[i])
  !$h

# -----------------------------------------------------------------------------
# Extraction & Return FFI for PostgreSQL Datum
# -----------------------------------------------------------------------------

proc getPgBytea*(datum: Datum): PgBytea {.noSideEffect, tags: [].} =
  ## Extracts a zero-copy `PgBytea` view from a PostgreSQL `bytea` `Datum`.
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      if datum == Datum(0):
        return PgBytea(storage: pbsEmpty)
      let p = pgx_detoast_bytea(datum)
      if p == nil:
        return PgBytea(storage: pbsEmpty)
      let length = int(pgx_bytea_len(p))
      if length <= 0:
        return PgBytea(storage: pbsEmpty)
      let data = cast[ptr UncheckedArray[byte]](pgx_bytea_data(p))
      PgBytea(storage: pbsBorrowed, raw: p, dataPtr: data, viewLen: length)

proc returnPgBytea*(b: PgBytea): Datum {.noSideEffect, tags: [].} =
  ## Serializes a `PgBytea` (preserving embedded NUL bytes) to a PostgreSQL `bytea` `Datum`.
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      let n = b.len
      if n == 0:
        return pgx_alloc_bytea(nil, 0)
      pgx_alloc_bytea(cast[pointer](pgxByteaReadPtr(b)), csize_t(n))

proc returnPgBytea*(bytes: openArray[byte]): Datum {.inline, noSideEffect, tags: [].} =
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      if bytes.len == 0:
        return pgx_alloc_bytea(nil, 0)
      pgx_alloc_bytea(unsafeAddr bytes[0], csize_t(bytes.len))
