## Typed PostgreSQL function-reference handles (`PgFunc0..3`) and `PgRegClass`.
##
## Wraps PostgreSQL `regprocedure` OIDs with validated, ARC-managed handles
## backed by `pgx_func.h` (two-context lifetime, exact signature validation,
## `ACL_EXECUTE` checks, and volatility hierarchy enforcement).
##
## Calls are intentionally explicit via `.call(...)` and `.callOpt(...)`
## (no `()` operator and no purity pragmas), and `Option[T]` input argument
## types are rejected at compile time.

import std/[json, options, typetraits]
import ../datatypes/datum
import ../datatypes/basic
import ../datatypes/codec
import ../datatypes/strings
import ../datatypes/bytea
import ../datatypes/uuid
import ../datatypes/temporal
import ../datatypes/numeric
import ../datatypes/jsonb
import ../datatypes/vector
import ../datatypes/arrays
import ../datatypes/heaptuples
import ../private/pg_abi
import ../reports/errcodes

const PgxFuncErrBufLen = 512

type
  PgVolatility* = enum
    pvImmutable = 'i'
    pvStable = 's'
    pvVolatile = 'v'

  PgRegClass* = distinct Oid

  PgFuncBoxObj = object
    handle: PgxFuncHandle

  PgFuncBox = ref PgFuncBoxObj

  PgFunc0*[R] = object
    box: PgFuncBox

  PgFunc1*[A, R] = object
    box: PgFuncBox

  PgFunc2*[A, B, R] = object
    box: PgFuncBox

  PgFunc3*[A, B, C, R] = object
    box: PgFuncBox

  PgFuncAny = PgFunc0 | PgFunc1 | PgFunc2 | PgFunc3

proc `=destroy`(x: PgFuncBoxObj) =
  if x.handle != nil:
    pgx_func_close(x.handle)

proc `=copy`(dest: var PgFuncBoxObj, src: PgFuncBoxObj) {.error.}

# =============================================================================
# PgRegClass
# =============================================================================

proc oid*(rc: PgRegClass): Oid {.inline, noSideEffect, tags: [].} = Oid(rc)
proc isValid*(rc: PgRegClass): bool {.inline, noSideEffect, tags: [].} = Oid(rc) != 0.Oid
proc `$`*(rc: PgRegClass): string {.inline, noSideEffect, tags: [].} = $uint32(Oid(rc))
proc `==`*(a, b: PgRegClass): bool {.borrow.}

proc pgxSqlType*(_: typedesc[PgRegClass]): string {.inline, noSideEffect, tags: [].} =
  "regclass"

proc pgxOid*(_: typedesc[PgRegClass]): Oid {.inline, noSideEffect, tags: [].} =
  REGCLASSOID

proc pgxArrayOid*(_: typedesc[PgRegClass]): Oid {.inline, noSideEffect, tags: [].} =
  REGCLASSARRAYOID

proc pgxElemMeta*(_: typedesc[PgRegClass]): PgElemMeta {.inline, noSideEffect, tags: [].} =
  initPgElemMeta(REGCLASSOID, 4'i32, true, 'i'.cchar)

proc pgxFromDatum*(_: typedesc[PgRegClass], d: Datum): PgRegClass {.inline, noSideEffect, tags: [].} =
  PgRegClass(DatumGetObjectId(d))

proc pgxToDatum*(rc: PgRegClass): Datum {.inline, noSideEffect, tags: [].} =
  ObjectIdGetDatum(Oid(rc))

# =============================================================================
# Introspection & PgCodec Hooks for PgFunc0..3
# =============================================================================

proc isValid*[F: PgFuncAny](fn: F): bool {.inline.} =
  fn.box != nil and fn.box.handle != nil and pgx_func_is_valid(fn.box.handle)

proc oid*[F: PgFuncAny](fn: F): Oid {.inline.} =
  if fn.box == nil or fn.box.handle == nil:
    0.Oid
  else:
    pgx_func_oid(fn.box.handle)

proc name*[F: PgFuncAny](fn: F): string {.inline.} =
  if fn.box == nil or fn.box.handle == nil:
    return ""
  let cs = pgx_func_name(fn.box.handle)
  if cs == nil: "" else: $cs

proc volatility*[F: PgFuncAny](fn: F): PgVolatility {.inline.} =
  if fn.box == nil or fn.box.handle == nil:
    return pvVolatile
  case char(pgx_func_volatility(fn.box.handle))
  of 'i': pvImmutable
  of 's': pvStable
  else: pvVolatile

proc isStrict*[F: PgFuncAny](fn: F): bool {.inline.} =
  fn.box != nil and fn.box.handle != nil and pgx_func_is_strict(fn.box.handle)

proc formatPgFunc[F: PgFuncAny](fn: F): string =
  if not fn.isValid:
    return "<invalid PgFunc>"
  let n = fn.name
  if n.len > 0:
    n & "(" & $uint32(fn.oid) & ")"
  else:
    $uint32(fn.oid)

proc `$`*[R](fn: PgFunc0[R]): string = formatPgFunc(fn)
proc `$`*[A, R](fn: PgFunc1[A, R]): string = formatPgFunc(fn)
proc `$`*[A, B, R](fn: PgFunc2[A, B, R]): string = formatPgFunc(fn)
proc `$`*[A, B, C, R](fn: PgFunc3[A, B, C, R]): string = formatPgFunc(fn)

proc `==`*[R](a, b: PgFunc0[R]): bool {.inline.} = a.oid == b.oid
proc `==`*[A, R](a, b: PgFunc1[A, R]): bool {.inline.} = a.oid == b.oid
proc `==`*[A, B, R](a, b: PgFunc2[A, B, R]): bool {.inline.} = a.oid == b.oid
proc `==`*[A, B, C, R](a, b: PgFunc3[A, B, C, R]): bool {.inline.} = a.oid == b.oid

# Forward declaration for pgxFromDatum
proc pgxOpenFunc*[F](_: typedesc[F], fnOid: Oid, maxVol: PgVolatility = pvVolatile): F

proc pgxSqlType*[F: PgFuncAny](_: typedesc[F]): string {.inline, noSideEffect, tags: [].} =
  "regprocedure"

proc pgxOid*[F: PgFuncAny](_: typedesc[F]): Oid {.inline, noSideEffect, tags: [].} =
  REGPROCEDUREOID

proc pgxArrayOid*[F: PgFuncAny](_: typedesc[F]): Oid {.inline, noSideEffect, tags: [].} =
  REGPROCEDUREARRAYOID

proc pgxElemMeta*[F: PgFuncAny](_: typedesc[F]): PgElemMeta {.inline, noSideEffect, tags: [].} =
  initPgElemMeta(REGPROCEDUREOID, 4'i32, true, 'i'.cchar)

proc pgxFromDatum*[F: PgFuncAny](_: typedesc[F], d: Datum): F =
  pgxOpenFunc(F, DatumGetObjectId(d), pvVolatile)

proc pgxToDatum*[F: PgFuncAny](fn: F): Datum =
  if not fn.isValid:
    raisePgError("55000", "Cannot encode invalid or closed PgFunc handle to regprocedure Datum")
  ObjectIdGetDatum(fn.oid)

# =============================================================================
# Internal Helpers: Validation, OID Resolution, Arg/Return Marshaling
# =============================================================================

template rejectOptionArg(T: typedesc) =
  when T is Option:
    {.error: "PgFunc input arguments cannot be Option[T]; pass non-optional values only.".}

proc isCompositeObj[T](_: typedesc[T]): bool {.compileTime.} =
  when T is PgText or T is PgBytea or T is PgUuid or T is PgDate or
       T is PgTimestamp or T is PgTimestampTz or T is PgInterval or
       T is PgNumeric or T is JsonbView or T is JsonNode or
       T is PgVector or T is PgFuncAny or T is Option or T is seq:
    false
  elif T is object or T is tuple:
    true
  else:
    false

proc funcTypeOid[T](_: typedesc[T]): Oid =
  mixin pgxOid
  when T is Option:
    funcTypeOid(typeof(default(T).get))
  elif T is PgVector[float64]:
    FLOAT8ARRAYOID
  elif T is PgVector[float32]:
    FLOAT4ARRAYOID
  elif T is PgVector[int32]:
    INT4ARRAYOID
  elif T is PgVector[int64]:
    INT8ARRAYOID
  elif T is PgVector[int16]:
    INT2ARRAYOID
  elif T is PgVector[bool]:
    BOOLARRAYOID
  elif T is seq:
    type ElemT = typeof(default(T)[0])
    when isCompositeObj(ElemT) and not compiles(pgxOid(ElemT)):
      let elemOid = pgOid[ElemT]()
      if elemOid == 0.Oid or elemOid == RECORDOID:
        RECORDARRAYOID
      else:
        let arrOid = pgx_get_array_type_oid(elemOid)
        if arrOid != 0.Oid: arrOid else: RECORDARRAYOID
    else:
      pgArrayOid[ElemT]()
  else:
    pgOid[T]()

type
  EncodedArg = object
    datum: Datum
    htup: HeapTuple
    needFree: bool

proc freeEncodedArg(arg: var EncodedArg) =
  if arg.htup != nil:
    heap_freetuple(arg.htup)
    arg.htup = nil
    arg.datum = NullDatum
    arg.needFree = false
  elif arg.needFree and arg.datum != NullDatum:
    pfree(cast[pointer](DatumGetPointer(arg.datum)))
    arg.datum = NullDatum
    arg.needFree = false

proc encodeFuncArg[T](val: T): EncodedArg =
  rejectOptionArg(T)
  mixin pgxToDatum
  when compiles(pgxToDatum(val)):
    EncodedArg(datum: pgxToDatum(val), htup: nil, needFree: false)
  elif T is PgVector[float64]:
    EncodedArg(datum: returnPgVectorFloat64(val), htup: nil, needFree: not val.isBorrowed)
  elif T is PgVector[float32]:
    EncodedArg(datum: returnPgVectorFloat32(val), htup: nil, needFree: not val.isBorrowed)
  elif T is PgVector[int32]:
    EncodedArg(datum: returnPgVectorInt32(val), htup: nil, needFree: not val.isBorrowed)
  elif T is PgVector[int64]:
    EncodedArg(datum: returnPgVectorInt64(val), htup: nil, needFree: not val.isBorrowed)
  elif T is PgVector[int16]:
    EncodedArg(datum: returnPgVectorInt16(val), htup: nil, needFree: not val.isBorrowed)
  elif T is PgVector[bool]:
    EncodedArg(datum: returnPgVectorBool(val), htup: nil, needFree: not val.isBorrowed)
  elif T is seq:
    type ElemT = typeof(default(T)[0])
    when isCompositeObj(ElemT) and not compiles(pgxToDatum(default(ElemT))):
      EncodedArg(datum: packObjectSeq(val), htup: nil, needFree: true)
    else:
      EncodedArg(datum: toPgArray(val), htup: nil, needFree: true)
  elif isCompositeObj(T):
    let ht = objectToHeapTuple(val)
    EncodedArg(datum: HeapTupleGetDatum(ht), htup: ht, needFree: false)
  elif T is distinct:
    encodeFuncArg(distinctBase(T)(val))
  else:
    var needFree = false
    let d = toDatumTracked(val, needFree)
    EncodedArg(datum: d, htup: nil, needFree: needFree)

proc decodeFuncValue[R](d: Datum): R =
  mixin pgxFromDatum
  when compiles(pgxFromDatum(R, d)):
    pgxFromDatum(R, d)
  elif R is PgVector[float64]:
    getPgVectorFloat64(d)
  elif R is PgVector[float32]:
    getPgVectorFloat32(d)
  elif R is PgVector[int32]:
    getPgVectorInt32(d)
  elif R is PgVector[int64]:
    getPgVectorInt64(d)
  elif R is PgVector[int16]:
    getPgVectorInt16(d)
  elif R is PgVector[bool]:
    getPgVectorBool(d)
  elif R is seq:
    type ElemT = typeof(default(R)[0])
    when isCompositeObj(ElemT) and not compiles(pgxFromDatum(ElemT, d)):
      seqTupleHeaderToObjects[ElemT](d)
    else:
      fromPgArray[ElemT](d)
  elif isCompositeObj(R):
    tupleHeaderToObject[R](DatumGetHeapTupleHeader(d))
  elif R is distinct:
    R(decodeFuncValue[distinctBase(R)](d))
  else:
    fromDatum[R](d)

proc checkPgxErr(errcode: cint, errbuf: openArray[char], fallback: string) =
  if errcode != 0:
    let raw = $cast[cstring](unsafeAddr errbuf[0])
    raisePgError(errcode, if raw.len > 0: raw else: fallback)

proc openFuncBox(
  fnOid: Oid,
  argOids: openArray[Oid],
  retOid: Oid,
  maxVol: PgVolatility
): PgFuncBox =
  var errcode: cint = 0
  var errbuf: array[PgxFuncErrBufLen, char]
  let argsPtr = if argOids.len > 0: unsafeAddr argOids[0] else: nil
  let h = pgx_func_open_safe(
    fnOid,
    cint(argOids.len),
    argsPtr,
    retOid,
    cchar(ord(maxVol)),
    addr errcode,
    cast[cstring](addr errbuf[0]),
    csize_t(PgxFuncErrBufLen)
  )
  if h == nil:
    if errcode == 0:
      errcode = makeSqlState("42883")
    checkPgxErr(errcode, errbuf, "Failed to open PgFunc handle for OID " & $uint32(fnOid))
  PgFuncBox(handle: h)

proc invokeFuncRaw[F: PgFuncAny](
  fn: F,
  encoded: var openArray[EncodedArg],
  outIsNull: var bool
): Datum =
  if not fn.isValid:
    raisePgError("55000", "PgFunc handle is invalid or closed")
  var datums: array[3, Datum]
  for i in 0 ..< encoded.len:
    datums[i] = encoded[i].datum
  let argsPtr = if encoded.len > 0: addr datums[0] else: nil
  var errcode: cint = 0
  var errbuf: array[PgxFuncErrBufLen, char]
  outIsNull = true
  try:
    result = pgx_func_call_safe(
      fn.box.handle,
      cint(encoded.len),
      argsPtr,
      addr outIsNull,
      addr errcode,
      cast[cstring](addr errbuf[0]),
      csize_t(PgxFuncErrBufLen)
    )
    checkPgxErr(errcode, errbuf, "Failed to invoke PgFunc " & fn.name)
  finally:
    for i in 0 ..< encoded.len:
      freeEncodedArg(encoded[i])

# =============================================================================
# Internal Macro Open Hooks (NOT re-exported from src/pgxcrown.nim)
# =============================================================================

proc pgxOpenFunc0*[R](fnOid: Oid, maxVol: PgVolatility = pvVolatile): PgFunc0[R] =
  var emptyArgs: array[0, Oid]
  PgFunc0[R](box: openFuncBox(fnOid, emptyArgs, funcTypeOid(R), maxVol))

proc pgxOpenFunc1*[A, R](fnOid: Oid, maxVol: PgVolatility = pvVolatile): PgFunc1[A, R] =
  rejectOptionArg(A)
  let argOids = [funcTypeOid(A)]
  PgFunc1[A, R](box: openFuncBox(fnOid, argOids, funcTypeOid(R), maxVol))

proc pgxOpenFunc2*[A, B, R](fnOid: Oid, maxVol: PgVolatility = pvVolatile): PgFunc2[A, B, R] =
  rejectOptionArg(A)
  rejectOptionArg(B)
  let argOids = [funcTypeOid(A), funcTypeOid(B)]
  PgFunc2[A, B, R](box: openFuncBox(fnOid, argOids, funcTypeOid(R), maxVol))

proc pgxOpenFunc3*[A, B, C, R](fnOid: Oid, maxVol: PgVolatility = pvVolatile): PgFunc3[A, B, C, R] =
  rejectOptionArg(A)
  rejectOptionArg(B)
  rejectOptionArg(C)
  let argOids = [funcTypeOid(A), funcTypeOid(B), funcTypeOid(C)]
  PgFunc3[A, B, C, R](box: openFuncBox(fnOid, argOids, funcTypeOid(R), maxVol))

proc pgxOpenFunc*[F](_: typedesc[F], fnOid: Oid, maxVol: PgVolatility = pvVolatile): F =
  when F is PgFunc0:
    proc helper[R](_: typedesc[PgFunc0[R]], oid: Oid, mv: PgVolatility): PgFunc0[R] =
      pgxOpenFunc0[R](oid, mv)
    helper(F, fnOid, maxVol)
  elif F is PgFunc1:
    proc helper[A, R](_: typedesc[PgFunc1[A, R]], oid: Oid, mv: PgVolatility): PgFunc1[A, R] =
      pgxOpenFunc1[A, R](oid, mv)
    helper(F, fnOid, maxVol)
  elif F is PgFunc2:
    proc helper[A, B, R](_: typedesc[PgFunc2[A, B, R]], oid: Oid, mv: PgVolatility): PgFunc2[A, B, R] =
      pgxOpenFunc2[A, B, R](oid, mv)
    helper(F, fnOid, maxVol)
  elif F is PgFunc3:
    proc helper[A, B, C, R](_: typedesc[PgFunc3[A, B, C, R]], oid: Oid, mv: PgVolatility): PgFunc3[A, B, C, R] =
      pgxOpenFunc3[A, B, C, R](oid, mv)
    helper(F, fnOid, maxVol)
  else:
    {.error: "pgxOpenFunc expects PgFunc0, PgFunc1, PgFunc2, or PgFunc3.".}

# =============================================================================
# Explicit Invocation API (.call / .callOpt — NO () operator, NO purity pragma)
# =============================================================================

proc finishCall[F: PgFuncAny, R](fn: F, resDatum: Datum, isNull: bool): R =
  when R is Option:
    type InnerR = typeof(default(R).get)
    if isNull:
      none(InnerR)
    else:
      some(decodeFuncValue[InnerR](resDatum))
  else:
    if isNull:
      raise newException(ValueError, "SQL function " & fn.name & " returned NULL")
    decodeFuncValue[R](resDatum)

proc finishCallOpt[R](resDatum: Datum, isNull: bool): Option[R] =
  when R is Option:
    {.error: "Use .call() directly on PgFunc returning Option[R]".}
  else:
    if isNull:
      none(R)
    else:
      some(decodeFuncValue[R](resDatum))

proc call*[R](fn: PgFunc0[R]): R =
  var encoded: array[0, EncodedArg]
  var isNull = true
  let resDatum = invokeFuncRaw(fn, encoded, isNull)
  finishCall[PgFunc0[R], R](fn, resDatum, isNull)

proc callOpt*[R](fn: PgFunc0[R]): Option[R] =
  var encoded: array[0, EncodedArg]
  var isNull = true
  let resDatum = invokeFuncRaw(fn, encoded, isNull)
  finishCallOpt[R](resDatum, isNull)

proc call*[A, R](fn: PgFunc1[A, R], a: A): R =
  rejectOptionArg(A)
  var encoded = [encodeFuncArg(a)]
  var isNull = true
  let resDatum = invokeFuncRaw(fn, encoded, isNull)
  finishCall[PgFunc1[A, R], R](fn, resDatum, isNull)

proc callOpt*[A, R](fn: PgFunc1[A, R], a: A): Option[R] =
  rejectOptionArg(A)
  var encoded = [encodeFuncArg(a)]
  var isNull = true
  let resDatum = invokeFuncRaw(fn, encoded, isNull)
  finishCallOpt[R](resDatum, isNull)

proc call*[A, B, R](fn: PgFunc2[A, B, R], a: A, b: B): R =
  rejectOptionArg(A)
  rejectOptionArg(B)
  var encoded = [encodeFuncArg(a), encodeFuncArg(b)]
  var isNull = true
  let resDatum = invokeFuncRaw(fn, encoded, isNull)
  finishCall[PgFunc2[A, B, R], R](fn, resDatum, isNull)

proc callOpt*[A, B, R](fn: PgFunc2[A, B, R], a: A, b: B): Option[R] =
  rejectOptionArg(A)
  rejectOptionArg(B)
  var encoded = [encodeFuncArg(a), encodeFuncArg(b)]
  var isNull = true
  let resDatum = invokeFuncRaw(fn, encoded, isNull)
  finishCallOpt[R](resDatum, isNull)

proc call*[A, B, C, R](fn: PgFunc3[A, B, C, R], a: A, b: B, c: C): R =
  rejectOptionArg(A)
  rejectOptionArg(B)
  rejectOptionArg(C)
  var encoded = [encodeFuncArg(a), encodeFuncArg(b), encodeFuncArg(c)]
  var isNull = true
  let resDatum = invokeFuncRaw(fn, encoded, isNull)
  finishCall[PgFunc3[A, B, C, R], R](fn, resDatum, isNull)

proc callOpt*[A, B, C, R](fn: PgFunc3[A, B, C, R], a: A, b: B, c: C): Option[R] =
  rejectOptionArg(A)
  rejectOptionArg(B)
  rejectOptionArg(C)
  var encoded = [encodeFuncArg(a), encodeFuncArg(b), encodeFuncArg(c)]
  var isNull = true
  let resDatum = invokeFuncRaw(fn, encoded, isNull)
  finishCallOpt[R](resDatum, isNull)
