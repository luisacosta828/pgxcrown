import datum
import basic
import ../private/pg_abi
import ./vector
import heaptuples
import jsonb
import bytea
import uuid
import temporal
import numeric
import std/options
export vector
export heaptuples
export options
export ArrayType, DatumGetArrayTypeP, ARR_DIMS, ARR_DATA_PTR, ARR_HASNULL,
  deconstruct_array, construct_array, construct_md_array, buildPgArray
export BOOLOID, BYTEAOID, INT8OID, INT2OID, INT4OID, TEXTOID,
  FLOAT4OID, FLOAT8OID, DATEOID, TIMESTAMPOID, TIMESTAMPTZOID,
  INTERVALOID, NUMERICOID, UUIDOID, JSONBOID, RECORDOID

proc getArrayHeapTuples*(arrayDatum: Datum): seq[HeapTupleHeader] =
  if arrayDatum == Datum(0): return @[]
  let arrPtr = DatumGetArrayTypeP(arrayDatum)
  if arrPtr == nil: return @[]

  var elemsPtr: ptr Datum
  var nullsPtr: ptr bool
  var nElems: cint

  deconstruct_array(arrPtr, RECORDOID, -1'i32, false, 'd'.cchar, addr elemsPtr, addr nullsPtr, addr nElems)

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

# -----------------------------------------------------------------------------
# Unpacking PostgreSQL SQL Arrays (Datum -> seq[T])
# -----------------------------------------------------------------------------

proc getArrayInt32*(arrayDatum: Datum): seq[int32] =
  if arrayDatum == Datum(0): return @[]
  let arrPtr = DatumGetArrayTypeP(arrayDatum)
  if arrPtr == nil: return @[]

  var elemsPtr: ptr Datum
  var nullsPtr: ptr bool
  var nElems: cint

  deconstruct_array(arrPtr, INT4OID, 4'i32, true, 'i'.cchar, addr elemsPtr, addr nullsPtr, addr nElems)

  let elemArray = cast[ptr UncheckedArray[Datum]](elemsPtr)
  let nullArray = cast[ptr UncheckedArray[bool]](nullsPtr)

  result = newSeq[int32](nElems)
  for i in 0 ..< nElems:
    if nullArray != nil and nullArray[i]:
      result[i] = 0'i32
    else:
      result[i] = DatumGetInt32(elemArray[i])

  if elemsPtr != nil: pfree(elemsPtr)
  if nullsPtr != nil: pfree(nullsPtr)

proc getArrayInt64*(arrayDatum: Datum): seq[int64] =
  if arrayDatum == Datum(0): return @[]
  let arrPtr = DatumGetArrayTypeP(arrayDatum)
  if arrPtr == nil: return @[]

  var elemsPtr: ptr Datum
  var nullsPtr: ptr bool
  var nElems: cint

  deconstruct_array(arrPtr, INT8OID, 8'i32, true, 'd'.cchar, addr elemsPtr, addr nullsPtr, addr nElems)

  let elemArray = cast[ptr UncheckedArray[Datum]](elemsPtr)
  let nullArray = cast[ptr UncheckedArray[bool]](nullsPtr)

  result = newSeq[int64](nElems)
  for i in 0 ..< nElems:
    if nullArray != nil and nullArray[i]:
      result[i] = 0'i64
    else:
      result[i] = DatumGetInt64(elemArray[i])

  if elemsPtr != nil: pfree(elemsPtr)
  if nullsPtr != nil: pfree(nullsPtr)

proc getArrayFloat64*(arrayDatum: Datum): seq[float64] =
  if arrayDatum == Datum(0): return @[]
  let arrPtr = DatumGetArrayTypeP(arrayDatum)
  if arrPtr == nil: return @[]

  var elemsPtr: ptr Datum
  var nullsPtr: ptr bool
  var nElems: cint

  deconstruct_array(arrPtr, FLOAT8OID, 8'i32, true, 'd'.cchar, addr elemsPtr, addr nullsPtr, addr nElems)

  let elemArray = cast[ptr UncheckedArray[Datum]](elemsPtr)
  let nullArray = cast[ptr UncheckedArray[bool]](nullsPtr)

  result = newSeq[float64](nElems)
  for i in 0 ..< nElems:
    if nullArray != nil and nullArray[i]:
      result[i] = 0.0
    else:
      result[i] = DatumGetFloat8(elemArray[i])

  if elemsPtr != nil: pfree(elemsPtr)
  if nullsPtr != nil: pfree(nullsPtr)

proc getArrayBool*(arrayDatum: Datum): seq[bool] =
  if arrayDatum == Datum(0): return @[]
  let arrPtr = DatumGetArrayTypeP(arrayDatum)
  if arrPtr == nil: return @[]

  var elemsPtr: ptr Datum
  var nullsPtr: ptr bool
  var nElems: cint

  deconstruct_array(arrPtr, BOOLOID, 1'i32, true, 'c'.cchar, addr elemsPtr, addr nullsPtr, addr nElems)

  let elemArray = cast[ptr UncheckedArray[Datum]](elemsPtr)
  let nullArray = cast[ptr UncheckedArray[bool]](nullsPtr)

  result = newSeq[bool](nElems)
  for i in 0 ..< nElems:
    if nullArray != nil and nullArray[i]:
      result[i] = false
    else:
      result[i] = DatumGetBool(elemArray[i])

  if elemsPtr != nil: pfree(elemsPtr)
  if nullsPtr != nil: pfree(nullsPtr)

proc getArrayString*(arrayDatum: Datum): seq[string] =
  if arrayDatum == Datum(0): return @[]
  let arrPtr = DatumGetArrayTypeP(arrayDatum)
  if arrPtr == nil: return @[]

  var elemsPtr: ptr Datum
  var nullsPtr: ptr bool
  var nElems: cint

  deconstruct_array(arrPtr, TEXTOID, -1'i32, false, 'i'.cchar, addr elemsPtr, addr nullsPtr, addr nElems)

  let elemArray = cast[ptr UncheckedArray[Datum]](elemsPtr)
  let nullArray = cast[ptr UncheckedArray[bool]](nullsPtr)

  result = newSeq[string](nElems)
  for i in 0 ..< nElems:
    if nullArray != nil and nullArray[i]:
      result[i] = ""
    else:
      let cs = TextDatumGetCString(elemArray[i])
      if cs != nil:
        result[i] = $cs
        pfree(cs)
      else:
        result[i] = ""

  if elemsPtr != nil: pfree(elemsPtr)
  if nullsPtr != nil: pfree(nullsPtr)


# -----------------------------------------------------------------------------
# Packing Nim Sequences into PostgreSQL SQL Arrays (seq[T] -> Datum)
# -----------------------------------------------------------------------------

proc returnArrayInt32*(s: seq[int32]): Datum =
  if s.len == 0:
    let arrPtr = construct_array(nil, 0'i32, INT4OID, 4'i32, true, 'i'.cchar)
    return PointerGetDatum(cast[Pointer](arrPtr))

  let elemsBuf = cast[ptr UncheckedArray[Datum]](palloc(cuint(s.len * sizeof(Datum))))
  for i in 0 ..< s.len:
    elemsBuf[i] = Int32GetDatum(s[i])

  let arrPtr = construct_array(cast[ptr Datum](elemsBuf), s.len.cint, INT4OID, 4'i32, true, 'i'.cchar)
  pfree(elemsBuf)
  return PointerGetDatum(cast[Pointer](arrPtr))

proc returnArrayInt64*(s: seq[int64]): Datum =
  if s.len == 0:
    let arrPtr = construct_array(nil, 0'i32, INT8OID, 8'i32, true, 'd'.cchar)
    return PointerGetDatum(cast[Pointer](arrPtr))

  let elemsBuf = cast[ptr UncheckedArray[Datum]](palloc(cuint(s.len * sizeof(Datum))))
  for i in 0 ..< s.len:
    elemsBuf[i] = Int64GetDatum(s[i])

  let arrPtr = construct_array(cast[ptr Datum](elemsBuf), s.len.cint, INT8OID, 8'i32, true, 'd'.cchar)
  pfree(elemsBuf)
  return PointerGetDatum(cast[Pointer](arrPtr))

proc returnArrayFloat64*(s: seq[float64]): Datum =
  if s.len == 0:
    let arrPtr = construct_array(nil, 0'i32, FLOAT8OID, 8'i32, true, 'd'.cchar)
    return PointerGetDatum(cast[Pointer](arrPtr))

  let elemsBuf = cast[ptr UncheckedArray[Datum]](palloc(cuint(s.len * sizeof(Datum))))
  for i in 0 ..< s.len:
    elemsBuf[i] = Float8GetDatum(s[i])

  let arrPtr = construct_array(cast[ptr Datum](elemsBuf), s.len.cint, FLOAT8OID, 8'i32, true, 'd'.cchar)
  pfree(elemsBuf)
  return PointerGetDatum(cast[Pointer](arrPtr))

proc returnArrayFloat32*(s: seq[float32]): Datum =
  if s.len == 0:
    let arrPtr = construct_array(nil, 0'i32, FLOAT4OID, 4'i32, true, 'i'.cchar)
    return PointerGetDatum(cast[Pointer](arrPtr))

  let elemsBuf = cast[ptr UncheckedArray[Datum]](palloc(cuint(s.len * sizeof(Datum))))
  for i in 0 ..< s.len:
    elemsBuf[i] = Float4GetDatum(s[i])

  let arrPtr = construct_array(cast[ptr Datum](elemsBuf), s.len.cint, FLOAT4OID, 4'i32, true, 'i'.cchar)
  pfree(elemsBuf)
  return PointerGetDatum(cast[Pointer](arrPtr))

proc returnArrayInt16*(s: seq[int16]): Datum =
  if s.len == 0:
    let arrPtr = construct_array(nil, 0'i32, INT2OID, 2'i32, true, 's'.cchar)
    return PointerGetDatum(cast[Pointer](arrPtr))

  let elemsBuf = cast[ptr UncheckedArray[Datum]](palloc(cuint(s.len * sizeof(Datum))))
  for i in 0 ..< s.len:
    elemsBuf[i] = Int16GetDatum(s[i])

  let arrPtr = construct_array(cast[ptr Datum](elemsBuf), s.len.cint, INT2OID, 2'i32, true, 's'.cchar)
  pfree(elemsBuf)
  return PointerGetDatum(cast[Pointer](arrPtr))

proc returnArrayBool*(s: seq[bool]): Datum =
  if s.len == 0:
    let arrPtr = construct_array(nil, 0'i32, BOOLOID, 1'i32, true, 'c'.cchar)
    return PointerGetDatum(cast[Pointer](arrPtr))

  let elemsBuf = cast[ptr UncheckedArray[Datum]](palloc(cuint(s.len * sizeof(Datum))))
  for i in 0 ..< s.len:
    elemsBuf[i] = BoolGetDatum(s[i])

  let arrPtr = construct_array(cast[ptr Datum](elemsBuf), s.len.cint, BOOLOID, 1'i32, true, 'c'.cchar)
  pfree(elemsBuf)
  return PointerGetDatum(cast[Pointer](arrPtr))

proc returnPgVectorFloat64*(s: seq[float64]): Datum {.inline.} = returnArrayFloat64(s)
proc returnPgVectorFloat32*(s: seq[float32]): Datum {.inline.} = returnArrayFloat32(s)
proc returnPgVectorInt32*(s: seq[int32]): Datum {.inline.} = returnArrayInt32(s)
proc returnPgVectorInt64*(s: seq[int64]): Datum {.inline.} = returnArrayInt64(s)
proc returnPgVectorInt16*(s: seq[int16]): Datum {.inline.} = returnArrayInt16(s)
proc returnPgVectorBool*(s: seq[bool]): Datum {.inline.} = returnArrayBool(s)

proc returnArrayString*(s: seq[string]): Datum =
  if s.len == 0:
    let arrPtr = construct_array(nil, 0'i32, TEXTOID, -1'i32, false, 'i'.cchar)
    return PointerGetDatum(cast[Pointer](arrPtr))

  let elemsBuf = cast[ptr UncheckedArray[Datum]](palloc(cuint(s.len * sizeof(Datum))))
  for i in 0 ..< s.len:
    elemsBuf[i] = CStringGetTextDatum(cstring(s[i]))

  let arrPtr = construct_array(cast[ptr Datum](elemsBuf), s.len.cint, TEXTOID, -1'i32, false, 'i'.cchar)
  for i in 0 ..< s.len:
    if elemsBuf[i] != Datum(0):
      pfree(DatumGetPointer(elemsBuf[i]))
  pfree(elemsBuf)
  return PointerGetDatum(cast[Pointer](arrPtr))

proc getArrayJsonNode*(arrayDatum: Datum): seq[JsonNode] =
  if arrayDatum == Datum(0): return @[]
  let arrPtr = DatumGetArrayTypeP(arrayDatum)
  if arrPtr == nil: return @[]

  var elemsPtr: ptr Datum
  var nullsPtr: ptr bool
  var nElems: cint

  deconstruct_array(arrPtr, JSONBOID, -1'i32, false, 'i'.cchar, addr elemsPtr, addr nullsPtr, addr nElems)

  let elemArray = cast[ptr UncheckedArray[Datum]](elemsPtr)
  let nullArray = cast[ptr UncheckedArray[bool]](nullsPtr)

  result = newSeq[JsonNode](nElems)
  for i in 0 ..< nElems:
    if nullArray != nil and nullArray[i]:
      result[i] = newJNull()
    else:
      result[i] = DatumToJsonNode(elemArray[i])

  if elemsPtr != nil: pfree(elemsPtr)
  if nullsPtr != nil: pfree(nullsPtr)

proc returnArrayJsonNode*(s: seq[JsonNode]): Datum =
  if s.len == 0:
    let arrPtr = construct_array(nil, 0'i32, JSONBOID, -1'i32, false, 'i'.cchar)
    return PointerGetDatum(cast[Pointer](arrPtr))

  let elemsBuf = cast[ptr UncheckedArray[Datum]](palloc(cuint(s.len * sizeof(Datum))))
  for i in 0 ..< s.len:
    elemsBuf[i] = JsonNodeToDatum(s[i])

  let arrPtr = construct_array(cast[ptr Datum](elemsBuf), s.len.cint, JSONBOID, -1'i32, false, 'i'.cchar)
  for i in 0 ..< s.len:
    if elemsBuf[i] != Datum(0):
      pfree(DatumGetPointer(elemsBuf[i]))
  pfree(elemsBuf)
  return PointerGetDatum(cast[Pointer](arrPtr))

proc seqTupleHeaderToObjects*[T: object | tuple](arrayDatum: Datum): seq[T] =
  let thSeq = getArrayHeapTuples(arrayDatum)
  result = newSeq[T](thSeq.len)
  for i in 0 ..< thSeq.len:
    result[i] = tupleHeaderToObject[T](thSeq[i])

# -----------------------------------------------------------------------------
# Extended Production Types & Enum Arrays (PgUuid, PgBytea, Temporal, PgNumeric)
# -----------------------------------------------------------------------------

template unpackArrayWith[T](
  arrayDatum: Datum,
  elmOid: Oid,
  elmLen: cint,
  elmByVal: bool,
  elmAlign: cchar,
  elemGetter: untyped
): seq[T] =
  var res: seq[T] = @[]
  if arrayDatum != Datum(0):
    let arrPtr = DatumGetArrayTypeP(arrayDatum)
    if arrPtr != nil:
      var elemsPtr: ptr Datum
      var nullsPtr: ptr bool
      var nElems: cint
      deconstruct_array(arrPtr, elmOid, elmLen, elmByVal, elmAlign,
                        addr elemsPtr, addr nullsPtr, addr nElems)
      let elemArray = cast[ptr UncheckedArray[Datum]](elemsPtr)
      let nullArray = cast[ptr UncheckedArray[bool]](nullsPtr)
      res = newSeq[T](nElems)
      for i in 0 ..< nElems:
        if nullArray != nil and nullArray[i]:
          res[i] = default(T)
        else:
          res[i] = elemGetter(elemArray[i])
      if elemsPtr != nil: pfree(cast[pointer](elemsPtr))
      if nullsPtr != nil: pfree(cast[pointer](nullsPtr))
  res

template packArrayWith[T](
  s: seq[T],
  elmOid: Oid,
  elmLen: cint,
  elmByVal: bool,
  elmAlign: cchar,
  freeAfterConstruct: static bool,
  elemPutter: untyped
): Datum =
  if s.len == 0:
    let arrPtr = construct_array(nil, 0'i32, elmOid, elmLen, elmByVal, elmAlign)
    PointerGetDatum(cast[Pointer](arrPtr))
  else:
    let elemsBuf = cast[ptr UncheckedArray[Datum]](palloc(cuint(s.len * sizeof(Datum))))
    for i in 0 ..< s.len:
      elemsBuf[i] = elemPutter(s[i])
    let arrPtr = construct_array(cast[ptr Datum](elemsBuf), s.len.cint,
                                 elmOid, elmLen, elmByVal, elmAlign)
    when freeAfterConstruct:
      for i in 0 ..< s.len:
        if elemsBuf[i] != Datum(0):
          pfree(cast[pointer](DatumGetPointer(elemsBuf[i])))
    pfree(cast[pointer](elemsBuf))
    PointerGetDatum(cast[Pointer](arrPtr))

proc unpackEnumElem[E: enum](d: Datum): E {.inline, noSideEffect, raises: [ValueError], tags: [].} =
  oidToEnum[E](DatumGetObjectId(d))

proc getArrayPgUuid*(d: Datum): seq[PgUuid] {.noSideEffect, tags: [].} =
  {.cast(noSideEffect).}: {.cast(tags: []).}:
    unpackArrayWith[PgUuid](d, UUIDOID, 16'i32, false, 'c'.cchar, getPgUuid)

proc returnArrayPgUuid*(s: seq[PgUuid]): Datum {.noSideEffect, tags: [].} =
  {.cast(noSideEffect).}: {.cast(tags: []).}:
    packArrayWith(s, UUIDOID, 16'i32, false, 'c'.cchar, true, returnPgUuid)

proc getArrayPgBytea*(d: Datum): seq[PgBytea] {.noSideEffect, tags: [].} =
  {.cast(noSideEffect).}: {.cast(tags: []).}:
    unpackArrayWith[PgBytea](d, BYTEAOID, -1'i32, false, 'i'.cchar, getPgBytea)

proc returnArrayPgBytea*(s: seq[PgBytea]): Datum {.noSideEffect, tags: [].} =
  {.cast(noSideEffect).}: {.cast(tags: []).}:
    packArrayWith(s, BYTEAOID, -1'i32, false, 'i'.cchar, true, returnPgBytea)

proc getArrayPgDate*(d: Datum): seq[PgDate] {.noSideEffect, tags: [].} =
  {.cast(noSideEffect).}: {.cast(tags: []).}:
    unpackArrayWith[PgDate](d, DATEOID, 4'i32, true, 'i'.cchar, getPgDate)

proc returnArrayPgDate*(s: seq[PgDate]): Datum {.noSideEffect, tags: [].} =
  {.cast(noSideEffect).}: {.cast(tags: []).}:
    packArrayWith(s, DATEOID, 4'i32, true, 'i'.cchar, false, returnPgDate)

proc getArrayPgTimestamp*(d: Datum): seq[PgTimestamp] {.noSideEffect, tags: [].} =
  {.cast(noSideEffect).}: {.cast(tags: []).}:
    unpackArrayWith[PgTimestamp](d, TIMESTAMPOID, 8'i32, true, 'd'.cchar, getPgTimestamp)

proc returnArrayPgTimestamp*(s: seq[PgTimestamp]): Datum {.noSideEffect, tags: [].} =
  {.cast(noSideEffect).}: {.cast(tags: []).}:
    packArrayWith(s, TIMESTAMPOID, 8'i32, true, 'd'.cchar, false, returnPgTimestamp)

proc getArrayPgTimestampTz*(d: Datum): seq[PgTimestampTz] {.noSideEffect, tags: [].} =
  {.cast(noSideEffect).}: {.cast(tags: []).}:
    unpackArrayWith[PgTimestampTz](d, TIMESTAMPTZOID, 8'i32, true, 'd'.cchar, getPgTimestampTz)

proc returnArrayPgTimestampTz*(s: seq[PgTimestampTz]): Datum {.noSideEffect, tags: [].} =
  {.cast(noSideEffect).}: {.cast(tags: []).}:
    packArrayWith(s, TIMESTAMPTZOID, 8'i32, true, 'd'.cchar, false, returnPgTimestampTz)

proc getArrayPgInterval*(d: Datum): seq[PgInterval] {.noSideEffect, tags: [].} =
  {.cast(noSideEffect).}: {.cast(tags: []).}:
    unpackArrayWith[PgInterval](d, INTERVALOID, 16'i32, false, 'd'.cchar, getPgInterval)

proc returnArrayPgInterval*(s: seq[PgInterval]): Datum {.noSideEffect, tags: [].} =
  {.cast(noSideEffect).}: {.cast(tags: []).}:
    packArrayWith(s, INTERVALOID, 16'i32, false, 'd'.cchar, true, returnPgInterval)

proc getArrayPgNumeric*(d: Datum): seq[PgNumeric] {.noSideEffect, tags: [].} =
  {.cast(noSideEffect).}: {.cast(tags: []).}:
    unpackArrayWith[PgNumeric](d, NUMERICOID, -1'i32, false, 'i'.cchar, getPgNumeric)

proc returnArrayPgNumeric*(s: seq[PgNumeric]): Datum {.noSideEffect, raises: [ValueError], tags: [].} =
  {.cast(noSideEffect).}: {.cast(tags: []).}:
    packArrayWith(s, NUMERICOID, -1'i32, false, 'i'.cchar, false, returnPgNumeric)

proc getArrayEnum*[E: enum](d: Datum): seq[E] {.noSideEffect, raises: [ValueError], tags: [].} =
  {.cast(noSideEffect).}: {.cast(tags: []).}:
    let enumOid = pgx_lookup_type_oid(cstring(sqlTypeNameFor[E]()))
    if enumOid == 0.Oid:
      raise newException(ValueError, "PostgreSQL enum type not found for " & sqlTypeNameFor[E]())
    unpackArrayWith[E](d, enumOid, 4'i32, true, 'i'.cchar, unpackEnumElem[E])

proc returnArrayEnum*[E: enum](s: seq[E]): Datum {.noSideEffect, raises: [ValueError], tags: [].} =
  {.cast(noSideEffect).}: {.cast(tags: []).}:
    let enumOid = pgx_lookup_type_oid(cstring(sqlTypeNameFor[E]()))
    if enumOid == 0.Oid:
      raise newException(ValueError, "PostgreSQL enum type not found for " & sqlTypeNameFor[E]())
    packArrayWith(s, enumOid, 4'i32, true, 'i'.cchar, false, enumToDatum)
