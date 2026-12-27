## Generic PostgreSQL SQL array packing and unpacking built over
## `pgxcrown/datatypes/codec`.
##
## Provides generic `fromPgArray[T]` / `toPgArray[T]` backed by the single
## canonical `pgElemMeta[T]` / `fromDatum[T]` / `toDatum` / `pgDatumNeedsFree[T]`
## definitions in `codec`, plus concise typed wrappers (`getArray*` /
## `returnArray*`) and `returnPgVector*` aliases.
##
## .. code-block:: nim
##   import pgxcrown/datatypes/arrays
##   # let vals = fromPgArray[int64](arrayDatum)
##   # let outDatum = toPgArray(vals)

import datum
import basic
import ../private/pg_abi
import codec
import ./vector
import heaptuples
import jsonb
import bytea
import uuid
import temporal
import numeric
import std/options

export codec
export vector
export heaptuples
export options
export BOOLOID, BYTEAOID, INT8OID, INT2OID, INT4OID, TEXTOID,
  FLOAT4OID, FLOAT8OID, DATEOID, TIMESTAMPOID, TIMESTAMPTZOID,
  INTERVALOID, NUMERICOID, UUIDOID, JSONBOID, RECORDOID

# -----------------------------------------------------------------------------
# Generic Codec-Driven Array Pack / Unpack
# -----------------------------------------------------------------------------

proc fromPgArray*[T](arrayDatum: Datum): seq[T] {.noSideEffect, tags: [].} =
  ## Unpacks a PostgreSQL SQL array `Datum` into a `seq[T]` using `codec`.
  ## SQL `NULL` elements map to `newJNull()` for `JsonNode` and `default(T)`
  ## otherwise. Raises `ValueError` for unregistered enum types.
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      let meta = pgElemMeta[T]()
      when T is enum:
        if meta.oid == 0.Oid:
          raise newException(ValueError,
            "PostgreSQL enum type not found for " & sqlTypeNameFor[T]())
      if arrayDatum == Datum(0):
        return @[]
      let arrPtr = DatumGetArrayTypeP(arrayDatum)
      if arrPtr == nil:
        return @[]
      var elemsPtr: ptr Datum
      var nullsPtr: ptr bool
      var nElems: cint
      deconstruct_array(arrPtr, meta.oid, meta.len, meta.byVal, meta.align,
                        addr elemsPtr, addr nullsPtr, addr nElems)
      let elemArray = cast[ptr UncheckedArray[Datum]](elemsPtr)
      let nullArray = cast[ptr UncheckedArray[bool]](nullsPtr)
      result = newSeq[T](nElems)
      for i in 0 ..< nElems:
        if nullArray != nil and nullArray[i]:
          when T is JsonNode:
            result[i] = newJNull()
          else:
            result[i] = default(T)
        else:
          result[i] = fromDatum[T](elemArray[i])
      if elemsPtr != nil: pfree(cast[pointer](elemsPtr))
      if nullsPtr != nil: pfree(cast[pointer](nullsPtr))

proc toPgArray*[T](s: seq[T]): Datum {.noSideEffect, tags: [].} =
  ## Packs a `seq[T]` into a PostgreSQL SQL array `Datum` using `codec`.
  ## Frees temporary per-element allocations only when `pgDatumNeedsFree(T)`
  ## is `true`. Raises `ValueError` for unregistered enum types.
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      let meta = pgElemMeta[T]()
      when T is enum:
        if meta.oid == 0.Oid:
          raise newException(ValueError,
            "PostgreSQL enum type not found for " & sqlTypeNameFor[T]())
      if s.len == 0:
        let arrPtr = construct_array(nil, 0'i32, meta.oid, meta.len, meta.byVal, meta.align)
        return PointerGetDatum(cast[Pointer](arrPtr))
      let elemsBuf = cast[ptr UncheckedArray[Datum]](palloc(cuint(s.len * sizeof(Datum))))
      for i in 0 ..< s.len:
        elemsBuf[i] = toDatum(s[i])
      let arrPtr = construct_array(cast[ptr Datum](elemsBuf), s.len.cint,
                                   meta.oid, meta.len, meta.byVal, meta.align)
      when pgDatumNeedsFree(T):
        for i in 0 ..< s.len:
          if elemsBuf[i] != Datum(0):
            pfree(cast[pointer](DatumGetPointer(elemsBuf[i])))
      pfree(cast[pointer](elemsBuf))
      PointerGetDatum(cast[Pointer](arrPtr))

# -----------------------------------------------------------------------------
# Composite / Record Array Helpers
# -----------------------------------------------------------------------------

proc getArrayHeapTuples*(arrayDatum: Datum): seq[HeapTupleHeader] =
  ## Unpacks a PostgreSQL `record[]` / composite array `Datum` into headers.
  if arrayDatum == Datum(0): return @[]
  let arrPtr = DatumGetArrayTypeP(arrayDatum)
  if arrPtr == nil: return @[]

  var elemsPtr: ptr Datum
  var nullsPtr: ptr bool
  var nElems: cint

  deconstruct_array(arrPtr, RECORDOID, -1'i32, false, 'd'.cchar,
                    addr elemsPtr, addr nullsPtr, addr nElems)

  let elemArray = cast[ptr UncheckedArray[Datum]](elemsPtr)
  let nullArray = cast[ptr UncheckedArray[bool]](nullsPtr)

  result = newSeq[HeapTupleHeader](nElems)
  for i in 0 ..< nElems:
    if nullArray != nil and nullArray[i]:
      result[i] = nil
    else:
      result[i] = cast[HeapTupleHeader](elemArray[i])

  if elemsPtr != nil: pfree(elemsPtr)
  if nullsPtr != nil: pfree(nullsPtr)

proc seqTupleHeaderToObjects*[T: object | tuple](arrayDatum: Datum): seq[T] =
  ## Unpacks a composite array `Datum` directly into a sequence of Nim objects/tuples.
  let thSeq = getArrayHeapTuples(arrayDatum)
  result = newSeq[T](thSeq.len)
  for i in 0 ..< thSeq.len:
    result[i] = tupleHeaderToObject[T](thSeq[i])

# -----------------------------------------------------------------------------
# Typed Delegates (Scalar, String, JSONB, Extended Types, Enums)
# -----------------------------------------------------------------------------

proc getArrayInt32*(arrayDatum: Datum): seq[int32] {.inline.} = fromPgArray[int32](arrayDatum)
proc getArrayInt64*(arrayDatum: Datum): seq[int64] {.inline.} = fromPgArray[int64](arrayDatum)
proc getArrayInt16*(arrayDatum: Datum): seq[int16] {.inline.} = fromPgArray[int16](arrayDatum)
proc getArrayOid*(arrayDatum: Datum): seq[Oid] {.inline.} = fromPgArray[Oid](arrayDatum)
proc getArrayFloat32*(arrayDatum: Datum): seq[float32] {.inline.} = fromPgArray[float32](arrayDatum)
proc getArrayFloat64*(arrayDatum: Datum): seq[float64] {.inline.} = fromPgArray[float64](arrayDatum)
proc getArrayBool*(arrayDatum: Datum): seq[bool] {.inline.} = fromPgArray[bool](arrayDatum)
proc getArrayString*(arrayDatum: Datum): seq[string] {.inline.} = fromPgArray[string](arrayDatum)
proc getArrayJsonNode*(arrayDatum: Datum): seq[JsonNode] {.inline.} = fromPgArray[JsonNode](arrayDatum)

proc returnArrayInt32*(s: seq[int32]): Datum {.inline.} = toPgArray(s)
proc returnArrayInt64*(s: seq[int64]): Datum {.inline.} = toPgArray(s)
proc returnArrayOid*(s: seq[Oid]): Datum {.inline.} = toPgArray(s)
proc returnArrayFloat64*(s: seq[float64]): Datum {.inline.} = toPgArray(s)
proc returnArrayFloat32*(s: seq[float32]): Datum {.inline.} = toPgArray(s)
proc returnArrayInt16*(s: seq[int16]): Datum {.inline.} = toPgArray(s)
proc returnArrayBool*(s: seq[bool]): Datum {.inline.} = toPgArray(s)
proc returnArrayString*(s: seq[string]): Datum {.inline.} = toPgArray(s)
proc returnArrayJsonNode*(s: seq[JsonNode]): Datum {.inline.} = toPgArray(s)

proc returnPgVectorFloat64*(s: seq[float64]): Datum {.inline.} = toPgArray(s)
proc returnPgVectorFloat32*(s: seq[float32]): Datum {.inline.} = toPgArray(s)
proc returnPgVectorInt32*(s: seq[int32]): Datum {.inline.} = toPgArray(s)
proc returnPgVectorInt64*(s: seq[int64]): Datum {.inline.} = toPgArray(s)
proc returnPgVectorInt16*(s: seq[int16]): Datum {.inline.} = toPgArray(s)
proc returnPgVectorBool*(s: seq[bool]): Datum {.inline.} = toPgArray(s)

proc getArrayPgUuid*(d: Datum): seq[PgUuid] {.inline, noSideEffect, tags: [].} = fromPgArray[PgUuid](d)
proc returnArrayPgUuid*(s: seq[PgUuid]): Datum {.inline, noSideEffect, tags: [].} = toPgArray(s)
proc getArrayPgBytea*(d: Datum): seq[PgBytea] {.inline, noSideEffect, tags: [].} = fromPgArray[PgBytea](d)
proc returnArrayPgBytea*(s: seq[PgBytea]): Datum {.inline, noSideEffect, tags: [].} = toPgArray(s)
proc getArrayPgDate*(d: Datum): seq[PgDate] {.inline, noSideEffect, tags: [].} = fromPgArray[PgDate](d)
proc returnArrayPgDate*(s: seq[PgDate]): Datum {.inline, noSideEffect, tags: [].} = toPgArray(s)
proc getArrayPgTimestamp*(d: Datum): seq[PgTimestamp] {.inline, noSideEffect, tags: [].} = fromPgArray[PgTimestamp](d)
proc returnArrayPgTimestamp*(s: seq[PgTimestamp]): Datum {.inline, noSideEffect, tags: [].} = toPgArray(s)
proc getArrayPgTimestampTz*(d: Datum): seq[PgTimestampTz] {.inline, noSideEffect, tags: [].} = fromPgArray[PgTimestampTz](d)
proc returnArrayPgTimestampTz*(s: seq[PgTimestampTz]): Datum {.inline, noSideEffect, tags: [].} = toPgArray(s)
proc getArrayPgInterval*(d: Datum): seq[PgInterval] {.inline, noSideEffect, tags: [].} = fromPgArray[PgInterval](d)
proc returnArrayPgInterval*(s: seq[PgInterval]): Datum {.inline, noSideEffect, tags: [].} = toPgArray(s)
proc getArrayPgNumeric*(d: Datum): seq[PgNumeric] {.inline, noSideEffect, tags: [].} = fromPgArray[PgNumeric](d)
proc returnArrayPgNumeric*(s: seq[PgNumeric]): Datum {.inline, noSideEffect, raises: [ValueError], tags: [].} =
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      toPgArray(s)

proc getArrayEnum*[E: enum](d: Datum): seq[E] {.inline, noSideEffect, raises: [ValueError], tags: [].} =
  fromPgArray[E](d)

proc returnArrayEnum*[E: enum](s: seq[E]): Datum {.inline, noSideEffect, raises: [ValueError], tags: [].} =
  toPgArray(s)
