import std/[strutils, unittest]

const pgIncludeDirServer = staticExec("pg_config --includedir-server").strip()
const pgIncludeDir = staticExec("pg_config --includedir").strip()
{.passC: "-I" & (if pgIncludeDirServer.len > 0: pgIncludeDirServer else: "/usr/include/postgresql/14/server") &
         " -I" & (if pgIncludeDir.len > 0: pgIncludeDir else: "/usr/include/postgresql").}

{.emit: """/*INCLUDESECTION*/
#include "postgres.h"
#if PG_VERSION_NUM >= 160000
#include "varatt.h"
#endif
#include "utils/builtins.h"
#include "funcapi.h"
""" .}

{.emit: """
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#undef sprintf
#undef vsprintf
#undef snprintf
#undef vsnprintf
#undef strerror
int pg_sprintf(char *str, const char *fmt, ...) {
  va_list args; va_start(args, fmt);
  int r = vsprintf(str, fmt, args);
  va_end(args); return r;
}
int pg_snprintf(char *str, size_t count, const char *fmt, ...) {
  va_list args; va_start(args, fmt);
  int r = vsnprintf(str, count, fmt, args);
  va_end(args); return r;
}
int pg_vsnprintf(char *str, size_t count, const char *fmt, va_list args) {
  return vsnprintf(str, count, fmt, args);
}
char *pg_strerror(int errnum) { return strerror(errnum); }

static int pgx_test_palloc_cnt = 0;
static int pgx_test_pfree_cnt = 0;
static int pgx_test_pstrdup_cnt = 0;
static int pgx_test_text_to_cstring_cnt = 0;
static int pgx_test_end_multifunc_cnt = 0;
static FuncCallContext *pgx_test_last_end_ctx = NULL;

void pgx_test_reset_counters(void) {
  pgx_test_palloc_cnt = 0;
  pgx_test_pfree_cnt = 0;
  pgx_test_pstrdup_cnt = 0;
  pgx_test_text_to_cstring_cnt = 0;
  pgx_test_end_multifunc_cnt = 0;
  pgx_test_last_end_ctx = NULL;
}
int pgx_test_get_palloc_cnt(void) { return pgx_test_palloc_cnt; }
int pgx_test_get_pfree_cnt(void) { return pgx_test_pfree_cnt; }
int pgx_test_get_pstrdup_cnt(void) { return pgx_test_pstrdup_cnt; }
int pgx_test_get_text_to_cstring_cnt(void) { return pgx_test_text_to_cstring_cnt; }
int pgx_test_get_end_multifunc_cnt(void) { return pgx_test_end_multifunc_cnt; }
void *pgx_test_get_last_end_ctx(void) { return (void *)pgx_test_last_end_ctx; }

void *palloc(Size size) {
  pgx_test_palloc_cnt++;
  return malloc(size ? size : 1);
}
void *palloc0(Size size) {
  pgx_test_palloc_cnt++;
  return calloc(1, size ? size : 1);
}
void pfree(void *ptr) {
  if (ptr != NULL) {
    pgx_test_pfree_cnt++;
    free(ptr);
  }
}
char *pstrdup(const char *in) {
  pgx_test_pstrdup_cnt++;
  if (!in) return NULL;
  size_t n = strlen(in) + 1;
  char *out = (char *)palloc(n);
  memcpy(out, in, n);
  return out;
}

void end_MultiFuncCall(PG_FUNCTION_ARGS, FuncCallContext *funcctx) {
  (void)fcinfo;
  pgx_test_end_multifunc_cnt++;
  pgx_test_last_end_ctx = funcctx;
}

typedef Datum (*pgx_test_v1_fn)(PG_FUNCTION_ARGS);

static Datum pgx_test_invoke_v1(void *fn_ptr, bool *out_isnull, int *out_isdone) {
  ReturnSetInfo rsi;
  memset(&rsi, 0, sizeof(rsi));
  rsi.type = T_ReturnSetInfo;
  rsi.isDone = ExprSingleResult;
  LOCAL_FCINFO(fcinfo, 0);
  memset(fcinfo, 0, SizeForFunctionCallInfo(0));
  fcinfo->resultinfo = (fmNodePtr)&rsi;
  fcinfo->isnull = false;
  Datum d = ((pgx_test_v1_fn)fn_ptr)(fcinfo);
  if (out_isnull) *out_isnull = fcinfo->isnull;
  if (out_isdone) *out_isdone = (int)rsi.isDone;
  return d;
}

int pgx_test_expr_single_result(void) { return (int)ExprSingleResult; }
int pgx_test_expr_multiple_result(void) { return (int)ExprMultipleResult; }
int pgx_test_expr_end_result(void) { return (int)ExprEndResult; }

text *cstring_to_text(const char *s) {
  size_t len = s ? strlen(s) : 0;
  text *t = (text *)palloc(VARHDRSZ + len);
  SET_VARSIZE(t, VARHDRSZ + len);
  if (len > 0) memcpy(VARDATA(t), s, len);
  return t;
}

char *text_to_cstring(const text *t) {
  pgx_test_text_to_cstring_cnt++;
  if (t == NULL) abort();
  int len = VARSIZE_ANY_EXHDR(t);
  char *res = (char *)palloc((Size)len + 1);
  if (len > 0) memcpy(res, VARDATA_ANY(t), (size_t)len);
  res[len] = '\0';
  return res;
}
""" .}

import ../src/pgxcrown/pragmas
import ../src/pgxcrown/datatypes/basic
import ../src/pgxcrown/datatypes/converters
import ../src/pgxcrown/runtime/query_builder

converter trapDatumToJsonNode(d: Datum): JsonNode =
  raise newException(AssertionDefect, "must not invoke Datum->JsonNode on Datum equality")

proc pgx_test_reset_counters() {.importc.}
proc pgx_test_get_palloc_cnt(): cint {.importc.}
proc pgx_test_get_pfree_cnt(): cint {.importc.}
proc pgx_test_get_pstrdup_cnt(): cint {.importc.}
proc pgx_test_get_text_to_cstring_cnt(): cint {.importc.}
proc pgx_test_get_end_multifunc_cnt(): cint {.importc.}
proc pgx_test_get_last_end_ctx(): pointer {.importc.}
proc pgx_test_invoke_v1(fnPtr: pointer, outIsNull: ptr bool, outIsDone: ptr cint): Datum {.importc.}
proc pgx_test_expr_single_result(): cint {.importc.}
proc pgx_test_expr_multiple_result(): cint {.importc.}
proc pgx_test_expr_end_result(): cint {.importc.}

type
  ArcDropGuard = object
    counter: ptr int

proc `=copy`(dest: var ArcDropGuard, src: ArcDropGuard) {.error.}

proc `=destroy`(g: ArcDropGuard) =
  if g.counter != nil:
    inc g.counter[]

var gUnitFinallyRuns = 0
var gUnitArcDestroyRuns = 0
var gUnitSrfCtx: FuncCallContextObj
var gUnitSrfCtxEvalCnt = 0
var gUnitSrfDatumEvalCnt = 0
var gUnitSrfNextValue: int32 = 0
var gUnitSrfShouldThrow = false

proc getSrfCtxOnce(): FuncCallContextPtr =
  inc gUnitSrfCtxEvalCnt
  addr gUnitSrfCtx

proc getSrfDatumOnce(): Datum =
  inc gUnitSrfDatumEvalCnt
  if gUnitSrfShouldThrow:
    raise newException(ValueError, "boom in SRF_RETURN_NEXT datum expr")
  Int32GetDatum(gUnitSrfNextValue)

proc v1ReturnNullWithFinally(): Datum {.codegenDecl: "static $# $#(PG_FUNCTION_ARGS)".} =
  var g = ArcDropGuard(counter: addr gUnitArcDestroyRuns)
  try:
    returnNull()
  finally:
    inc gUnitFinallyRuns

proc v1SrfReturnNextWithFinally(): Datum {.codegenDecl: "static $# $#(PG_FUNCTION_ARGS)".} =
  var g = ArcDropGuard(counter: addr gUnitArcDestroyRuns)
  try:
    SRF_RETURN_NEXT(getSrfCtxOnce(), getSrfDatumOnce())
  finally:
    inc gUnitFinallyRuns

proc v1SrfReturnNextNullWithFinally(): Datum {.codegenDecl: "static $# $#(PG_FUNCTION_ARGS)".} =
  var g = ArcDropGuard(counter: addr gUnitArcDestroyRuns)
  try:
    SRF_RETURN_NEXT_NULL(getSrfCtxOnce())
  finally:
    inc gUnitFinallyRuns

proc v1SrfReturnDoneWithFinally(): Datum {.codegenDecl: "static $# $#(PG_FUNCTION_ARGS)".} =
  var g = ArcDropGuard(counter: addr gUnitArcDestroyRuns)
  try:
    SRF_RETURN_DONE(getSrfCtxOnce())
  finally:
    inc gUnitFinallyRuns

suite "Pgxcrown - Distinct Datum & Concrete Basic Converters Suite":

  test "Datum distinct uint64 semantics, NullDatum, ==, $, and isZero":
    check sizeof(Datum) == sizeof(uint64)
    check NullDatum == Datum(0)
    check NullDatum.isZero()
    check Datum(0).isZero()
    check not Datum(1).isZero()
    check $Datum(0) == "0"
    check $Datum(123456789'u64) == "123456789"
    check Datum(42) == Datum(42)
    check Datum(42) != Datum(43)

  test "Concrete integer & Oid converter roundtrips":
    # Oid
    let oidIn = 23.Oid
    let oidDatum: Datum = oidIn
    let oidOut: Oid = oidDatum
    check oidOut == 23.Oid

    # uint32 via explicit helper procs (avoids Oid alias collision)
    let u32Datum = UInt32ToDatum(0xDEADBEEF'u32)
    check DatumToUInt32(u32Datum) == 0xDEADBEEF'u32

    # int64
    for v in [low(int64), -9_000_000_000_000'i64, -1'i64, 0'i64, 42'i64, high(int64)]:
      let d: Datum = v
      let outV: int64 = d
      check outV == v

    # int32
    for v in [low(int32), -42'i32, 0'i32, 123456'i32, high(int32)]:
      let d: Datum = v
      let outV: int32 = d
      check outV == v

    # int (including 64-bit values like 5_000_000_000 and negative values)
    for v in [low(int), -5_000_000_000, -42, 0, 42, 5_000_000_000, high(int)]:
      let d: Datum = v
      let outV: int = d
      check outV == v

    # Cross-check: Int32GetDatum(-42'i32) read back as Nim int (sign-extended in C)
    let d32Neg = Int32GetDatum(-42'i32)
    let iFrom32: int = d32Neg
    check iFrom32 == -42
    let i32From32: int32 = d32Neg
    check i32From32 == -42'i32

    # int16
    for v in [low(int16), -1234'i16, 0'i16, high(int16)]:
      let d: Datum = v
      let outV: int16 = d
      check outV == v

    # int8
    for v in [low(int8), -42'i8, -1'i8, 0'i8, 127'i8]:
      let d: Datum = v
      let outV: int8 = d
      check outV == v
      check DatumGetInt8(d) == v

    # uint64
    for v in [0'u64, 1'u64, 0xCAFEBABEDEADBEEF'u64, high(uint64)]:
      let d: Datum = v
      let outV: uint64 = d
      check outV == v

    # uint
    for v in [0'u, 42'u, 5_000_000_000'u, high(uint)]:
      let d: Datum = v
      let outV: uint = d
      check outV == v

    # uint16
    for v in [0'u16, 1234'u16, high(uint16)]:
      let d: Datum = v
      let outV: uint16 = d
      check outV == v

    # uint8
    for v in [0'u8, 128'u8, high(uint8)]:
      let d: Datum = v
      let outV: uint8 = d
      check outV == v

  test "Concrete char, bool, float32, float64/float, cstring/Pointer, Name roundtrips":
    # char / cchar
    for v in [cchar('\0'), cchar('A'), cchar('z'), cchar('\x7f')]:
      let d: Datum = v
      let outV: cchar = d
      check outV == v
      let outChar: char = d
      check outChar == char(v)

    # bool
    let dTrue: Datum = true
    let dFalse: Datum = false
    let bTrue: bool = dTrue
    let bFalse: bool = dFalse
    check bTrue == true
    check bFalse == false
    check DatumGetBool(dTrue) == true
    check DatumGetBool(dFalse) == false

    # float32 / cfloat
    for v in [0.0'f32, -12.25'f32, 3.5'f32, 1.234567'f32]:
      let d: Datum = v
      let outF32: float32 = d
      let outCFlt: cfloat = d
      check cast[uint32](outF32) == cast[uint32](v)
      check cast[uint32](outCFlt) == cast[uint32](v)
      check cast[uint32](DatumGetFloat4(d)) == cast[uint32](v)

    # float64 / float / cdouble bit-exact precision (must NOT truncate to float32!)
    let pi = 3.141592653589793
    let dPi: Datum = pi
    let outF64: float64 = dPi
    let outFloat: float = dPi
    let outCDbl: cdouble = dPi
    check cast[uint64](outF64) == cast[uint64](pi)
    check cast[uint64](outFloat) == cast[uint64](pi)
    check cast[uint64](outCDbl) == cast[uint64](pi)
    check outFloat == 3.141592653589793

    # cstring & Pointer
    let csIn = cstring("pgxcrown-cstring")
    let csDatum: Datum = csIn
    let csOut: cstring = csDatum
    check $csOut == "pgxcrown-cstring"
    let ptrOut: Pointer = DatumToPointer(csDatum)
    check $ptrOut == "pgxcrown-cstring"
    let ptrDatum = PointerToDatum(ptrOut)
    check ptrDatum == csDatum

    # CstringToNimString (including nil safety)
    let nilCs: cstring = nil
    let sFromNil: string = nilCs
    let sFromCs: string = csIn
    check sFromNil == ""
    check sFromCs == "pgxcrown-cstring"

    # Name
    var nd: NameData
    let label = "custom_pg_name"
    for i, ch in label:
      nd.data[i] = ch
    nd.data[label.len] = '\0'
    let nameIn: Name = addr nd
    let nameDatum: Datum = nameIn
    let nameOut: Name = nameDatum
    check nameOut == nameIn
    check $NameStr(nameOut[]) == "custom_pg_name"

  test "DatumToNimString zero-leak and Datum(0) null safety":
    pgx_test_reset_counters()

    # Null Datum(0) must return "" and NEVER call text_to_cstring
    let emptyFromNull: string = Datum(0)
    check emptyFromNull == ""
    check pgx_test_get_text_to_cstring_cnt() == 0
    check pgx_test_get_palloc_cnt() == 0
    check pgx_test_get_pfree_cnt() == 0

    # Non-null string roundtrip via StringToDatum -> DatumToNimString
    let orig = "PostgreSQL distinct Datum zero-leak test!"
    let d: Datum = orig
    check pgx_test_get_palloc_cnt() == 1 # cstring_to_text allocation

    let pallocBefore = pgx_test_get_palloc_cnt()
    let pfreeBefore = pgx_test_get_pfree_cnt()
    for _ in 0 ..< 100:
      let s: string = d
      check s == orig
    check pgx_test_get_text_to_cstring_cnt() == 100
    let pallocDelta = pgx_test_get_palloc_cnt() - pallocBefore
    let pfreeDelta = pgx_test_get_pfree_cnt() - pfreeBefore
    check pallocDelta == 100
    check pfreeDelta == 100

    # Empty string roundtrip
    let dEmpty: Datum = ""
    let sEmpty: string = dEmpty
    check sEmpty == ""

    # Free the two test text* Datums
    pfree(DatumToPointer(d))
    pfree(DatumToPointer(dEmpty))
    check pgx_test_get_palloc_cnt() == pgx_test_get_pfree_cnt()

  test "Distinct Datum blocks unsafe uint64 / raw-pointer / arithmetic implicit conversions":
    check not compiles((block:
      let x: uint64 = 123'u64
      let s: string = x
      discard s
    ))
    check not compiles((block:
      let x: uint64 = 123'u64
      let c: cstring = x
      discard c
    ))
    check not compiles((block:
      let s: string = "abc"
      let x: uint64 = s
      discard x
    ))
    check not compiles((block:
      let b = true
      let x: uint64 = b
      discard x
    ))
    # Note: with `import basic`, `d == 0` resolves via `IntToDatum(0)`; raw pointer/arithmetic ops on Datum remain blocked.
    check not compiles((block:
      let d = Datum(0)
      discard(d == pointer(nil))
    ))
    check not compiles((block:
      let d = Datum(0)
      let p: pointer = d
      discard p
    ))
    check not compiles((block:
      let p: pointer = nil
      let d: Datum = p
      discard d
    ))
    check not compiles((block:
      let d = Datum(0)
      discard(d + Datum(1))
    ))
    check not compiles((block:
      let d = Datum(0)
      discard(d - Datum(1))
    ))
    check not compiles((block:
      let d = Datum(0)
      discard(d and Datum(1))
    ))
    check not compiles((block:
      let d = Datum(0)
      discard(d shl 1)
    ))

  test "Datum == and != never fall back to competing Datum->JsonNode converters":
    check Datum(42) != Datum(0)
    check Datum(0) == NullDatum
    check Datum(42) == Datum(42)
    check isZero(Datum(0))
    check not isZero(Datum(42))

  test "Raw Datum blocked across QueryBuilder while user distinct uint64 still works":
    type
      ExternalId = distinct uint64
      DistinctDatum = distinct Datum
      BadDatumRow = object
        id: int64
        d: Datum
      BadDatumSeqRow = object
        id: int64
        ds: seq[Datum]
      BadDistinctDatumRow = object
        id: int64
        dd: DistinctDatum

    let itemsTbl = table("items", "i")
    check not compiles(toParam(Datum(42)))
    check not compiles(toQueryParam(Datum(42)))
    check not compiles((block:
      var p: QueryParam = Datum(42)
      p
    ))
    check not compiles(formatSqlValue(Datum(42)))
    check not compiles(formatSqlValue(@[Datum(42)]))
    check not compiles(formatSqlValue(newSeq[Datum]()))
    check not compiles(formatSqlValue(some(Datum(42))))
    check not compiles(formatSqlValue(none(Datum)))
    check not compiles(formatSqlValue(@[some(Datum(42))]))
    check not compiles(toParam(@[Datum(42)]))
    check not compiles(toParam(some(Datum(42))))
    # Note: Row/Values accept varargs[QueryParam, toQueryParam] (covered by toQueryParam above;
    # Nim 2.4.0's `compiles(...)` does not propagate varargs coercion errors even though `nim c` rejects them).
    check not compiles(Update(itemsTbl).Set(itemsTbl.x, Datum(42)))
    check not compiles(itemsTbl.x == Datum(42))
    check not compiles(itemsTbl.x != Datum(42))
    check not compiles(itemsTbl.data["x"] == Datum(42))
    check not compiles(itemsTbl.data["x"] != Datum(42))
    check not compiles(Select(Datum(42) as "x"))
    check not compiles(Datum(42) as "x")
    check not compiles(toOrderExpr(Datum(42)))
    check not compiles(createTableFrom(BadDatumRow))
    check not compiles(createTableFrom(BadDatumSeqRow))
    check not compiles(toParam(DistinctDatum(Datum(1))))
    check not compiles(toQueryParam(DistinctDatum(Datum(1))))
    check not compiles(formatSqlValue(DistinctDatum(Datum(1))))
    check not compiles(itemsTbl.x == DistinctDatum(Datum(1)))
    check not compiles(Select(DistinctDatum(Datum(1)) as "x"))
    check not compiles(createTableFrom(BadDistinctDatumRow))

    # Positive control: user-defined distinct uint64 still works cleanly
    let ext = ExternalId(77'u64)
    check $toParam(ext) == "77"
    let qExt: QueryParam = ext
    check $qExt == "77"
    check formatSqlValue(ext) == "77"
    check formatSqlValue(newSeq[ExternalId]()) == "ARRAY[]::bigint[]"
    let qSel = Select(itemsTbl.id).From(itemsTbl).Where(itemsTbl.id == ext and itemsTbl.data["id"] == ext)
    check "WHERE \"i\".\"id\" = 77" in $qSel
    check "\"i\".\"data\" -> 'id' = 77" in $qSel

  test "Legacy return* templates run finally blocks, ARC =destroy, and return exact Datums":
    var finallyRuns = 0
    var arcDestroyRuns = 0

    proc retI32(v: int32): Datum =
      var g = ArcDropGuard(counter: addr arcDestroyRuns)
      try: returnInt32(v)
      finally: inc finallyRuns

    proc retI16(v: int16): Datum =
      var g = ArcDropGuard(counter: addr arcDestroyRuns)
      try: returnInt16(v)
      finally: inc finallyRuns

    proc retU32(v: uint32): Datum =
      var g = ArcDropGuard(counter: addr arcDestroyRuns)
      try: returnUInt32(v)
      finally: inc finallyRuns

    proc retU16(v: uint16): Datum =
      var g = ArcDropGuard(counter: addr arcDestroyRuns)
      try: returnUInt16(v)
      finally: inc finallyRuns

    proc retBool(v: bool): Datum =
      var g = ArcDropGuard(counter: addr arcDestroyRuns)
      try: returnBool(v)
      finally: inc finallyRuns

    proc retF4(v: float32): Datum =
      var g = ArcDropGuard(counter: addr arcDestroyRuns)
      try: returnFloat4(v)
      finally: inc finallyRuns

    proc retF8(v: float64): Datum =
      var g = ArcDropGuard(counter: addr arcDestroyRuns)
      try: returnFloat8(v)
      finally: inc finallyRuns

    proc retVarchar(v: Pointer): Datum =
      var g = ArcDropGuard(counter: addr arcDestroyRuns)
      try: returnVarchar(v)
      finally: inc finallyRuns

    proc retCStr(v: cstring): Datum =
      var g = ArcDropGuard(counter: addr arcDestroyRuns)
      try: returnCString(v)
      finally: inc finallyRuns

    var dummyVarlena: array[8, char]
    let sampleTextPtr = cast[Pointer](addr dummyVarlena[0])
    let sampleCStr: cstring = "legacy_cstr"

    check DatumGetInt32(retI32(-42'i32)) == -42'i32
    check DatumGetInt16(retI16(-12'i16)) == -12'i16
    check DatumGetUInt32(retU32(123456'u32)) == 123456'u32
    check DatumGetUInt16(retU16(54321'u16)) == 54321'u16
    check DatumGetBool(retBool(true)) == true
    check DatumGetFloat4(retF4(1.5'f32)) == 1.5'f32
    check DatumGetFloat8(retF8(3.25'f64)) == 3.25'f64
    check DatumGetPointer(retVarchar(sampleTextPtr)) == sampleTextPtr
    check $DatumGetCString(retCStr(sampleCStr)) == "legacy_cstr"

    check finallyRuns == 9
    check arcDestroyRuns == 9

    # Boundary values
    check DatumGetInt32(retI32(low(int32))) == low(int32)
    check DatumGetInt32(retI32(high(int32))) == high(int32)
    check DatumGetInt16(retI16(low(int16))) == low(int16)
    check DatumGetInt16(retI16(high(int16))) == high(int16)
    check DatumGetUInt32(retU32(0'u32)) == 0'u32
    check DatumGetUInt32(retU32(high(uint32))) == high(uint32)
    check DatumGetUInt16(retU16(0'u16)) == 0'u16
    check DatumGetUInt16(retU16(high(uint16))) == high(uint16)
    check DatumGetBool(retBool(false)) == false
    check cast[uint32](DatumGetFloat4(retF4(-0.0'f32))) == cast[uint32](-0.0'f32)
    check cast[uint32](DatumGetFloat4(retF4(-12.25'f32))) == cast[uint32](-12.25'f32)
    check DatumGetFloat4(retF4(Inf.float32)) == Inf.float32
    check DatumGetFloat8(retF8(-Inf.float64)) == -Inf.float64
    check $DatumGetCString(retCStr(cstring(""))) == ""
    check finallyRuns == 23
    check arcDestroyRuns == 23

  test "returnCString copies Nim string via pstrdup (no ARC UAF) and keeps cstring/nil zero-copy":
    pgx_test_reset_counters()
    var finallyRuns = 0
    var arcDestroyRuns = 0
    var evalCount = 0

    proc makeDynString(n: int): string =
      inc evalCount
      result = "heap_owned_" & repeat("abcd", 16) & "_" & $n

    proc retLocalNimString(n: int): Datum =
      var g = ArcDropGuard(counter: addr arcDestroyRuns)
      try:
        returnCString(makeDynString(n))
      finally:
        inc finallyRuns

    proc retEmptyNimString(): Datum =
      var s = newStringOfCap(32)
      s.add("x")
      s.setLen(0)
      returnCString(s)

    proc retZeroCopyCStr(cs: cstring): Datum =
      returnCString(cs)

    proc retNilCStr(): Datum =
      returnCString(nil)

    # Local heap-allocated Nim string must be pstrdup'd and survive local ARC destruction
    let expected = "heap_owned_" & repeat("abcd", 16) & "_99"
    let dStr = retLocalNimString(99)
    check evalCount == 1
    check finallyRuns == 1
    check arcDestroyRuns == 1
    check pgx_test_get_pstrdup_cnt() == 1
    check pgx_test_get_palloc_cnt() == 1

    # Churn heap allocations before reading back the returned cstring to catch any UAF
    var churn: seq[string] = @[]
    for i in 0 ..< 64:
      churn.add("ZZZZ_" & repeat("Q", 80) & "_" & $i)
    let csFromStr = DatumGetCString(dStr)
    check csFromStr != nil
    check $csFromStr == expected
    pfree(DatumToPointer(dStr))
    check pgx_test_get_pfree_cnt() == 1

    # Empty Nim string also copies safely via pstrdup
    let dEmpty = retEmptyNimString()
    check pgx_test_get_pstrdup_cnt() == 2
    check $DatumGetCString(dEmpty) == ""
    pfree(DatumToPointer(dEmpty))

    # cstring & nil must remain zero-copy (no pstrdup / palloc)
    let pstrdupBefore = pgx_test_get_pstrdup_cnt()
    let pallocBefore = pgx_test_get_palloc_cnt()
    let rawCs: cstring = "zero_copy_cstr"
    let dCs = retZeroCopyCStr(rawCs)
    check DatumGetCString(dCs) == rawCs
    check $DatumGetCString(dCs) == "zero_copy_cstr"
    let dNil = retNilCStr()
    check DatumGetCString(dNil) == nil
    check pgx_test_get_pstrdup_cnt() == pstrdupBefore
    check pgx_test_get_palloc_cnt() == pallocBefore
    check pgx_test_get_palloc_cnt() == pgx_test_get_pfree_cnt()

  test "returnVarchar accepts pointer/varlena types and rejects non-pointer types at compile time":
    proc acceptPointer(v: Pointer): Datum = returnVarchar(v)
    proc acceptPtrText(v: ptr Text): Datum = returnVarchar(v)
    proc acceptRawPointer(v: pointer): Datum = returnVarchar(v)
    proc acceptPtrByte(v: ptr byte): Datum = returnVarchar(v)
    proc acceptNil(): Datum = returnVarchar(nil)

    var buf: array[8, char]
    var txt: Text
    var b: byte = 7
    check DatumGetPointer(acceptPointer(cast[Pointer](addr buf[0]))) == cast[Pointer](addr buf[0])
    check DatumGetPointer(acceptPtrText(addr txt)) == cast[Pointer](addr txt)
    check DatumGetPointer(acceptRawPointer(addr buf[0])) == cast[Pointer](addr buf[0])
    check DatumGetPointer(acceptPtrByte(addr b)) == cast[Pointer](addr b)
    check DatumGetPointer(acceptNil()) == nil

    # Compile-time rejections for non-pointer types
    check not compiles((proc(): Datum = returnVarchar(42))())
    check not compiles((proc(): Datum = returnVarchar(42'i64))())
    check not compiles((proc(): Datum = returnVarchar(42'u64))())
    check not compiles((proc(): Datum = returnVarchar(3.14'f64))())
    check not compiles((proc(): Datum = returnVarchar(Datum(1)))())
    check not compiles((proc(): Datum = returnVarchar("hello"))())
    check not compiles((proc(): Datum =
      var arr: array[8, char]
      returnVarchar(arr)
    )())

  test "returnNull and SRF_RETURN_* run finally + ARC =destroy and update PG V1/SRF state":
    pgx_test_reset_counters()
    gUnitFinallyRuns = 0
    gUnitArcDestroyRuns = 0
    gUnitSrfCtx = FuncCallContextObj(call_cntr: 10'u64, max_calls: 20'u64)
    gUnitSrfCtxEvalCnt = 0
    gUnitSrfDatumEvalCnt = 0
    gUnitSrfNextValue = 777'i32
    gUnitSrfShouldThrow = false

    # 1. returnNull()
    var isNull = false
    var isDone: cint = -1
    let dNull = pgx_test_invoke_v1(cast[pointer](v1ReturnNullWithFinally), addr isNull, addr isDone)
    check dNull == Datum(0)
    check isNull == true
    check isDone == pgx_test_expr_single_result()
    check gUnitFinallyRuns == 1
    check gUnitArcDestroyRuns == 1

    # 2. SRF_RETURN_NEXT(ctx, datum)
    isNull = true
    isDone = -1
    let dNext = pgx_test_invoke_v1(cast[pointer](v1SrfReturnNextWithFinally), addr isNull, addr isDone)
    check DatumGetInt32(dNext) == 777'i32
    check isNull == false
    check isDone == pgx_test_expr_multiple_result()
    check gUnitSrfCtx.call_cntr == 11'u64
    check gUnitSrfCtxEvalCnt == 1
    check gUnitSrfDatumEvalCnt == 1
    check gUnitFinallyRuns == 2
    check gUnitArcDestroyRuns == 2

    # 3. SRF_RETURN_NEXT_NULL(ctx)
    isNull = false
    isDone = -1
    let dNextNull = pgx_test_invoke_v1(cast[pointer](v1SrfReturnNextNullWithFinally), addr isNull, addr isDone)
    check dNextNull == Datum(0)
    check isNull == true
    check isDone == pgx_test_expr_multiple_result()
    check gUnitSrfCtx.call_cntr == 12'u64
    check gUnitSrfCtxEvalCnt == 2
    check gUnitFinallyRuns == 3
    check gUnitArcDestroyRuns == 3

    # 4. SRF_RETURN_DONE(ctx)
    isNull = false
    isDone = -1
    let dDone = pgx_test_invoke_v1(cast[pointer](v1SrfReturnDoneWithFinally), addr isNull, addr isDone)
    check dDone == Datum(0)
    check isNull == true
    check isDone == pgx_test_expr_end_result()
    check pgx_test_get_end_multifunc_cnt() == 1
    check pgx_test_get_last_end_ctx() == cast[pointer](addr gUnitSrfCtx)
    check gUnitSrfCtxEvalCnt == 3
    check gUnitFinallyRuns == 4
    check gUnitArcDestroyRuns == 4

    # 5. Exception thrown inside SRF_RETURN_NEXT datum argument does not mutate call_cntr
    gUnitSrfShouldThrow = true
    let cntrBefore = gUnitSrfCtx.call_cntr
    var caughtSrfThrow = false
    try:
      discard pgx_test_invoke_v1(cast[pointer](v1SrfReturnNextWithFinally), addr isNull, addr isDone)
    except ValueError:
      caughtSrfThrow = true
    gUnitSrfShouldThrow = false
    check caughtSrfThrow
    check gUnitSrfCtx.call_cntr == cntrBefore
    check gUnitFinallyRuns == 5
    check gUnitArcDestroyRuns == 5

  test "Nested try/finally, throwing argument expr, and conditional early return + fallthrough":
    var orderLog: seq[string] = @[]
    var arcDestroyRuns = 0

    proc nestedFinallyReturn(v: int32): Datum =
      var outerGuard = ArcDropGuard(counter: addr arcDestroyRuns)
      try:
        var innerGuard = ArcDropGuard(counter: addr arcDestroyRuns)
        try:
          returnInt32(v)
        finally:
          orderLog.add("inner")
      finally:
        orderLog.add("outer")

    check DatumGetInt32(nestedFinallyReturn(123'i32)) == 123'i32
    check orderLog == @["inner", "outer"]
    check arcDestroyRuns == 2

    # Exception raised inside argument expression: finally & =destroy must still run
    proc throwingArg(): int32 =
      raise newException(ValueError, "arg eval failed")

    var throwFinallyRuns = 0
    var throwDestroyRuns = 0
    proc returnThrowingArg(): Datum =
      var g = ArcDropGuard(counter: addr throwDestroyRuns)
      try:
        returnInt32(throwingArg())
      finally:
        inc throwFinallyRuns

    var caughtArgErr = false
    try:
      discard returnThrowingArg()
    except ValueError:
      caughtArgErr = true
    check caughtArgErr
    check throwFinallyRuns == 1
    check throwDestroyRuns == 1

    # Conditional early return + fallthrough path
    var condFinallyRuns = 0
    var condDestroyRuns = 0
    proc condReturnOrFallthrough(early: bool, a, b: int32): Datum =
      var g = ArcDropGuard(counter: addr condDestroyRuns)
      try:
        if early:
          returnInt32(a)
        result = Int32GetDatum(b)
      finally:
        inc condFinallyRuns

    check DatumGetInt32(condReturnOrFallthrough(true, 11'i32, 22'i32)) == 11'i32
    check DatumGetInt32(condReturnOrFallthrough(false, 11'i32, 22'i32)) == 22'i32
    check condFinallyRuns == 2
    check condDestroyRuns == 2

  test "datatypes/datum canonical OIDs, PgElemMeta, pragmas module, and 64-bit int/uint/float consistency":
    check BOOLOID == 16.Oid
    check BYTEAOID == 17.Oid
    check INT8OID == 20.Oid
    check INT2OID == 21.Oid
    check INT4OID == 23.Oid
    check TEXTOID == 25.Oid
    check OIDOID == 26.Oid
    check FLOAT4OID == 700.Oid
    check FLOAT8OID == 701.Oid
    check DATEOID == 1082.Oid
    check TIMESTAMPOID == 1114.Oid
    check TIMESTAMPTZOID == 1184.Oid
    check INTERVALOID == 1186.Oid
    check NUMERICOID == 1700.Oid
    check RECORDOID == 2249.Oid
    check UUIDOID == 2950.Oid
    check JSONBOID == 3802.Oid
    check INT4ARRAYOID == 1007.Oid
    check INT8ARRAYOID == 1016.Oid
    check FLOAT8ARRAYOID == 1022.Oid
    check TEXTARRAYOID == 1009.Oid
    check JSONBARRAYOID == 3807.Oid

    let meta = initPgElemMeta(INT8OID, 8'i32, true, 'd'.cchar)
    check meta.oid == INT8OID
    check meta.len == 8'i32
    check meta.byVal == true
    check meta.align == 'd'.cchar

    # Pragmas module exports cleanly and compiles as expected
    proc pureSample(x: int): int {.immutable, parallelSafe.} = x + 1
    check pureSample(41) == 42
    check not declared(pgxPreload)

    # 64-bit int / uint / float consistency in QueryBuilder
    check boundNullOidHint[int]() == 20'u32
    check boundNullOidHint[int64]() == 20'u32
    check boundNullOidHint[int32]() == 23'u32
    check boundNullOidHint[uint]() == 20'u32
    check boundNullOidHint[uint64]() == 20'u32
    check boundNullOidHint[uint32]() == 26'u32
    check boundNullOidHint[float]() == 701'u32
    check boundNullOidHint[float64]() == 701'u32
    check boundNullOidHint[float32]() == 700'u32
    check boundNullOidHint[seq[int]]() == 1016'u32
    check boundNullOidHint[seq[int32]]() == 1007'u32
    check boundNullOidHint[seq[int16]]() == 1005'u32
    check boundNullOidHint[seq[uint32]]() == 1028'u32
    check boundNullOidHint[seq[float32]]() == 1021'u32
    check boundNullOidHint[seq[float]]() == 1022'u32
    check formatSqlValue(newSeq[float32]()) == "ARRAY[]::real[]"

    let bpIntSeq = toBoundParam(@[1, 2, 3])
    check bpIntSeq.kind == bpInt8Array
    check bpIntSeq.int8Arr == @[1'i64, 2'i64, 3'i64]

    let bpInt32Seq = toBoundParam(@[1'i32, 2'i32, 3'i32])
    check bpInt32Seq.kind == bpInt4Array
    check bpInt32Seq.int4Arr == @[1'i32, 2'i32, 3'i32]

    type WideWidths = object
      a: int
      b: int32
      c: uint
      d: uint32
      e: float
      f: float32
      g: seq[int]
      h: seq[int32]
      i: seq[float32]
      j: seq[int16]
      k: seq[uint32]

    let wideDdl = createTableFrom(WideWidths)
    check "\"a\" BIGINT NOT NULL" in wideDdl
    check "\"b\" INTEGER NOT NULL" in wideDdl
    check "\"c\" NUMERIC(20) NOT NULL" in wideDdl
    check "\"d\" OID NOT NULL" in wideDdl
    check "\"e\" DOUBLE PRECISION NOT NULL" in wideDdl
    check "\"f\" REAL NOT NULL" in wideDdl
    check "\"g\" BIGINT[] NOT NULL" in wideDdl
    check "\"h\" INTEGER[] NOT NULL" in wideDdl
    check "\"i\" REAL[] NOT NULL" in wideDdl
    check "\"j\" SMALLINT[] NOT NULL" in wideDdl
    check "\"k\" OID[] NOT NULL" in wideDdl

  test "centralized converters module isolates legacy Datum converters":
    let d32 = UInt32ToDatum(0x12345678'u32)
    check DatumToUInt32(d32) == 0x12345678'u32
    let p = DatumToPointer(PointerToDatum(nil))
    check p == nil
    let d64 = Int64GetDatum(99'i64)
    check DatumGetInt64(d64) == 99'i64
    let dViaConv: Datum = 42'i64
    let backViaConv: int64 = dViaConv
    check backViaConv == 42'i64
