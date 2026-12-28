## Internal PostgreSQL C-ABI declarations shared across **Pgxcrown** runtime
## modules.
##
## **Internal module — never exported by `src/pgxcrown.nim`.**
##
## Centralizes server memory allocation (`utils/palloc.h` instead of frontend
## `common/fe_memutils.h`), varlena macros, memory-context callbacks, and
## `c_headers/pgx_types.h` helpers so individual datatype modules do not
## duplicate C imports or `-I c_headers` compiler flags.

import std/os
import ../datatypes/datum

const PgxAbiCHeadersDir = currentSourcePath.parentDir.parentDir / "c_headers"
{.passC: "-I" & quoteShell(PgxAbiCHeadersDir).}

const
  AGG_CONTEXT_AGGREGATE*: cint = 1
  AGG_CONTEXT_WINDOW*: cint = 2

type
  PgxMemoryContext {.importc: "MemoryContext", nodecl.} = pointer

{.push header: "postgres.h".}
proc pstrdup*(x: cstring): cstring {.importc.}
proc VARDATA*(x: pointer): cstring {.importc.}
proc VARDATA_ANY*(x: pointer): cstring {.importc.}
proc VARSIZE_ANY_EXHDR*(x: pointer): csize_t {.importc.}
proc PG_DETOAST_DATUM_PACKED*(d: Datum): pointer {.importc.}
proc pgxPointerGetDatum*(p: pointer): Datum {.importc: "PointerGetDatum".}
proc pgxDatumGetPointer*(d: Datum): pointer {.importc: "DatumGetPointer".}
{.pop.}

{.push header: "pgx_agg.h".}
proc pgx_agg_check_ctx_raw(fcinfo: pointer, aggctx: ptr PgxMemoryContext): cint {.importc: "pgx_agg_check_ctx".}
proc pgx_alloc_zero_in_ctx*(ctx: pointer, size: csize_t): pointer {.importc: "pgx_alloc_zero_in_ctx".}
{.pop.}

proc pgx_agg_check_ctx*(fcinfo: pointer, aggctx: ptr pointer): cint {.inline.} =
  ## Checks whether `fcinfo` is executing inside an aggregate or window context.
  if aggctx == nil:
    return pgx_agg_check_ctx_raw(fcinfo, nil)
  var ctx: PgxMemoryContext = nil
  result = pgx_agg_check_ctx_raw(fcinfo, addr ctx)
  aggctx[] = cast[pointer](ctx)

{.push header: "utils/palloc.h".}
type
  MemoryContextCallbackFunction* = proc(arg: pointer) {.cdecl, gcsafe.}
  MemoryContextCallback* {.importc: "MemoryContextCallback".} = object
    cbFunc* {.importc: "func".}: MemoryContextCallbackFunction
    arg*: pointer
    next*: ptr MemoryContextCallback

proc palloc*(x: cuint): pointer {.importc.}
proc palloc0*(size: csize_t): pointer {.importc: "palloc0".}
proc pfree*(data: pointer) {.importc, noconv, cdecl, noSideEffect, gcsafe.}
proc MemoryContextRegisterResetCallback*(context: pointer, cb: ptr MemoryContextCallback) {.importc: "MemoryContextRegisterResetCallback".}
{.pop.}

template safePfree*(data: pointer) =
  ## Calls PostgreSQL `pfree` only when `data` is non-nil.
  if data != nil:
    pfree(data)

{.push header: "funcapi.h".}
proc MemoryContextSwitchTo*(context: pointer): pointer {.importc: "MemoryContextSwitchTo".}
{.pop.}

{.push header: "pgx_types.h".}
proc pgx_lookup_type_oid*(typname: cstring): Oid {.importc.}
proc pgx_get_array_type_oid*(elemOid: Oid): Oid {.importc.}
proc pgx_enum_label_to_oid*(typname: cstring, label: cstring): Oid {.importc.}
proc pgx_enum_oid_to_label*(enumOid: Oid): cstring {.importc.}
proc pgx_numeric_out_safe*(n: pointer, hadErr: ptr bool, errbuf: cstring, errlen: csize_t): cstring {.importc.}
proc pgx_numeric_in_safe*(s: cstring, hadErr: ptr bool, errbuf: cstring, errlen: csize_t): pointer {.importc.}
proc pgx_float8_to_numeric_safe*(v: float64, hadErr: ptr bool, errbuf: cstring, errlen: csize_t): pointer {.importc.}
proc pgx_numeric_to_int64_safe*(n: pointer, hadErr: ptr bool, errbuf: cstring, errlen: csize_t): int64 {.importc.}
proc pgx_numeric_to_float8_safe*(n: pointer, hadErr: ptr bool, errbuf: cstring, errlen: csize_t): float64 {.importc.}
proc pgx_numeric_cmp_safe*(a, b: pointer, hadErr: ptr bool, errbuf: cstring, errlen: csize_t): int32 {.importc.}
proc pgx_numeric_abs_safe*(a: pointer, hadErr: ptr bool, errbuf: cstring, errlen: csize_t): pointer {.importc.}
proc pgx_numeric_uminus_safe*(a: pointer, hadErr: ptr bool, errbuf: cstring, errlen: csize_t): pointer {.importc.}
proc pgx_numeric_round_safe*(a: pointer, scale: int32, hadErr: ptr bool, errbuf: cstring, errlen: csize_t): pointer {.importc.}
proc pgx_numeric_trunc_safe*(a: pointer, scale: int32, hadErr: ptr bool, errbuf: cstring, errlen: csize_t): pointer {.importc.}
proc pgx_jsonb_numeric_to_int64_safe*(num: pointer, hadErr: ptr bool): int64 {.importc.}
proc pgx_jsonb_numeric_to_float8_safe*(num: pointer, hadErr: ptr bool): float64 {.importc.}
{.pop.}

{.push header: "utils/array.h".}
type
  ArrayType* {.importc.} = object
    ndim*: cint
    dataoffset*: int32
    elemtype*: Oid

proc DatumGetArrayTypeP*(x: Datum): ptr ArrayType {.importc.}
proc ARR_DIMS*(arr: ptr ArrayType): ptr UncheckedArray[cint] {.importc.}
proc ARR_DATA_PTR*(arr: ptr ArrayType): pointer {.importc.}
proc ARR_HASNULL*(arr: ptr ArrayType): bool {.importc.}

proc deconstruct_array*(
  arr: ptr ArrayType,
  elmtype: Oid,
  elmlen: cint,
  elmbyval: bool,
  elmalign: cchar,
  elemsp: ptr ptr Datum,
  nullsp: ptr ptr bool,
  nelemsp: ptr cint
) {.importc.}

proc construct_array*(
  elems: ptr Datum,
  nelems: cint,
  elmtype: Oid,
  elmlen: cint,
  elmbyval: bool,
  elmalign: cchar
): ptr ArrayType {.importc: "construct_array".}

proc construct_md_array*(
  elems: ptr Datum,
  nulls: ptr bool,
  ndims: cint,
  dims: ptr cint,
  lbs: ptr cint,
  elmtype: Oid,
  elmlen: cint,
  elmbyval: bool,
  elmalign: cchar
): ptr ArrayType {.importc: "construct_md_array".}
{.pop.}

proc buildPgArray*(
  elems: ptr Datum,
  nulls: ptr bool,
  hasNulls: bool,
  len: cint,
  elmtype: Oid,
  elmlen: cint,
  elmbyval: bool,
  elmalign: cchar
): ptr ArrayType =
  ## Builds a 1D PostgreSQL `ArrayType` with optional SQL `NULL` bitmap.
  if len == 0:
    return construct_array(nil, 0'i32, elmtype, elmlen, elmbyval, elmalign)
  if not hasNulls or nulls == nil:
    return construct_array(elems, len, elmtype, elmlen, elmbyval, elmalign)
  var dims = len
  var lbs = 1'i32
  return construct_md_array(elems, nulls, 1'i32, addr dims, addr lbs, elmtype, elmlen, elmbyval, elmalign)

type
  PgxFuncHandleObj {.importc: "struct PgxFuncHandle", header: "pgx_func.h", incompleteStruct.} = object
  PgxFuncHandle* = ptr PgxFuncHandleObj

{.push header: "pgx_func.h".}
proc pgx_func_open_safe*(
  fnOid: Oid,
  expectedNargs: cint,
  expectedArgTypes: ptr Oid,
  expectedRetType: Oid,
  maxVolatility: cchar,
  outErrcode: ptr cint,
  errbuf: cstring,
  errbufLen: csize_t
): PgxFuncHandle {.importc.}

proc pgx_func_call_safe*(
  h: PgxFuncHandle,
  nargs: cint,
  args: ptr Datum,
  outIsNull: ptr bool,
  outErrcode: ptr cint,
  errbuf: cstring,
  errbufLen: csize_t
): Datum {.importc.}

proc pgx_func_close*(h: PgxFuncHandle) {.importc.}
proc pgx_func_oid*(h: PgxFuncHandle): Oid {.importc.}
proc pgx_func_name*(h: PgxFuncHandle): cstring {.importc.}
proc pgx_func_volatility*(h: PgxFuncHandle): cchar {.importc.}
proc pgx_func_is_strict*(h: PgxFuncHandle): bool {.importc.}
proc pgx_func_is_valid*(h: PgxFuncHandle): bool {.importc.}
{.pop.}
