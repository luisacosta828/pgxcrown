import std/[macros, strutils, unittest]

const pgIncludeDirServer = staticExec("pg_config --includedir-server").strip()
const pgIncludeDir = staticExec("pg_config --includedir").strip()
{.passC: "-I" & (if pgIncludeDirServer.len > 0: pgIncludeDirServer else: "/usr/include/postgresql/14/server") &
         " -I" & (if pgIncludeDir.len > 0: pgIncludeDir else: "/usr/include/postgresql").}

{.emit: """
#include <stdarg.h>
#include <stdio.h>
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
""" .}

import ../src/pgxcrown
import ../src/pgxcrown/private/macros/[cache, checks, ast]
from ../src/pgxcrown/private/macros/abi import isBuiltinParamOrSeq, isDatumFetchedParam,
  buildDatumConvExpr, buildRawParamFetch, buildPureNimProc
from ../src/pgxcrown/private/macros/returns import wrapSeqReturn

macro checkCacheLayer(): bool =
  let startIdx = currentFnIdx()
  advanceFnIdx()
  doAssert currentFnIdx() == startIdx + 1
  doAssert stripStars("foo*") == "foo"
  doAssert stripStars("*bar*") == "bar"

  let enumDef = parseStmt("type MyColor* = enum\n  cRed, cBlue")[0][0]
  registerEnum(enumDef)
  doAssert isEnumType("MyColor")
  doAssert isEnumType(cleanMacroTypeName(enumDef[0]))
  doAssert not isEnumType("MissingEnum")

  let distDef = parseStmt("type UserId* = distinct int64")[0][0]
  registerDistinct(distDef)
  doAssert isDistinctType("UserId")
  doAssert distinctBaseTypeStr("UserId") == "int64"
  doAssert cleanMacroTypeName(distDef[0]) == "UserId"

  let srfFn = parseStmt("iterator genItems*(): int32 = yield 1'i32")[0]
  registerRoutine(srfFn, "genItems", "pgx_genItems", isSrf = true, isOverloadedHint = false)
  doAssert isSrfOnlyName("genItems")

  let scalarFn = parseStmt("proc addOne*(x: int32): int32 = x + 1'i32")[0]
  registerRoutine(scalarFn, "addOne", "pgx_addOne", isSrf = false, isOverloadedHint = false)
  doAssert not isSrfOnlyName("addOne")
  newLit(true)

macro checkChecksLayer(): bool =
  let fnImm = parseStmt("proc f(): int32 {.immutable, pgxOutput.} = 1'i32")[0]
  let flags = parseRoutinePragmas(fnImm)
  doAssert flags.isImmutable
  doAssert flags.isOutputFn
  doAssert not flags.isStable
  doAssert not flags.isReceiveFn
  doAssert not flags.isSendFn

  let forbidsNode = buildForbidsPragma()
  doAssert "forbids" in forbidsNode.repr
  doAssert "IOEffect" in forbidsNode.repr
  doAssert "TimeEffect" in forbidsNode.repr

  let effPragmas = buildEffectPragmas([macros.ident("nimcall")], flags)
  doAssert "nimcall" in effPragmas.repr
  doAssert "noSideEffect" in effPragmas.repr
  doAssert "forbids" in effPragmas.repr

  let stabFlags = RoutinePragmaFlags(isStable: true)
  let stabPragmas = buildEffectPragmas([macros.ident("closure")], stabFlags)
  doAssert "DbReadEffect" in stabPragmas.repr

  doAssert isLegacyReturnCall(parseExpr("returnNull()"))
  doAssert isLegacyReturnCall(parseExpr("returnInt32(1)"))
  doAssert isLegacyReturnCall(parseExpr("SRF_RETURN_NEXT(ctx, d)"))
  doAssert isLegacyReturnCall(parseExpr("SRF_RETURN_DONE(ctx)"))
  doAssert not isLegacyReturnCall(parseExpr("myHelper(1)"))

  doAssert hasReturn(parseStmt("return 1"))
  doAssert hasReturn(parseStmt("raise newException(ValueError, \"boom\")"))
  doAssert hasReturn(parseStmt("if true: return 1\nelse: return 2"))
  doAssert not hasReturn(parseStmt("if true: return 1"))
  doAssert hasReturn(parseStmt("returnNull()"))

  doAssert isStatement(parseStmt("let x = 1")[0])
  doAssert isStatement(parseStmt("x = 2")[0])
  doAssert isStatement(parseStmt("returnNull()")[0])
  doAssert not isStatement(parseExpr("x + 1"))

  # Security pragma check passes cleanly on safe UDF AST
  checkSecurityPragmas(fnImm)
  newLit(true)

macro checkAstLayer(): bool =
  let resNode = parseStmt("result = 42")[0]
  let rewritten = analyzeNode(resNode, rewriteResult = true)
  doAssert rewritten.repr == "userResult = 42"

  let echoNode = parseStmt("echo \"hi\"")[0]
  let echoRewritten = analyzeNode(echoNode, rewriteResult = true)
  doAssert "report" in echoRewritten.repr
  doAssert "notice" in echoRewritten.repr

  let nestedProc = parseStmt("proc helper(x: int): int = return x + 1")[0]
  let guardedProc = analyzeNode(nestedProc, rewriteResult = true)
  doAssert "checkStackDepth" in guardedProc.repr

  let importedProc = parseStmt("proc extFn(x: cint) {.importc.}")[0]
  let untouchedProc = analyzeNode(importedProc, rewriteResult = true)
  doAssert "checkStackDepth" notin untouchedProc.repr

  let bodyWithNested = parseStmt("""
proc inner(): int =
  return 99
return 1
""")
  let walked = walkProcBody(bodyWithNested, proc(n: NimNode): NimNode =
    newTree(nnkReturnStmt, newLit(7))
  )
  doAssert "return 99" in walked.repr
  doAssert "return 7" in walked.repr

  let resExpr = parseExpr("result + 1")
  doAssert rewriteResultIdent(resExpr, macros.ident("userResult")).repr == "userResult + 1"

  var exprBody = parseStmt("1 + 2")
  finalizeImplicitReturn(exprBody, hasRetType = true)
  doAssert exprBody[^1].kind == nnkReturnStmt
  doAssert exprBody[^1][0].repr == "1 + 2"

  var stmtBody = parseStmt("let x = 1")
  finalizeImplicitReturn(stmtBody, hasRetType = true)
  doAssert stmtBody[^1].kind == nnkReturnStmt
  doAssert stmtBody[^1][0].repr == "userResult"
  newLit(true)

suite "Pgxcrown - Layered pgxmacros Architecture Suite":

  test "macro_cache tracks indices, enums, distincts, and SRF-only routines":
    check checkCacheLayer()

  test "macro_checks parses pragmas and classifies returns and statements":
    check checkChecksLayer()

  test "macro_ast rewrites result/echo, guards nested procs, and walks returns safely":
    check checkAstLayer()

  test "top-level import pgxcrown exposes only public macro facade":
    static:
      doAssert declared(pgx)
      doAssert declared(pgxWithSym)
      doAssert declared(pgxOverloadSym)
      doAssert not declared(explainWrapper)
      doAssert not declared(generatePgxWrapper)
      doAssert not declared(bindBasicSym)

  test "wrapSeqReturn preserves early return exit and skips nested helper procs":
    macro checkSeqWrap(): bool =
      let body = parseStmt("""
var x: int = 1
var userResult {.used.}: seq[int]
if x <= 0:
  return @[]
proc helper(v: int): int =
  return v * 2
return @[helper(x)]
""")
      let wrapped = wrapSeqReturn(body, "seq[int]")
      let txt = wrapped.repr
      doAssert "pgxSeqBody" in txt
      doAssert "break pgxSeqBody" in txt
      doAssert "return v * 2" in txt
      newLit(true)

    check checkSeqWrap()

  test "abi layer handles Oid, JsonbView, distinct float32 seq, and nil-safe cstring":
    macro checkAbiRegressions(): bool =
      # Oid and JsonbView / PgJsonb recognized as built-in parameters and codecs
      doAssert isBuiltinParamOrSeq("Oid")
      doAssert isBuiltinParamOrSeq("JsonbView")
      doAssert isBuiltinParamOrSeq("PgJsonb")
      doAssert isDatumFetchedParam("JsonbView")
      doAssert isDatumFetchedParam("PgJsonb")

      let oidConv = buildDatumConvExpr("Oid", macros.ident("x"))
      doAssert "objectToDatum" notin oidConv.repr

      let jbConv = buildDatumConvExpr("PgJsonb", macros.ident("v"))
      doAssert "encodeJsonbView" in jbConv.repr

      # Distinct float32 seq must decode via getArrayFloat32 (FLOAT4OID), NOT getArrayFloat64
      let f32DistDef = parseStmt("type ScoreF32* = distinct float32")[0][0]
      registerDistinct(f32DistDef)
      let f32Fetch = buildRawParamFetch(
        "seq[ScoreF32]",
        parseExpr("seq[ScoreF32]"),
        newIntLitNode(0),
        forOption = false
      )
      doAssert "getArrayFloat32" in f32Fetch.repr
      doAssert "getArrayFloat64" notin f32Fetch.repr

      # cstring return guards nil before pstrdup
      let csConv = buildDatumConvExpr("cstring", macros.ident("c"))
      doAssert "== nil" in csConv.repr
      doAssert "pstrdup" in csConv.repr

      # usesLowlevelFcinfo detects legacy V1 / fcinfo bodies and ignores pure Nim UDFs
      doAssert usesLowlevelFcinfo(parseStmt("returnInt32(42)"))
      doAssert usesLowlevelFcinfo(parseStmt("returnNull()"))
      doAssert usesLowlevelFcinfo(parseStmt("let d = getDatum(0)"))
      doAssert usesLowlevelFcinfo(parseStmt("let p = fcinfo"))
      doAssert not usesLowlevelFcinfo(parseStmt("let y = x + 1\nreturn y"))

      # buildPureNimProc keeps signature, strips SQL pragmas, guards stack depth,
      # and emits volatility markers without DirectFunctionCall stubs
      let volFn = parseStmt("proc bump*(x: int32): int32 {.volatile, parallelSafe.} = x + 1'i32")[0]
      let volFlags = parseRoutinePragmas(volFn)
      let pureVol = buildPureNimProc(volFn, volFlags, analyzeNode)
      let pureTxt = pureVol.repr
      doAssert "proc bump*" in pureTxt
      doAssert "checkStackDepth" in pureTxt
      doAssert "pgxMarkDbWrite" in pureTxt
      doAssert "parallelSafe" notin pureTxt
      doAssert "DirectFunctionCall" notin pureTxt
      newLit(true)

    check checkAbiRegressions()
