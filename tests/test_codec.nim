import std/[json, options, strutils, unittest]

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

static int pgx_codec_palloc_cnt = 0;
static int pgx_codec_pfree_cnt = 0;

void pgx_codec_reset_mem(void) {
  pgx_codec_palloc_cnt = 0;
  pgx_codec_pfree_cnt = 0;
}
int pgx_codec_palloc_count(void) { return pgx_codec_palloc_cnt; }
int pgx_codec_pfree_count(void) { return pgx_codec_pfree_cnt; }

void *palloc(Size size) {
  pgx_codec_palloc_cnt++;
  return malloc(size ? size : 1);
}
void *palloc0(Size size) {
  pgx_codec_palloc_cnt++;
  return calloc(1, size ? size : 1);
}
void pfree(void *ptr) {
  if (ptr != NULL) {
    pgx_codec_pfree_cnt++;
    free(ptr);
  }
}

text *cstring_to_text(const char *s) {
  size_t len = s ? strlen(s) : 0;
  text *t = (text *)palloc(VARHDRSZ + len);
  SET_VARSIZE(t, VARHDRSZ + len);
  if (len > 0) memcpy(VARDATA(t), s, len);
  return t;
}

text *cstring_to_text_with_len(const char *s, int len) {
  size_t n = len > 0 ? (size_t)len : 0;
  text *t = (text *)palloc(VARHDRSZ + n);
  SET_VARSIZE(t, VARHDRSZ + n);
  if (n > 0 && s != NULL) memcpy(VARDATA(t), s, n);
  return t;
}

char *text_to_cstring(const text *t) {
  if (t == NULL) abort();
  int len = VARSIZE_ANY_EXHDR(t);
  char *res = (char *)palloc((Size)len + 1);
  if (len > 0) memcpy(res, VARDATA_ANY(t), (size_t)len);
  res[len] = '\0';
  return res;
}

struct varlena *pg_detoast_datum_packed(struct varlena *datum) {
  return datum;
}
""" .}

import ../src/pgxcrown

proc pgx_codec_reset_mem() {.importc.}
proc pgx_codec_palloc_count(): cint {.importc.}
proc pgx_codec_pfree_count(): cint {.importc.}

type
  PlainId = distinct int64

  CustomTag = distinct string

  PluginCoord = object
    x: int32
    y: int32

proc pgxSqlType(_: typedesc[CustomTag]): string = "custom_tag"
proc pgxToDatum(val: CustomTag): Datum = toDatum(int64(string(val).len))
proc pgxFromDatum(_: typedesc[CustomTag], d: Datum): CustomTag =
  CustomTag("len:" & $fromDatum[int64](d))
proc toParam(val: CustomTag): QueryParam =
  toParam("custom:" & string(val))

proc pgxSqlType(_: typedesc[PluginCoord]): string = "plugin_coord"
proc pgxToDatum(val: PluginCoord): Datum =
  toDatum((int64(val.x) shl 32) or (int64(val.y) and 0xFFFF_FFFF'i64))
proc pgxFromDatum(_: typedesc[PluginCoord], d: Datum): PluginCoord =
  let raw = fromDatum[int64](d)
  PluginCoord(x: int32(raw shr 32), y: cast[int32](uint32(raw and 0xFFFF_FFFF'i64)))

suite "Pgxcrown - Concept-Based Codec & Binary/Plugin QueryBuilder Suite":

  test "Nim 2.4.0 concepts match built-ins, Pg*, distinct, and plugin types":
    static:
      doAssert int is PgEncodable
      doAssert int is PgDecodable
      doAssert int is PgCodec
      doAssert int is PgArrayElem
      doAssert int32 is PgCodec
      doAssert int64 is PgCodec
      doAssert uint is PgCodec
      doAssert uint32 is PgCodec
      doAssert uint64 is PgCodec
      doAssert float is PgCodec
      doAssert float32 is PgCodec
      doAssert bool is PgCodec
      doAssert string is PgCodec
      doAssert PgText is PgCodec
      doAssert PgBytea is PgCodec
      doAssert PgUuid is PgCodec
      doAssert PgDate is PgCodec
      doAssert PgTimestamp is PgCodec
      doAssert PgTimestampTz is PgCodec
      doAssert PgInterval is PgCodec
      doAssert PgNumeric is PgCodec
      doAssert JsonNode is PgCodec
      doAssert PlainId is PgCodec
      doAssert PlainId is PgArrayElem
      doAssert CustomTag is PgCodec
      doAssert CustomTag is PgArrayElem
      doAssert PluginCoord is PgCodec
      doAssert PluginCoord is PgEncodable
      doAssert PluginCoord is PgDecodable

  test "64-bit unified metadata: pgSqlType, pgOid, pgArrayOid, pgElemMeta, pgDatumNeedsFree":
    check pgSqlType[int]() == "bigint"
    check pgSqlType[uint]() == "bigint"
    check pgSqlType[float]() == "double precision"
    check pgSqlType[int32]() == "integer"
    check pgSqlType[uint32]() == "oid"
    check pgSqlType[float32]() == "real"
    check pgSqlType[bool]() == "boolean"
    check pgSqlType[string]() == "text"
    check pgSqlType[PgText]() == "text"
    check pgSqlType[PgBytea]() == "bytea"
    check pgSqlType[PgUuid]() == "uuid"
    check pgSqlType[PgDate]() == "date"
    check pgSqlType[PgTimestamp]() == "timestamp"
    check pgSqlType[PgTimestampTz]() == "timestamptz"
    check pgSqlType[PgInterval]() == "interval"
    check pgSqlType[PgNumeric]() == "numeric"
    check pgSqlType[JsonNode]() == "jsonb"
    check pgSqlType[PlainId]() == "bigint"
    check pgSqlType[CustomTag]() == "custom_tag"
    check pgSqlType[PluginCoord]() == "plugin_coord"
    check pgSqlType[Option[int32]]() == "integer"
    check pgSqlType[seq[int]]() == "bigint[]"

    check pgOid[int]() == INT8OID
    check pgOid[uint]() == INT8OID
    check pgOid[float]() == FLOAT8OID
    check pgOid[int32]() == INT4OID
    check pgOid[uint32]() == OIDOID
    check pgOid[float32]() == FLOAT4OID
    check pgOid[PlainId]() == INT8OID
    check pgOid[Option[int32]]() == INT4OID
    check pgOid[seq[int]]() == INT8ARRAYOID
    check pgOid[seq[int32]]() == INT4ARRAYOID

    check pgArrayOid[int]() == INT8ARRAYOID
    check pgArrayOid[int32]() == INT4ARRAYOID
    check pgArrayOid[float]() == FLOAT8ARRAYOID
    check pgArrayOid[float32]() == FLOAT4ARRAYOID
    check pgArrayOid[bool]() == BOOLARRAYOID
    check pgArrayOid[PgUuid]() == UUIDARRAYOID
    check pgArrayOid[PgBytea]() == BYTEAARRAYOID
    check pgArrayOid[JsonNode]() == JSONBARRAYOID
    check pgArrayOid[PlainId]() == INT8ARRAYOID

    let mInt = pgElemMeta[int]()
    check mInt.oid == INT8OID
    check mInt.len == 8'i32
    check mInt.byVal == true
    check mInt.align == 'd'.cchar

    let mInt32 = pgElemMeta[int32]()
    check mInt32.oid == INT4OID
    check mInt32.len == 4'i32
    check mInt32.byVal == true
    check mInt32.align == 'i'.cchar

    let mText = pgElemMeta[string]()
    check mText.oid == TEXTOID
    check mText.len == -1'i32
    check mText.byVal == false
    check mText.align == 'i'.cchar

    # Ownership / free tracking
    check pgDatumNeedsFree[int]() == false
    check pgDatumNeedsFree[int32]() == false
    check pgDatumNeedsFree[float64]() == false
    check pgDatumNeedsFree[bool]() == false
    check pgDatumNeedsFree[PgDate]() == false
    check pgDatumNeedsFree[PgTimestamp]() == false
    check pgDatumNeedsFree[PgTimestampTz]() == false
    check pgDatumNeedsFree[PgNumeric]() == false
    check pgDatumNeedsFree[JsonbView]() == false
    check pgDatumNeedsFree[CustomTag]() == false
    check pgDatumNeedsFree[PluginCoord]() == false
    check pgDatumNeedsFree[string]() == true
    check pgDatumNeedsFree[PgText]() == true
    check pgDatumNeedsFree[PgBytea]() == true
    check pgDatumNeedsFree[PgUuid]() == true
    check pgDatumNeedsFree[PgInterval]() == true
    check pgDatumNeedsFree[JsonNode]() == true
    check pgDatumNeedsFree[PlainId]() == false

  test "fromDatum / toDatum / toDatumTracked roundtrips and leak balance":
    var needFree = true
    let dInt = toDatumTracked(1234567890123'i64, needFree)
    check not needFree
    check fromDatum[int64](dInt) == 1234567890123'i64

    let dPlain = toDatumTracked(PlainId(77'i64), needFree)
    check not needFree
    check int64(fromDatum[PlainId](dPlain)) == 77'i64

    let dTag = toDatumTracked(CustomTag("hello"), needFree)
    check not needFree
    check string(fromDatum[CustomTag](dTag)) == "len:5"

    let dCoord = toDatumTracked(PluginCoord(x: 12'i32, y: -34'i32), needFree)
    check not needFree
    let rtCoord = fromDatum[PluginCoord](dCoord)
    check rtCoord.x == 12'i32
    check rtCoord.y == -34'i32

    check fromDatum[string](NullDatum) == ""

    pgx_codec_reset_mem()
    let dStr = toDatumTracked("pgxcrown-codec", needFree)
    check needFree
    let rtStr = fromDatum[string](dStr)
    check rtStr == "pgxcrown-codec"
    allocator.pfree(cast[pointer](uint64(dStr)))
    check pgx_codec_palloc_count() == pgx_codec_pfree_count()

    let dDirect = cloneInCtx(99'i32, nil)
    check fromDatum[int32](dDirect) == 99'i32

  test "Pg* toParam preserves native binary BoundParams":
    let b = toPgBytea(@[0x01'u8, 0x02'u8, 0x00'u8, 0xff'u8])
    let qpBytea = toParam(b)
    check qpBytea.hasBound
    check qpBytea.bound.kind == bpBytea
    check qpBytea.bound.byteaVal == @[0x01'u8, 0x02'u8, 0x00'u8, 0xff'u8]

    let u = parsePgUuid("a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11")
    let qpUuid = toParam(u)
    check qpUuid.hasBound
    check qpUuid.bound.kind == bpUuid

    let dt = PgDate(days: 100'i32)
    let qpDate = toParam(dt)
    check qpDate.hasBound
    check qpDate.bound.kind == bpDate
    check qpDate.bound.dateDays == 100'i32

    let ts = PgTimestamp(usec: 123456'i64)
    let qpTs = toParam(ts)
    check qpTs.hasBound
    check qpTs.bound.kind == bpTimestamp
    check qpTs.bound.tsUsec == 123456'i64

    let tstz = PgTimestampTz(usec: 654321'i64)
    let qpTstz = toParam(tstz)
    check qpTstz.hasBound
    check qpTstz.bound.kind == bpTimestampTz
    check qpTstz.bound.tstzUsec == 654321'i64

    let iv = PgInterval(usec: 10'i64, days: 2'i32, months: 3'i32)
    let qpIv = toParam(iv)
    check qpIv.hasBound
    check qpIv.bound.kind == bpInterval
    check qpIv.bound.ivMonths == 3'i32

    let num = pgNumeric("123.45")
    let qpNum = toParam(num)
    check qpNum.hasBound
    check qpNum.bound.kind == bpNumeric
    check qpNum.bound.numericLit == "123.45"

    let txt = toPgText("hello")
    let qpTxt = toParam(txt)
    check qpTxt.hasBound
    check qpTxt.bound.kind == bpText
    check qpTxt.bound.textVal == "hello"

    let vec = toPgVector(@[1'i32, 2'i32, 3'i32])
    let qpVec = toParam(vec)
    check qpVec.hasBound
    check qpVec.bound.kind == bpInt4Array
    check qpVec.bound.int4Arr == @[1'i32, 2'i32, 3'i32]

  test "plugin distinct type invokes custom toParam in QueryBuilder without pluginToParam":
    let t = table("items")
    let tag = CustomTag("alpha")
    let ins = InsertInto(t, t.tag).Values(tag)
    check ($ins).contains("'custom:alpha'")
    let insParam = ins.toParameterizedSql()
    check insParam.params.len == 1
    check insParam.params[0].kind == bpText
    check insParam.params[0].textVal == "custom:alpha"

    let sel = Select(t.tag).From(t).Where(t.tag == tag)
    let selParam = sel.toParameterizedSql()
    check selParam.params.len == 1
    check selParam.params[0].kind == bpText
    check selParam.params[0].textVal == "custom:alpha"

    let qpEx = toQueryParamEx(tag)
    check qpEx.hasBound
    check qpEx.bound.kind == bpText
    check qpEx.bound.textVal == "custom:alpha"

    # Plain distinct type without custom toParam falls back to distinctBase binary binding
    let pid = PlainId(42'i64)
    let qpPid = toQueryParamEx(pid)
    check qpPid.hasBound
    check qpPid.bound.kind == bpInt8
    check qpPid.bound.int8Val == 42'i64

  test "default import pgxcrown hides lowlevel C-bridge and legacy converters":
    static:
      doAssert not declared(SRF_RETURN_NEXT)
      doAssert not declared(SRF_RETURN_DONE)
      doAssert not declared(SRF_IS_FIRSTCALL)
      doAssert not declared(returnNull)
      doAssert not declared(returnInt32)
      doAssert not declared(DatumToInt64)
      doAssert not declared(IntToDatum)
      doAssert not declared(CstringToNimString)
      doAssert not declared(DatumToJsonNode)
      doAssert not declared(analyzeNode)
      doAssert not declared(explainWrapper)
      doAssert not declared(generatePgxWrapper)
      doAssert not declared(checkSecurityPragmas)
      doAssert not declared(bindBasicSym)
      doAssert not declared(registerRoutine)
      doAssert not declared(walkProcBody)
      doAssert not declared(pgxDirectCall0)
      doAssert not declared(pgxDirectCallN)
      doAssert not declared(ArrayType)
      doAssert not declared(deconstruct_array)
      doAssert not declared(construct_array)
      doAssert not declared(numeric_out)
      doAssert not declared(getJsonbView)
      doAssert not declared(cstring_to_text_with_len)
      doAssert declared(pgx)
      doAssert declared(pgxWithSym)
      doAssert declared(pgxOverloadSym)
      doAssert declared(toDatum)
      doAssert declared(fromDatum)
      doAssert declared(toString)
      doAssert declared(toSeq)
      doAssert int is PgCodec

  test "signed int8 codec roundtrip preserves negative values without RangeDefect":
    for v in [-128'i8, -5'i8, -1'i8, 0'i8, 1'i8, 127'i8]:
      let d = toDatum(v)
      check fromDatum[int8](d) == v
