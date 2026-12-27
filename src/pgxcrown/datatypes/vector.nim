## Read-only zero-copy vector view (`PgVector[T]`) for PostgreSQL 1D arrays.
##
## `PgVector[T]` is implemented as an **immutable object variant** with private
## storage fields:
##
## - `pvkEmpty`: zero-length vector (default initialized value).
## - `pvkBorrowed`: zero-copy borrowed view over PostgreSQL `ArrayType` memory
##   (or caller-owned slice buffer). **No `[]=` mutator is exposed**, ensuring
##   PostgreSQL input `Datum` buffers can never be mutated in place.
## - `pvkOwned`: ARC-managed `seq[T]` storage with optional SQL `NULL` bitmap,
##   free of dangling self-referential pointers across copies and moves.
##
## Call `toOwned` or `@v` when you need a mutable `seq[T]` copy.

import std/[options, json]
import ./datum
import ./basic
import ../private/pg_abi

export options

type
  PgVectorKind* = enum
    ## Discriminator describing how a `PgVector[T]` stores its elements.
    pvkEmpty
    pvkBorrowed
    pvkOwned

  PgVector*[T] = object
    ## Immutable view or owned container for a 1D PostgreSQL array.
    case kind*: PgVectorKind
    of pvkEmpty:
      discard
    of pvkBorrowed:
      raw: ptr ArrayType
      viewPtr: ptr UncheckedArray[T]
      viewLen: int
    of pvkOwned:
      elems: seq[T]
      ownedHasNulls: bool
      nullBitmap: seq[bool]

proc initPgVector*[T](): PgVector[T] {.inline, noSideEffect, tags: [].} =
  ## Creates an empty `PgVector[T]`.
  PgVector[T](kind: pvkEmpty)

proc initPgVectorView*[T](data: ptr UncheckedArray[T], length: int): PgVector[T] {.inline, noSideEffect, tags: [].} =
  ## Wraps an existing contiguous buffer as a zero-copy, read-only `PgVector[T]` view.
  if length <= 0 or data == nil:
    return PgVector[T](kind: pvkEmpty)
  PgVector[T](kind: pvkBorrowed, raw: nil, viewPtr: data, viewLen: length)

proc initPgVectorBorrowedRaw*[T](arrPtr: ptr ArrayType, data: ptr UncheckedArray[T], length: int): PgVector[T] {.inline, noSideEffect, tags: [].} =
  ## Internal constructor retaining the source `ArrayType*` for zero-copy passthrough returns.
  if length <= 0 or data == nil:
    return PgVector[T](kind: pvkEmpty)
  PgVector[T](kind: pvkBorrowed, raw: arrPtr, viewPtr: data, viewLen: length)

proc toPgVector*[T](s: openArray[T]): PgVector[T] {.noSideEffect, tags: [].} =
  ## Copies `s` into an ARC-managed owned `PgVector[T]` with no SQL `NULL`s.
  if s.len == 0:
    return PgVector[T](kind: pvkEmpty)
  var copied = newSeq[T](s.len)
  for i in 0 ..< s.len:
    copied[i] = s[i]
  PgVector[T](kind: pvkOwned, elems: move(copied), ownedHasNulls: false, nullBitmap: @[])

proc initPgVectorWithNulls*[T](elems: seq[T], nullBitmap: seq[bool]): PgVector[T] {.noSideEffect, raises: [ValueError], tags: [].} =
  ## Constructs an owned `PgVector[T]` carrying a per-element SQL `NULL` bitmap.
  ## Raises `ValueError` if `elems.len != nullBitmap.len`.
  if elems.len != nullBitmap.len:
    raise newException(ValueError, "elems length (" & $elems.len & ") must match nullBitmap length (" & $nullBitmap.len & ")")
  if elems.len == 0:
    return PgVector[T](kind: pvkEmpty)
  var anyNull = false
  for flag in nullBitmap:
    if flag:
      anyNull = true
      break
  PgVector[T](kind: pvkOwned, elems: elems, ownedHasNulls: anyNull, nullBitmap: (if anyNull: nullBitmap else: @[]))

proc len*[T](v: PgVector[T]): int {.inline, noSideEffect, tags: [].} =
  ## Returns the number of elements in `v`.
  case v.kind
  of pvkEmpty: 0
  of pvkBorrowed: v.viewLen
  of pvkOwned: v.elems.len

template low*[T](v: PgVector[T]): int =
  ## Returns the lower index bound (`0`).
  0

template high*[T](v: PgVector[T]): int =
  ## Returns the upper index bound (`v.len - 1`, or `-1` when empty).
  v.len - 1

proc isEmpty*[T](v: PgVector[T]): bool {.inline, noSideEffect, tags: [].} =
  ## Returns `true` when `v` contains zero elements.
  v.len == 0

proc hasNulls*[T](v: PgVector[T]): bool {.inline, noSideEffect, tags: [].} =
  ## Returns `true` when `v` carries one or more SQL `NULL` elements.
  v.kind == pvkOwned and v.ownedHasNulls

proc isBorrowed*[T](v: PgVector[T]): bool {.inline, noSideEffect, tags: [].} =
  ## Returns `true` when `v` borrows external memory without copying.
  v.kind == pvkBorrowed

proc isOwned*[T](v: PgVector[T]): bool {.inline, noSideEffect, tags: [].} =
  ## Returns `true` when `v` owns its element buffer via ARC.
  v.kind == pvkOwned

proc pgxVectorReadPtr[T](v: PgVector[T]): ptr UncheckedArray[T] {.inline, noSideEffect, tags: [].} =
  case v.kind
  of pvkEmpty: nil
  of pvkBorrowed: v.viewPtr
  of pvkOwned:
    if v.elems.len > 0:
      cast[ptr UncheckedArray[T]](unsafeAddr v.elems[0])
    else:
      nil

proc pgxVectorReadBuf*[T](v: PgVector[T]): lent array[0 .. (0x3fffffff div sizeof(T)), T] {.inline, noSideEffect, tags: [].} =
  ## Internal read-only buffer helper returning a `lent` view so `toOpenArray`
  ## cannot be passed to `var openArray[T]` and never copies owned storage.
  var emptyDummy {.global.}: T
  case v.kind
  of pvkEmpty:
    {.cast(noSideEffect).}:
      return cast[ptr array[0 .. (0x3fffffff div sizeof(T)), T]](addr emptyDummy)[]
  of pvkBorrowed:
    if v.viewPtr != nil:
      return cast[ptr array[0 .. (0x3fffffff div sizeof(T)), T]](v.viewPtr)[]
    {.cast(noSideEffect).}:
      return cast[ptr array[0 .. (0x3fffffff div sizeof(T)), T]](addr emptyDummy)[]
  of pvkOwned:
    if v.elems.len > 0:
      return cast[ptr array[0 .. (0x3fffffff div sizeof(T)), T]](unsafeAddr v.elems[0])[]
    {.cast(noSideEffect).}:
      return cast[ptr array[0 .. (0x3fffffff div sizeof(T)), T]](addr emptyDummy)[]

proc `[]`*[T](v: PgVector[T], idx: int): T {.inline, noSideEffect, tags: [].} =
  ## Bounds-checked read-only element access. Raises `IndexDefect` out of range.
  case v.kind
  of pvkEmpty:
    raise newException(IndexDefect, "Index " & $idx & " out of bounds for PgVector of length 0")
  of pvkBorrowed:
    if idx < 0 or idx >= v.viewLen:
      raise newException(IndexDefect, "Index " & $idx & " out of bounds for PgVector of length " & $v.viewLen)
    v.viewPtr[idx]
  of pvkOwned:
    if idx < 0 or idx >= v.elems.len:
      raise newException(IndexDefect, "Index " & $idx & " out of bounds for PgVector of length " & $v.elems.len)
    v.elems[idx]

proc `[]`*[T](v: PgVector[T], slice: HSlice[int, int]): PgVector[T] {.noSideEffect, tags: [].} =
  ## Returns a sub-slice of `v` (zero-copy view for `pvkBorrowed`, owned copy for `pvkOwned`).
  let sA = slice.a
  let sB = slice.b
  let total = v.len
  if sA < 0 or (sB >= total and total > 0) or (total == 0 and (sA != 0 or sB != -1)):
    raise newException(IndexDefect, "Slice " & $sA & ".." & $sB & " out of bounds for PgVector of length " & $total)
  if sB < sA or total == 0:
    return PgVector[T](kind: pvkEmpty)
  let subLen = sB - sA + 1
  case v.kind
  of pvkEmpty:
    PgVector[T](kind: pvkEmpty)
  of pvkBorrowed:
    PgVector[T](
      kind: pvkBorrowed,
      raw: nil,
      viewPtr: cast[ptr UncheckedArray[T]](addr v.viewPtr[sA]),
      viewLen: subLen
    )
  of pvkOwned:
    let subElems = v.elems[sA .. sB]
    if v.ownedHasNulls and v.nullBitmap.len == v.elems.len:
      let subMap = v.nullBitmap[sA .. sB]
      var anyNull = false
      for flag in subMap:
        if flag:
          anyNull = true
          break
      PgVector[T](kind: pvkOwned, elems: subElems, ownedHasNulls: anyNull, nullBitmap: (if anyNull: subMap else: @[]))
    else:
      PgVector[T](kind: pvkOwned, elems: subElems, ownedHasNulls: false, nullBitmap: @[])

iterator items*[T](v: PgVector[T]): T =
  ## Iterates over all elements of `v` in order.
  case v.kind
  of pvkEmpty:
    discard
  of pvkBorrowed:
    for i in 0 ..< v.viewLen:
      yield v.viewPtr[i]
  of pvkOwned:
    for i in 0 ..< v.elems.len:
      yield v.elems[i]

iterator pairs*[T](v: PgVector[T]): (int, T) =
  ## Iterates over `(index, element)` pairs of `v`.
  case v.kind
  of pvkEmpty:
    discard
  of pvkBorrowed:
    for i in 0 ..< v.viewLen:
      yield (i, v.viewPtr[i])
  of pvkOwned:
    for i in 0 ..< v.elems.len:
      yield (i, v.elems[i])

proc isNull*[T](v: PgVector[T], idx: int): bool {.inline, noSideEffect, tags: [].} =
  ## Returns `true` if element `idx` represents SQL `NULL`.
  let total = v.len
  if idx < 0 or idx >= total:
    raise newException(IndexDefect, "Index " & $idx & " out of bounds for PgVector of length " & $total)
  if v.kind == pvkOwned and v.ownedHasNulls and idx < v.nullBitmap.len:
    v.nullBitmap[idx]
  else:
    false

proc get*[T](v: PgVector[T], idx: int): Option[T] {.noSideEffect, tags: [].} =
  ## Returns `some(v[idx])`, or `none(T)` when element `idx` is SQL `NULL`.
  if v.isNull(idx):
    none(T)
  else:
    some(v[idx])

template toOpenArray*[T](v: PgVector[T]): untyped =
  ## Exposes `v` as a strictly read-only, zero-copy `openArray[T]`.
  when compiles(unsafeAddr(v)):
    toOpenArray(pgxVectorReadBuf(v), 0, v.len - 1)
  else:
    let pgxVecTmp = v
    toOpenArray(pgxVectorReadBuf(pgxVecTmp), 0, pgxVecTmp.len - 1)

template toOpenArray*[T](v: PgVector[T], first, last: int): untyped =
  ## Exposes sub-range `first .. last` of `v` as a strictly read-only `openArray[T]`.
  toOpenArray(pgxVectorReadBuf(v), first, last)

proc toSeqImpl*[T](v: PgVector[T]): seq[T] {.noSideEffect, tags: [].} =
  ## Copies elements of `v` into a newly allocated mutable `seq[T]`.
  case v.kind
  of pvkEmpty:
    result = @[]
  of pvkBorrowed:
    result = newSeq[T](v.viewLen)
    for i in 0 ..< v.viewLen:
      result[i] = v.viewPtr[i]
  of pvkOwned:
    result = v.elems

proc toOwned*[T](v: PgVector[T]): seq[T] {.inline, noSideEffect, tags: [].} =
  ## Returns an owned, mutable `seq[T]` copy of `v`.
  toSeqImpl(v)

template `@`*[T](v: PgVector[T]): seq[T] =
  toSeqImpl(v)

proc clonePgVectorInCtx*[T](v: PgVector[T]): PgVector[T] {.noSideEffect, tags: [].} =
  ## Clones `v`'s element buffer into PostgreSQL's `CurrentMemoryContext`
  ## (`multi_call_memory_ctx`) so closure iterators never dangle past tuple boundaries.
  case v.kind
  of pvkEmpty:
    PgVector[T](kind: pvkEmpty)
  of pvkBorrowed:
    if v.viewLen <= 0 or v.viewPtr == nil:
      return PgVector[T](kind: pvkEmpty)
    {.cast(noSideEffect).}:
      let buf = palloc(cuint(v.viewLen * sizeof(T)))
      copyMem(buf, v.viewPtr, v.viewLen * sizeof(T))
      PgVector[T](
        kind: pvkBorrowed,
        raw: nil,
        viewPtr: cast[ptr UncheckedArray[T]](buf),
        viewLen: v.viewLen
      )
  of pvkOwned:
    PgVector[T](
      kind: pvkOwned,
      elems: v.elems,
      ownedHasNulls: v.ownedHasNulls,
      nullBitmap: v.nullBitmap
    )

proc `$`*[T](v: PgVector[T]): string =
  result = "@["
  let n = v.len
  for i in 0 ..< n:
    if i > 0: result.add(", ")
    if v.isNull(i):
      result.add("null")
    else:
      result.add($v[i])
  result.add("]")

proc `%`*[T](v: PgVector[T]): JsonNode =
  result = newJArray()
  let n = v.len
  for i in 0 ..< n:
    if v.isNull(i):
      result.add(newJNull())
    else:
      result.add(%v[i])

proc `==`*[T](a, b: PgVector[T]): bool =
  let n = a.len
  if n != b.len: return false
  if n == 0: return true
  if a.hasNulls or b.hasNulls:
    for i in 0 ..< n:
      if a.isNull(i) != b.isNull(i): return false
      if not a.isNull(i) and a[i] != b[i]: return false
    return true
  let pa = pgxVectorReadPtr(a)
  let pb = pgxVectorReadPtr(b)
  if pa == pb: return true
  if pa == nil or pb == nil: return false
  for i in 0 ..< n:
    if pa[i] != pb[i]: return false
  return true

# -----------------------------------------------------------------------------
# PostgreSQL Datum Extraction & Return Helpers
# -----------------------------------------------------------------------------

template extractPgVectorFast(arrayDatum, elemOid, elemLen, elemByVal, elemAlign, elemDatumGetter, T): untyped =
  if arrayDatum == Datum(0):
    initPgVector[T]()
  else:
    let arrPtr = DatumGetArrayTypeP(arrayDatum)
    if arrPtr == nil or arrPtr.ndim == 0:
      initPgVector[T]()
    else:
      let dims = ARR_DIMS(arrPtr)
      var nElems = dims[0].int
      for d in 1 ..< arrPtr.ndim:
        nElems *= dims[d].int

      if nElems == 0:
        initPgVector[T]()
      elif not ARR_HASNULL(arrPtr):
        initPgVectorBorrowedRaw[T](arrPtr, cast[ptr UncheckedArray[T]](ARR_DATA_PTR(arrPtr)), nElems)
      else:
        var elemsPtr: ptr Datum
        var nullsPtr: ptr bool
        var extractedElems: cint
        deconstruct_array(arrPtr, elemOid, elemLen, elemByVal, elemAlign, addr elemsPtr, addr nullsPtr, addr extractedElems)
        let elemArray = cast[ptr UncheckedArray[Datum]](elemsPtr)
        let nullArray = cast[ptr UncheckedArray[bool]](nullsPtr)

        var ownedElems = newSeq[T](extractedElems)
        var bitmap = newSeq[bool](extractedElems)
        var anyNull = false
        for i in 0 ..< extractedElems:
          let isNullFlag = (nullArray != nil and nullArray[i])
          bitmap[i] = isNullFlag
          if isNullFlag:
            anyNull = true
            ownedElems[i] = default(T)
          else:
            ownedElems[i] = elemDatumGetter(elemArray[i])

        if elemsPtr != nil: pfree(elemsPtr)
        if nullsPtr != nil: pfree(nullsPtr)

        if extractedElems == 0:
          initPgVector[T]()
        else:
          PgVector[T](
            kind: pvkOwned,
            elems: move(ownedElems),
            ownedHasNulls: anyNull,
            nullBitmap: (if anyNull: move(bitmap) else: @[])
          )

template packPgVectorFast(v, elemOid, elemLen, elemByVal, elemAlign, elemDatumPutter): untyped =
  if v.kind == pvkBorrowed and v.raw != nil:
    PointerGetDatum(cast[Pointer](v.raw))
  elif v.len == 0:
    let arrPtr = construct_array(nil, 0'i32, elemOid, elemLen, elemByVal, elemAlign)
    PointerGetDatum(cast[Pointer](arrPtr))
  else:
    let n = v.len
    let elemsBuf = cast[ptr UncheckedArray[Datum]](palloc(cuint(n * sizeof(Datum))))
    let hasNullFlags = v.hasNulls and v.nullBitmap.len == n
    let nullsBuf = if hasNullFlags: cast[ptr UncheckedArray[bool]](palloc(cuint(n * sizeof(bool)))) else: nil
    for i in 0 ..< n:
      if hasNullFlags and v.nullBitmap[i]:
        elemsBuf[i] = Datum(0)
        nullsBuf[i] = true
      else:
        elemsBuf[i] = elemDatumPutter(v[i])
        if nullsBuf != nil: nullsBuf[i] = false
    let arrPtr = buildPgArray(cast[ptr Datum](elemsBuf), cast[ptr bool](nullsBuf), hasNullFlags, n.cint, elemOid, elemLen, elemByVal, elemAlign)
    pfree(elemsBuf)
    if nullsBuf != nil: pfree(nullsBuf)
    PointerGetDatum(cast[Pointer](arrPtr))

proc getPgVectorFloat64*(arrayDatum: Datum): PgVector[float64] =
  extractPgVectorFast(arrayDatum, FLOAT8OID, 8'i32, true, 'd'.cchar, DatumGetFloat8, float64)

proc getPgVectorFloat32*(arrayDatum: Datum): PgVector[float32] =
  extractPgVectorFast(arrayDatum, FLOAT4OID, 4'i32, true, 'i'.cchar, (proc(d: Datum): float32 = DatumGetFloat4(d).float32), float32)

proc getPgVectorInt32*(arrayDatum: Datum): PgVector[int32] =
  extractPgVectorFast(arrayDatum, INT4OID, 4'i32, true, 'i'.cchar, DatumGetInt32, int32)

proc getPgVectorInt64*(arrayDatum: Datum): PgVector[int64] =
  extractPgVectorFast(arrayDatum, INT8OID, 8'i32, true, 'd'.cchar, DatumGetInt64, int64)

proc getPgVectorInt16*(arrayDatum: Datum): PgVector[int16] =
  extractPgVectorFast(arrayDatum, INT2OID, 2'i32, true, 's'.cchar, DatumGetInt16, int16)

proc getPgVectorBool*(arrayDatum: Datum): PgVector[bool] =
  extractPgVectorFast(arrayDatum, BOOLOID, 1'i32, true, 'c'.cchar, (proc(d: Datum): bool = DatumGetBool(d)), bool)

proc returnPgVectorFloat64*(v: PgVector[float64]): Datum =
  packPgVectorFast(v, FLOAT8OID, 8'i32, true, 'd'.cchar, Float8GetDatum)

proc returnPgVectorFloat32*(v: PgVector[float32]): Datum =
  packPgVectorFast(v, FLOAT4OID, 4'i32, true, 'i'.cchar, Float4GetDatum)

proc returnPgVectorInt32*(v: PgVector[int32]): Datum =
  packPgVectorFast(v, INT4OID, 4'i32, true, 'i'.cchar, Int32GetDatum)

proc returnPgVectorInt64*(v: PgVector[int64]): Datum =
  packPgVectorFast(v, INT8OID, 8'i32, true, 'd'.cchar, Int64GetDatum)

proc returnPgVectorInt16*(v: PgVector[int16]): Datum =
  packPgVectorFast(v, INT2OID, 2'i32, true, 's'.cchar, Int16GetDatum)

proc returnPgVectorBool*(v: PgVector[bool]): Datum =
  packPgVectorFast(v, BOOLOID, 1'i32, true, 'c'.cchar, BoolGetDatum)
