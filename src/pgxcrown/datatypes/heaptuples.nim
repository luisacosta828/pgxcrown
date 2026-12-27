import datum
import ../private/pg_abi
from basic import NameData, OidOutputFunctionCall, PointerGetDatum,
    DatumGetPointer, Pointer,
  ObjectIdGetDatum, CStringGetTextDatum, TextDatumGetCString,
  DatumGetFloat4, DatumGetFloat8, DatumGetChar, DatumGetObjectId,
  DatumGetInt16, DatumGetInt32, DatumGetInt64
import codec
from strings import PgText
from bytea import PgBytea
from uuid import PgUuid
from temporal import PgDate, PgTimestamp, PgTimestampTz, PgInterval
from numeric import PgNumeric
from jsonb import JsonbView

import std/[options, json, strutils, typetraits]

export sqlTypeNameFor, oidToEnum, enumToDatum

{.push header: "access/htup_details.h".}
type
  DatumTupleFields {.importc: "struct DatumTupleFields".} = object
    datum_len*: int32
    datum_typmod*: int32
    datum_typeid*: Oid

  HeapTupleHeaderChoice {.importc: "union".} = object
    t_heap: pointer
    t_datum*: DatumTupleFields

  HeapTupleHeaderData* {.importc: "HeapTupleHeaderData".} = object
    t_choice*: HeapTupleHeaderChoice
    t_ctid*: pointer # ItemPointerData
    t_infomask2*: uint16
    t_infomask*: uint16
    t_hoff*: uint8

  HeapTupleHeader* = ptr HeapTupleHeaderData

  HeapTupleData* {.importc: "HeapTupleData".} = object
    t_len*: uint32
    t_self*: pointer
    t_tableOid*: Oid
    t_data*: HeapTupleHeader

  HeapTuple* = ptr HeapTupleData

  FormData_pg_attribute* {.importc: "FormData_pg_attribute".} = object
    attrelid*: Oid
    attname*: NameData
    atttypid*: Oid
    attnum*: int16
    attisdropped*: bool

  Form_pg_attribute* = ptr FormData_pg_attribute

proc heap_form_tuple*(tupleDescriptor: pointer, values: ptr Datum,
    isnull: ptr bool): HeapTuple {.importc: "heap_form_tuple".}
proc heap_freetuple*(htup: HeapTuple) {.importc: "heap_freetuple".}

{.pop.}

proc HeapTupleGetDatum*(htup: HeapTuple): Datum {.inline.} =
  if htup.isNil: return Datum(0)
  return PointerGetDatum(cast[Pointer](htup.t_data))

{.push header: "access/tupdesc.h".}
type
  TupleDesc* {.importc: "TupleDesc".} = pointer
  TupleDescData* {.importc: "struct TupleDescData".} = object
    natts*: cint

  TupleDescStruct* = ptr TupleDescData

proc DecrTupleDescRefCount*(tup: TupleDesc) {.importc.}
proc CreateTemplateTupleDesc*(natts: cint): TupleDesc {.importc: "CreateTemplateTupleDesc".}
proc TupleDescInitEntry*(desc: TupleDesc, attnum: int16, attname: cstring,
    oidtypeid: Oid, typmod: int32,
    attdim: cint) {.importc: "TupleDescInitEntry".}
proc BlessTupleDesc*(tupdesc: TupleDesc): TupleDesc {.importc: "BlessTupleDesc".}
proc TupleDescAttr*(tupdesc: TupleDesc, i: cint): Form_pg_attribute {.importc: "TupleDescAttr".}
{.pop.}

{.push header: "utils/typcache.h".}
proc lookup_rowtype_tupdesc*(type_id: Oid, typmod: cint): TupleDesc {.importc.}
proc lookup_rowtype_tupdesc_noerror*(type_id: Oid, typmod: int32,
    noError: bool): TupleDesc {.importc: "lookup_rowtype_tupdesc_noerror".}
{.pop.}

{.push header: "executor/executor.h".}
proc GetAttributeByNum*(tup: HeapTupleHeader, attrno: cint,
    isNull: var bool): Datum {.importc.}
{.pop.}

{.push header: "fmgr.h".}
proc getHeapTupleHeader*(value: cuint): HeapTupleHeader {.importc: "PG_GETARG_HEAPTUPLEHEADER".}
proc DatumGetHeapTupleHeader*(d: Datum): HeapTupleHeader {.importc: "DatumGetHeapTupleHeader".}
{.pop.}

proc get_tuple_attr*[T](element: HeapTupleHeader, row: TupleDesc,
    idx: cint): T =
  var isNull: bool
  if not row.isNil and not element.isNil:
    let attr = GetAttributeByNum(element, idx, isNull)
    if not isNull:
      result = fromDatum[T](attr)
    else:
      result = default(T)

proc getTypeId*(tup: HeapTupleHeader): Oid =
  if not tup.isNil:
    return tup.t_choice.t_datum.datum_typeid
  return 0.Oid

proc getTypeMod*(tup: HeapTupleHeader): cint =
  if not tup.isNil:
    return tup.t_choice.t_datum.datum_typmod
  return -1

{.push header: "utils/lsyscache.h".}
proc getTypeOutputInfo*(typeId: Oid, typOutput: var Oid,
    typIsVarlena: var bool) {.importc: "getTypeOutputInfo".}
{.pop.}

proc getTupleDesc*(heapTuple: HeapTupleHeader): TupleDesc {.inline.} =
  var
    tupTypeId = getTypeId(heapTuple)
    tupTypMod = getTypeMod(heapTuple)

  result = lookup_rowtype_tupdesc(tupTypeId, tupTypMod)

proc getTupleStringAttr*(element: HeapTupleHeader, row: TupleDesc,
    idx: cint): string =
  var isNull: bool
  if not row.isNil and not element.isNil:
    let d = GetAttributeByNum(element, idx, isNull)
    if not isNull and d != Datum(0):
      let attr = TupleDescAttr(row, idx - 1)
      if attr != nil:
        var outputProc: Oid
        var isVarlena: bool
        getTypeOutputInfo(attr.atttypid, outputProc, isVarlena)
        if outputProc != 0:
          let cs = OidOutputFunctionCall(outputProc, d)
          if cs != nil:
            result = $cs
            pfree(cs)
            return result
  return ""

# -----------------------------------------------------------------------------
# High-Level Generic Deserializer: HeapTupleHeader -> object
# -----------------------------------------------------------------------------

proc nextValidTableColumn*(tupDesc: TupleDesc,
    startIdx: cint): cint {.inline.} =
  result = startIdx
  let natts = if tupDesc != nil: cast[TupleDescStruct](tupDesc).natts else: 0
  while result <= natts:
    let attr = TupleDescAttr(tupDesc, result - 1)
    if attr != nil and attr.attisdropped:
      result += 1
    else:
      break

proc getTupleAttrOid(tupDesc: TupleDesc, idx: cint): Oid {.inline, noSideEffect, tags: [].} =
  if tupDesc == nil or idx < 1 or idx > cast[TupleDescStruct](tupDesc).natts:
    return 0.Oid
  let attr = TupleDescAttr(tupDesc, idx - 1)
  if attr == nil: return 0.Oid
  attr.atttypid

proc extractField*[FieldT](th: HeapTupleHeader, tupDesc: TupleDesc, idx: cint,
    rawDatum: Datum): FieldT {.tags: [].} =
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      when FieldT is int:
        let colOid = getTupleAttrOid(tupDesc, idx)
        if colOid == INT4OID: int(DatumGetInt32(rawDatum))
        elif colOid == INT2OID: int(DatumGetInt16(rawDatum))
        else: int(DatumGetInt64(rawDatum))
      elif FieldT is float64 or FieldT is cdouble:
        let colOid = getTupleAttrOid(tupDesc, idx)
        if colOid == FLOAT4OID: FieldT(DatumGetFloat4(rawDatum))
        else: FieldT(DatumGetFloat8(rawDatum))
      elif FieldT is distinct:
        FieldT(extractField[distinctBase(FieldT)](th, tupDesc, idx, rawDatum))
      elif FieldT is string:
        getTupleStringAttr(th, tupDesc, idx)
      elif FieldT is cstring:
        {.error: "Raw 'cstring' fields in composite objects are unsafe (no memory ownership). Use 'string' (ORC-managed) or 'PgText' (zero-copy) instead.".}
      elif FieldT is enum:
        let colOid = getTupleAttrOid(tupDesc, idx)
        if colOid == TEXTOID:
          let cs = getTupleStringAttr(th, tupDesc, idx)
          if cs.len > 0:
            try: parseEnum[FieldT](cs)
            except CatchableError: default(FieldT)
          else:
            default(FieldT)
        else:
          try: oidToEnum[FieldT](DatumGetObjectId(rawDatum))
          except CatchableError: default(FieldT)
      elif FieldT is seq:
        if rawDatum == Datum(0):
          result = @[]
        else:
          type ElemT = typeof(default(FieldT)[0])
          let arrPtr = pg_abi.DatumGetArrayTypeP(rawDatum)
          if arrPtr != nil:
            var elemsPtr: ptr Datum
            var nullsPtr: ptr bool
            var nElems: cint
            let meta = pgElemMeta[ElemT]()
            pg_abi.deconstruct_array(arrPtr, meta.oid, meta.len, meta.byVal, meta.align,
                addr elemsPtr, addr nullsPtr, addr nElems)
            let elemArr = cast[ptr UncheckedArray[Datum]](elemsPtr)
            let nullArr = cast[ptr UncheckedArray[bool]](nullsPtr)
            result = newSeq[ElemT](nElems)
            for k in 0 ..< nElems:
              if nullArr == nil or not nullArr[k]:
                result[k] = fromDatum[ElemT](elemArr[k])
            if elemsPtr != nil: pfree(elemsPtr)
            if nullsPtr != nil: pfree(nullsPtr)
          else:
            result = @[]
      elif FieldT is bool or FieldT is int8 or FieldT is uint8 or
           FieldT is int16 or FieldT is cshort or FieldT is uint16 or
           FieldT is int32 or FieldT is cint or FieldT is int64 or FieldT is clonglong or
           FieldT is uint64 or FieldT is uint or FieldT is uint32 or FieldT is cuint or
           FieldT is float32 or FieldT is cfloat or FieldT is char or FieldT is cchar or
           FieldT is PgText or FieldT is PgBytea or FieldT is PgUuid or
           FieldT is PgDate or FieldT is PgTimestamp or FieldT is PgTimestampTz or
           FieldT is PgInterval or FieldT is PgNumeric or FieldT is JsonNode or
           FieldT is JsonbView:
        fromDatum[FieldT](rawDatum)
      else:
        getTupleStringAttr(th, tupDesc, idx)

proc tupleHeaderToObject*[T: object | tuple](th: HeapTupleHeader): T {.tags: [].} =
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      if th.isNil: return default(T)
      let tupDesc = getTupleDesc(th)
      if tupDesc.isNil: return default(T)

      try:
        let descNatts = cast[TupleDescStruct](tupDesc).natts
        var idx: cint = 1
        for name, field in fieldPairs(result):
          idx = nextValidTableColumn(tupDesc, idx)
          if idx < 1 or idx > descNatts:
            when typeof(field) is Option:
              field = none(typeof(field.get))
            else:
              field = default(typeof(field))
          else:
            var isNull: bool
            let rawDatum = GetAttributeByNum(th, idx, isNull)
            if isNull:
              when typeof(field) is Option:
                field = none(typeof(field.get))
              else:
                field = default(typeof(field))
            else:
              when typeof(field) is Option:
                field = some(extractField[typeof(field.get)](th, tupDesc, idx, rawDatum))
              else:
                field = extractField[typeof(field)](th, tupDesc, idx, rawDatum)
            idx += 1
      finally:
        DecrTupleDescRefCount(tupDesc)

# -----------------------------------------------------------------------------
# High-Level Generic Serializer: object -> HeapTuple / Datum
# -----------------------------------------------------------------------------

proc packScalarDatum*[FieldT](val: FieldT, needFree: var bool): Datum {.tags: [].} =
  ## Converts a single composite field or datum element into a PostgreSQL `Datum`,
  ## reporting whether `palloc`'d memory can be safely freed immediately after `heap_form_tuple`.
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      when compiles(toDatum(val)):
        toDatumTracked(val, needFree)
      else:
        needFree = true
        CStringGetTextDatum(cstring($val))

proc htupPackSeq*[E](s: seq[E]): Datum =
  let meta = pgElemMeta[E]()
  if s.len == 0:
    let arrPtr = pg_abi.construct_array(nil, 0'i32, meta.oid, meta.len, meta.byVal, meta.align)
    return PointerGetDatum(cast[Pointer](arrPtr))

  let elemsBuf = cast[ptr UncheckedArray[Datum]](pg_abi.palloc(cuint(s.len * sizeof(Datum))))
  var needFreeElem = false
  for i in 0 ..< s.len:
    var itemFree = false
    elemsBuf[i] = packScalarDatum(s[i], itemFree)
    if itemFree:
      needFreeElem = true
  let arrPtr = pg_abi.construct_array(cast[ptr Datum](elemsBuf), s.len.cint,
      meta.oid, meta.len, meta.byVal, meta.align)
  if needFreeElem:
    for i in 0 ..< s.len:
      if elemsBuf[i] != Datum(0):
        pfree(DatumGetPointer(elemsBuf[i]))
  pfree(elemsBuf)
  PointerGetDatum(cast[Pointer](arrPtr))

proc scalarTypeToPgOid[T](): Oid {.inline.} =
  pgOid[T]()

proc fieldExpectedPgOid[F](): Oid {.inline.} =
  when F is Option:
    scalarTypeToPgOid[typeof(default(F).get)]()
  else:
    scalarTypeToPgOid[F]()

proc buildTupleDescFor*[T: object | tuple](): TupleDesc =
  var numFields: cint = 0
  var dummy: T
  for name, val in fieldPairs(dummy):
    numFields += 1

  if numFields == 0: return nil
  let desc = CreateTemplateTupleDesc(numFields)
  var attrNum: int16 = 1
  for name, val in fieldPairs(dummy):
    let oid = fieldExpectedPgOid[typeof(val)]()
    TupleDescInitEntry(desc, attrNum, cstring(name), oid, -1'i32, 0'i32)
    attrNum += 1
  return BlessTupleDesc(desc)

{.push header: "utils/memutils.h".}
var htup_TopMemoryContext {.importc: "TopMemoryContext".}: pointer
{.pop.}

proc getCachedTupleDescFor*[T: object | tuple](): TupleDesc =
  ## Thread-safe, cached blessed TupleDesc allocated in TopMemoryContext per composite type
  ## to avoid both repeated BlessTupleDesc leaks and dangling pointers across queries.
  var cached {.global.}: TupleDesc = nil
  var rebuild = cached.isNil
  if not rebuild:
    var dummy: T
    var attrIdx: cint = 0
    for _, val in fieldPairs(dummy):
      var isEnumField = false
      when typeof(val) is enum:
        isEnumField = true
      elif typeof(val) is Option:
        when typeof(default(typeof(val)).get()) is enum:
          isEnumField = true
      elif typeof(val) is seq:
        when typeof(default(typeof(val))[0]) is enum:
          isEnumField = true
      if isEnumField:
        let attr = TupleDescAttr(cached, attrIdx)
        if attr == nil or attr.atttypid != fieldExpectedPgOid[typeof(val)]():
          rebuild = true
      attrIdx += 1
  if rebuild:
    let oldCtx = if htup_TopMemoryContext != nil: pg_abi.MemoryContextSwitchTo(
        htup_TopMemoryContext) else: nil
    try:
      cached = buildTupleDescFor[T]()
    finally:
      if oldCtx != nil:
        discard pg_abi.MemoryContextSwitchTo(oldCtx)
  return cached

proc objectToHeapTuple*[T: object | tuple](obj: T,
    customDesc: TupleDesc = nil): HeapTuple {.tags: [].} =
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      var lookupDesc: TupleDesc = nil
      var tupDesc: TupleDesc = customDesc
      if tupDesc.isNil:
        when T is object:
          let namedOid = pgx_lookup_type_oid(cstring(sqlTypeNameFor[T]()))
          if namedOid != 0.Oid:
            lookupDesc = lookup_rowtype_tupdesc_noerror(namedOid, -1'i32, true)
            tupDesc = lookupDesc
        if tupDesc.isNil:
          tupDesc = getCachedTupleDescFor[T]()
      if tupDesc.isNil: return nil

      try:
        let descNatts = cast[TupleDescStruct](tupDesc).natts
        if descNatts <= 0: return nil
        var numFields: cint = 0
        for name, val in fieldPairs(obj):
          numFields += 1

        if numFields == 0: return nil
        var values = newSeq[Datum](descNatts)
        var nulls = newSeq[bool](descNatts)
        var freeAfterForm = newSeq[bool](descNatts)
        for k in 0 ..< descNatts:
          nulls[k] = true

        var colIdx: cint = 1
        for name, val in fieldPairs(obj):
          colIdx = nextValidTableColumn(tupDesc, colIdx)
          if colIdx >= 1 and colIdx <= descNatts:
            let slot = int(colIdx - 1)
            when typeof(val) is Option:
              if val.isNone:
                nulls[slot] = true
                values[slot] = Datum(0)
              else:
                nulls[slot] = false
                let innerVal = val.get
                when typeof(innerVal) is seq:
                  values[slot] = htupPackSeq(innerVal)
                  freeAfterForm[slot] = true
                else:
                  var needFree = false
                  values[slot] = packScalarDatum(innerVal, needFree)
                  freeAfterForm[slot] = needFree
            else:
              nulls[slot] = false
              when typeof(val) is seq:
                values[slot] = htupPackSeq(val)
                freeAfterForm[slot] = true
              else:
                var needFree = false
                values[slot] = packScalarDatum(val, needFree)
                freeAfterForm[slot] = needFree
          colIdx += 1

        let htup = heap_form_tuple(tupDesc, cast[ptr Datum](addr values[0]),
            cast[ptr bool](addr nulls[0]))
        for k in 0 ..< descNatts:
          if freeAfterForm[k] and not nulls[k] and values[k] != Datum(0):
            pfree(DatumGetPointer(values[k]))
        return htup
      finally:
        if lookupDesc != nil:
          DecrTupleDescRefCount(lookupDesc)

proc objectToDatum*[T: object | tuple](obj: T,
    customDesc: TupleDesc = nil): Datum {.tags: [].} =
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      let htup = objectToHeapTuple[T](obj, customDesc)
      if htup.isNil: return Datum(0)
      return HeapTupleGetDatum(htup)

proc objectToDatum*[T: distinct](obj: T): Datum {.tags: [].} =
  var dummy = false
  packScalarDatum(distinctBase(T)(obj), dummy)

proc objectToDatum*[T: enum](obj: T): Datum {.tags: [].} =
  enumToDatum(obj)

proc packObjectSeq*[T: object | tuple](s: seq[T]): Datum {.tags: [].} =
  ## Packs a sequence of composite objects or tuples into a PostgreSQL record/composite array Datum.
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      var elemOid = pgx_lookup_type_oid(cstring(sqlTypeNameFor[T]()))
      if elemOid == 0.Oid:
        elemOid = 2249.Oid # RECORDOID
      if s.len == 0:
        let arrPtr = pg_abi.construct_array(nil, 0'i32, elemOid, -1'i32, false, 'd'.cchar)
        return PointerGetDatum(cast[Pointer](arrPtr))
      let elemsBuf = cast[ptr UncheckedArray[Datum]](pg_abi.palloc(cuint(s.len * sizeof(Datum))))
      for i in 0 ..< s.len:
        elemsBuf[i] = objectToDatum(s[i])
      let arrPtr = pg_abi.construct_array(cast[ptr Datum](elemsBuf), s.len.cint,
          elemOid, -1'i32, false, 'd'.cchar)
      pfree(elemsBuf)
      return PointerGetDatum(cast[Pointer](arrPtr))
