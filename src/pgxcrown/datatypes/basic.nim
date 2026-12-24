import std/[options, json]
export options, json

# Basic Data Types definitions from postgres.h
{.push header: "postgres.h".}

type
  Datum* {.importc: "Datum".} = distinct uint64
  
  Text* {.importc: "text".} = object
    vl_len {.importc: "vl_len_".}:   array[4, char]
    vl_dat*:  cstring
 
  Pointer* {.importc: "Pointer".} = cstring
  
  Oid* {.importc: "Oid".} = cuint
  
  const_char* {.importc: "const char*".} = cstring
  
  PDatum* = ptr Datum
  
  POid* = ptr Oid

  NameData* {.importc.} = object
    data*: array[64, char]
  
  Name* = ptr NameData

  oidvector* {.importc.} = object
    vl_len {.importc: "vl_len_".}: int32
    ndim*: cint
    dataoffset*: int32
    elemtype*: Oid
    dim1*: cint
    lbound1*: cint
    values*: UncheckedArray[Oid]
{.pop.}

const NullDatum* = Datum(0)
proc `==`*(a, b: Datum): bool {.borrow.}
proc `$`*(d: Datum): string {.inline.} = $uint64(d)
proc isZero*(d: Datum): bool {.inline.} = uint64(d) == 0'u64

{.push header: "postgres.h".}
proc cstring_to_text*(s: const_char): Text {.importc.}
proc NameStr*(name: NameData): cstring {.importc.}
proc DatumGetObjectId*(datum_id: Datum): Oid {.importc.}
proc DatumGetInt64*(x: Datum): int64 {.importc.}
proc DatumGetInt32*(x: Datum): int32 {.importc.}
proc DatumGetInt16*(x: Datum): int16 {.importc.}
proc DatumGetUInt64*(x: Datum): uint64 {.importc.}
proc DatumGetUInt32*(x: Datum): uint32 {.importc.}
proc DatumGetUInt16*(x: Datum): uint16 {.importc.}
proc DatumGetUInt8*(x: Datum): uint8 {.importc.}
proc DatumGetChar*(x: Datum): cchar {.importc.}
proc DatumGetBool*(x: Datum): bool {.importc.}
proc DatumGetFloat4*(x: Datum): float32 {.importc.}
proc DatumGetFloat8*(x: Datum): float64 {.importc.}
proc DatumGetPointer*(x: Datum): Pointer {.importc.}
proc DatumGetCString*(x: Datum): cstring {.importc.}
proc DatumGetName*(x: Datum): Name {.importc.}

proc ObjectIdGetDatum*(id: Oid): Datum {.importc.}
proc Int64GetDatum*(x: int64): Datum {.importc.}
proc Int32GetDatum*(x: int32): Datum {.importc.}
proc Int16GetDatum*(x: int16): Datum {.importc.}
proc Int8GetDatum*(x: int8): Datum {.importc.}
proc UInt64GetDatum*(x: uint64): Datum {.importc.}
proc UInt32GetDatum*(x: uint32): Datum {.importc.}
proc UInt16GetDatum*(x: uint16): Datum {.importc.}
proc UInt8GetDatum*(x: uint8): Datum {.importc.}
proc CharGetDatum*(x: cchar): Datum {.importc.}
proc BoolGetDatum*(x: bool): Datum {.importc.}
proc Float4GetDatum*(x: float32): Datum {.importc.}
proc Float8GetDatum*(x: float64): Datum {.importc.}
proc PointerGetDatum*(x: Pointer): Datum {.importc.}
proc CStringGetDatum*(x: cstring): Datum {.importc.}
proc pstrdup*(x: cstring): cstring {.importc.}
proc NameGetDatum*(x: Name): Datum {.importc.}
proc VARDATA*(x: pointer): cstring {.importc.}
proc VARDATA_ANY*(x: pointer): cstring {.importc.}
proc palloc*(x: cuint): pointer {.importc.}
{.pop.}

proc DatumGetInt8*(x: Datum): int8 {.inline.} = cast[int8](DatumGetChar(x))

{.push header: "utils/builtins.h".}
proc TextDatumGetCString*(x: Datum): cstring {.importc.}
proc CStringGetTextDatum*(x: cstring): Datum {.importc.}
{.pop.}


{.push header: "utils/datum.h".}
proc datumGetSize*(x: Datum, typByVal: bool, typLen: int): uint {.importc.} 
{.pop.}

{.push header: "utils/lsyscache.h"}
proc getTypeOutputInfo*(t: Oid, tout: ptr Oid, isvarlena: ptr bool) {.importc.}
{.pop.}


# Basic Data Types definitions from fmgr.h
{.push header: "fmgr.h".}

type

  FmgrInfo {.importc: "FmgrInfo".} = object
    fn_oid*: Oid

  FunctionCallInfoBaseData {. importc .} = object
    nargs*: cshort
    flinfo*: ptr FmgrInfo

  #Standard parameter list for fmgr-compatible functions
  FunctionCallInfo* = ptr FunctionCallInfoBaseData

  PGType* = proc(finfo: FunctionCallInfo): Datum {.cdecl, noSideEffect, gcsafe.}

template getFnOid*(fcinfo: FunctionCallInfo): Oid = 
  if fcinfo == nil or fcinfo[].flinfo == nil:
    0.Oid
  else:
    fcinfo[].flinfo[].fn_oid

# Get argument type value declaration

proc getDatumType*(value: cuint): Oid {.importc: "PG_GET_ARG_TYPE".}

proc getDatum*(value: cuint): Datum {.importc: "PG_GETARG_DATUM".}

proc getInt64*(value: cuint): clonglong {.importc: "PG_GETARG_INT64".}

proc getInt32*(value: cuint): cint {.importc: "PG_GETARG_INT32".}

proc getUInt32*(value: cuint): cuint {.importc: "PG_GETARG_UINT32".}

proc getInt16*(value: cuint): cshort {.importc: "PG_GETARG_INT16".}

proc getUInt16*(value: cuint): cushort {.importc: "PG_GETARG_UINT16".}

proc getCString*(value: cuint): cstring {.importc: "PG_GETARG_CSTRING".}

proc getBool*(value: cuint): bool {.importc: "PG_GETARG_BOOL".}

proc getFloat4*(value: cuint): cfloat {.importc: "PG_GETARG_FLOAT4".}

proc getFloat8*(value: cuint): cdouble {.importc: "PG_GETARG_FLOAT8".}

proc DatumGetTextPP*(value: Datum): ptr Text {.importc.}

proc getOid*(value: cuint): Oid {.importc: "PG_GETARG_OID".}

proc getChar*(value: cuint): cchar {.importc:  "PG_GETARG_CHAR".}

proc isArgNull*(value: cuint): bool {.importc: "PG_ARGISNULL".}

# Return types declaration

template returnNull*() =
  ## Marks the current V1 PostgreSQL call result as SQL NULL and returns via Nim's
  ## `return` so enclosing `finally:` blocks (e.g. `withLock`) and ARC destructors run.
  block:
    {.emit: "fcinfo->isnull = true;".}
    return Datum(0)


template returnInt32*(value: typed) =
  return Int32GetDatum(int32(value))

template returnInt16*(value: typed) =
  return Int16GetDatum(int16(value))

template returnUInt32*(value: typed) =
  return UInt32GetDatum(uint32(value))

template returnUInt16*(value: typed) =
  return UInt16GetDatum(uint16(value))

template returnBool*(value: typed) =
  return BoolGetDatum(bool(value))

template returnFloat4*(value: typed) =
  return Float4GetDatum(float32(value))

template returnFloat8*(value: typed) =
  return Float8GetDatum(float64(value))

template returnVarchar*(value: typed) =
  when value is Pointer or value is pointer or value is ptr or value is typeof(nil):
    return PointerGetDatum(cast[Pointer](value))
  else:
    {.error: "returnVarchar expects a varlena pointer (Pointer, ptr Text, or pointer)".}

template returnCString*(value: typed) =
  when value is string:
    block:
      let pgxStr = value
      return CStringGetDatum(pstrdup(cstring(pgxStr)))
  elif value is cstring or value is typeof(nil):
    return CStringGetDatum(value)
  else:
    return CStringGetDatum(cstring(value))


proc DirectFunctionCall1*(fn: PGType, arg1: Datum): Datum {.importc.}
proc DirectFunctionCall2*(fn: PGType, arg1: Datum, arg2: Datum): Datum {.importc.}
proc DirectFunctionCall3*(fn: PGType, arg1: Datum, arg2: Datum, arg3: Datum): Datum {.importc.}
proc DirectFunctionCall4*(fn: PGType, arg1: Datum, arg2: Datum, arg3: Datum, arg4: Datum): Datum {.importc.}
proc DirectFunctionCall5*(fn: PGType, arg1: Datum, arg2: Datum, arg3: Datum, arg4: Datum, arg5: Datum): Datum {.importc.}
proc DirectFunctionCall6*(fn: PGType, arg1: Datum, arg2: Datum, arg3: Datum, arg4: Datum, arg5: Datum, arg6: Datum): Datum {.importc.}
proc DirectFunctionCall7*(fn: PGType, arg1: Datum, arg2: Datum, arg3: Datum, arg4: Datum, arg5: Datum, arg6: Datum, arg7: Datum): Datum {.importc.}
proc DirectFunctionCall8*(fn: PGType, arg1: Datum, arg2: Datum, arg3: Datum, arg4: Datum, arg5: Datum, arg6: Datum, arg7: Datum, arg8: Datum): Datum {.importc.}
proc DirectFunctionCall9*(fn: PGType, arg1: Datum, arg2: Datum, arg3: Datum, arg4: Datum, arg5: Datum, arg6: Datum, arg7: Datum, arg8: Datum, arg9: Datum): Datum {.importc.}

proc OidOutputFunctionCall*(functionId: Oid, value: Datum): cstring {. importc, noconv, cdecl, noSideEffect, gcsafe .}
{.pop.}

template getUInt64*(value: cuint): uint64 = DatumGetUInt64(getDatum(value))

template getInt8*(value: cuint): int8 = cast[int8](DatumGetChar(getDatum(value)))

template getUInt8*(value: cuint): uint8 = DatumGetUInt8(getDatum(value))

{.push header: "utils/fmgrprotos.h".}
proc enum_out*(fcinfo: FunctionCallInfo): Datum {.importc: "enum_out", noconv, cdecl, noSideEffect, gcsafe.}
proc jsonb_in*(fcinfo: FunctionCallInfo): Datum {.importc: "jsonb_in", noconv, cdecl, noSideEffect, gcsafe.}
proc jsonb_out*(fcinfo: FunctionCallInfo): Datum {.importc: "jsonb_out", noconv, cdecl, noSideEffect, gcsafe.}
proc json_in*(fcinfo: FunctionCallInfo): Datum {.importc: "json_in", noconv, cdecl, noSideEffect, gcsafe.}
proc json_out*(fcinfo: FunctionCallInfo): Datum {.importc: "json_out", noconv, cdecl, noSideEffect, gcsafe.}
{.pop.}

{.push header: "funcapi.h".}
type
  FuncCallContextObj* {.importc: "FuncCallContext".} = object
    call_cntr*: uint64
    max_calls*: uint64
    user_fctx*: pointer
    multi_call_memory_ctx*: pointer
    tuple_desc*: pointer
  FuncCallContextPtr* = ptr FuncCallContextObj

proc SRF_IS_FIRSTCALL*(): bool {.importc: "SRF_IS_FIRSTCALL".}
proc SRF_FIRSTCALL_INIT*(): FuncCallContextPtr {.importc: "SRF_FIRSTCALL_INIT".}
proc SRF_PERCALL_SETUP*(): FuncCallContextPtr {.importc: "SRF_PERCALL_SETUP".}
proc MemoryContextSwitchTo*(context: pointer): pointer {.importc: "MemoryContextSwitchTo".}
{.pop.}

{.push header: "utils/palloc.h".}
type
  MemoryContextCallbackFunction* = proc(arg: pointer) {.cdecl, gcsafe.}
  MemoryContextCallback* {.importc: "MemoryContextCallback".} = object
    cbFunc* {.importc: "func".}: MemoryContextCallbackFunction
    arg*: pointer
    next*: ptr MemoryContextCallback

proc palloc0*(size: csize_t): pointer {.importc: "palloc0".}
proc MemoryContextRegisterResetCallback*(context: pointer, cb: ptr MemoryContextCallback) {.importc: "MemoryContextRegisterResetCallback".}
{.pop.}

template SRF_RETURN_NEXT*(funcctx: typed, resultDatum: typed) =
  ## Advances the SRF call counter, marks `ExprMultipleResult`, and returns via Nim's
  ## `return` so `popFrame()`, ARC `=destroy`, and enclosing `finally:` blocks run.
  block:
    let pgxSrfCtx = funcctx
    let pgxSrfRes: Datum = resultDatum
    {.emit: [pgxSrfCtx, "->call_cntr++; ((ReturnSetInfo *) fcinfo->resultinfo)->isDone = ExprMultipleResult;"].}
    return pgxSrfRes

template SRF_RETURN_NEXT_NULL*(funcctx: typed) =
  ## Advances the SRF call counter, marks `ExprMultipleResult` + SQL NULL, and returns via Nim's
  ## `return` so `popFrame()`, ARC `=destroy`, and enclosing `finally:` blocks run.
  block:
    let pgxSrfCtx = funcctx
    {.emit: [pgxSrfCtx, "->call_cntr++; ((ReturnSetInfo *) fcinfo->resultinfo)->isDone = ExprMultipleResult; fcinfo->isnull = true;"].}
    return Datum(0)

template SRF_RETURN_DONE*(funcctx: typed) =
  ## Ends multi-call SRF execution, marks `ExprEndResult` + SQL NULL, and returns via Nim's
  ## `return` so `popFrame()`, ARC `=destroy`, and enclosing `finally:` blocks run.
  block:
    let pgxSrfCtx = funcctx
    {.emit: ["end_MultiFuncCall(fcinfo, ", pgxSrfCtx, "); ((ReturnSetInfo *) fcinfo->resultinfo)->isDone = ExprEndResult; fcinfo->isnull = true;"].}
    return Datum(0)

{.push header: "common/fe_memutils.h".}
proc pfree*(data: pointer) {.importc, noconv, cdecl, noSideEffect, gcsafe.}
{.pop.}

template safePfree*(data: pointer) =
  if data != nil:
    pfree(data)

proc enumOidToString*(oid: Oid): string =
  let cs = DatumGetCString(DirectFunctionCall1(enum_out, ObjectIdGetDatum(oid)))
  if cs != nil:
    result = $cs
    pfree(cs)
  else:
    result = ""

converter DatumToObjectId*(x: Datum): Oid = DatumGetObjectId(x)
proc DatumToUInt32*(x: Datum): uint32 {.inline.} = DatumGetUInt32(x)
converter DatumToInt64*(x: Datum): int64 = DatumGetInt64(x)
converter DatumToInt32*(x: Datum): int32 = DatumGetInt32(x)
converter DatumToInt*(x: Datum): int = int(DatumGetInt64(x))
converter DatumToInt16*(x: Datum): int16 = DatumGetInt16(x)
converter DatumToInt8*(x: Datum): int8 = DatumGetInt8(x)
converter DatumToUInt64*(x: Datum): uint64 = DatumGetUInt64(x)
converter DatumToUInt*(x: Datum): uint = uint(DatumGetUInt64(x))
converter DatumToUInt16*(x: Datum): uint16 = DatumGetUInt16(x)
converter DatumToUInt8*(x: Datum): uint8 = DatumGetUInt8(x)
converter DatumToChar*(x: Datum): cchar = DatumGetChar(x)
converter DatumToBool*(x: Datum): bool = DatumGetBool(x)
converter DatumToFloat4*(x: Datum): float32 = DatumGetFloat4(x)
converter DatumToFloat8*(x: Datum): float64 = DatumGetFloat8(x)
converter DatumToCString*(x: Datum): cstring = DatumGetCString(x)
proc DatumToPointer*(x: Datum): Pointer {.inline.} = DatumGetPointer(x)
converter DatumToNimString*(x: Datum): string =
  if x == Datum(0):
    return ""
  let cs = TextDatumGetCString(x)
  if cs != nil:
    result = $cs
    pfree(cs)
  else:
    result = ""
converter DatumToName*(x: Datum): Name = DatumGetName(x)

converter ObjectIdToDatum*(value: Oid): Datum = ObjectIdGetDatum(value)
proc UInt32ToDatum*(value: uint32): Datum {.inline.} = UInt32GetDatum(value)
converter Int64ToDatum*(value: int64): Datum = Int64GetDatum(value)
converter Int32ToDatum*(value: int32): Datum = Int32GetDatum(value)
converter IntToDatum*(value: int): Datum = Int64GetDatum(int64(value))
converter Int16ToDatum*(value: int16): Datum = Int16GetDatum(value)
converter Int8ToDatum*(value: int8): Datum = Int8GetDatum(value)
converter UInt64ToDatum*(value: uint64): Datum = UInt64GetDatum(value)
converter UIntToDatum*(value: uint): Datum = UInt64GetDatum(uint64(value))
converter UInt16ToDatum*(value: uint16): Datum = UInt16GetDatum(value)
converter UInt8ToDatum*(value: uint8): Datum = UInt8GetDatum(value)
converter CharToDatum*(value: cchar): Datum = CharGetDatum(value)
converter BoolToDatum*(value: bool): Datum = BoolGetDatum(value)
converter Float4ToDatum*(value: float32): Datum = Float4GetDatum(value)
converter Float8ToDatum*(value: float64): Datum = Float8GetDatum(value)
converter CStringToDatum*(value: cstring): Datum = CStringGetDatum(value)
proc PointerToDatum*(value: Pointer): Datum {.inline.} = PointerGetDatum(value)
converter NameToDatum*(value: Name): Datum = NameGetDatum(value)
converter CstringToNimString*(value: cstring): string =
  if value == nil: "" else: $value
converter StringToDatum*(value: string): Datum = CStringGetTextDatum(cstring(value))


