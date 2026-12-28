## Host unit tests for PgFunc0..3 & PgRegClass DDL generation (`src/pgxcrown/tool/pgx.nim`)
## and macro-layer parameter/return marshaling (`src/pgxcrown/private/macros/{abi,returns}.nim`).

import std/[macros, os, osproc, strutils, unittest]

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
""".}

import ../src/pgxcrown
import ../src/pgxcrown/private/macros/checks
from ../src/pgxcrown/private/macros/abi import
  hasOuterBracketType, isPgFuncType, isPgRegClassType, isPgFuncOrRegClassSeq,
  isBuiltinParamOrSeq, isDatumFetchedParam, buildRawParamFetch,
  buildParamDecls, buildAdapterParamDecls, buildDatumConvExpr
from ../src/pgxcrown/private/macros/returns import wrapIteratorReturn

let repoRoot = currentSourcePath().parentDir().parentDir()
let pgxSrcDir = repoRoot / "src"
let cHeadersDir = pgxSrcDir / "pgxcrown" / "c_headers"
let sharedCacheDir = getTempDir() / ("pgx_pgfunc_shared_cache_" & $getCurrentProcessId())

type
  Pass1Result = object
    exitCode: int
    output: string
    sql: string

proc runPass1(projName: string, mainCode: string): Pass1Result =
  let tmpRoot = getTempDir() / ("pgx_pgfunc_test_" & projName & "_" & $getCurrentProcessId())
  let projDir = tmpRoot / projName
  let srcDir = projDir / "src"
  let stagedDir = projDir / ".pgx_build" / "staged_src"
  let outDir = projDir / "out"
  let pass1File = projDir / ".pgx_build" / "pass1.nim"

  if dirExists(tmpRoot): removeDir(tmpRoot)
  createDir(srcDir)
  createDir(stagedDir)
  createDir(outDir)
  createDir(sharedCacheDir)

  writeFile(projDir / "pgxext.json", "{\"version\": \"0.1.0\"}\n")
  writeFile(srcDir / "main.nim", mainCode)
  writeFile(stagedDir / "main.nim", mainCode)
  writeFile(pass1File, "{.warning[UnusedImport]: off.}\nimport pgxcrown/tool/pgx\n")

  var cmd = "nim c --skipParentCfg:on --skipProjCfg:on --noMain --compileOnly --mm:arc" &
            " --path:" & quoteShell(pgxSrcDir) &
            " --path:" & quoteShell(stagedDir) &
            " --nimcache:" & quoteShell(sharedCacheDir) &
            " --passC:" & quoteShell("-I" & cHeadersDir)
  if pgIncludeDirServer.len > 0:
    cmd.add " --passC:" & quoteShell("-I" & pgIncludeDirServer)
  cmd.add " -d:pgxProjectDir=" & quoteShell(projDir) &
          " -d:pgxRealOutDir=" & quoteShell(outDir) &
          " -d:entrypoint=" & quoteShell(stagedDir / "main.nim") &
          " " & quoteShell(pass1File)

  let (outp, code) = execCmdEx(cmd)
  result.exitCode = code
  result.output = outp
  if fileExists(outDir / (projName & ".sql")):
    result.sql = readFile(outDir / (projName & ".sql"))

  if dirExists(tmpRoot): removeDir(tmpRoot)

suite "PgFunc0..3 & PgRegClass DDL generation":
  test "maps PgFunc0..3, nested brackets, Option, seq, iterators, and PgRegClass without falling back to record":
    let mainCode = """
import pgxcrown
import std/options

type FuncMeta* = object
  fn*: PgFunc1[int64, int64]
  tbl*: PgRegClass

proc call0*(f: PgFunc0[int64]): PgFunc0[int64] {.immutable.} = f
proc call1*(f: PgFunc1[int64, int64]): PgFunc1[int64, int64] {.stable.} = f
proc call2*(f: PgFunc2[int64, string, bool]): PgFunc2[int64, string, bool] = f
proc call3*(f: PgFunc3[int64, int64, int64, int64]): PgFunc3[int64, int64, int64, int64] = f

proc nestedFn*(f: PgFunc1[string, PgFunc1[int64, int64]]): PgFunc1[string, PgFunc1[int64, int64]] = f
proc optFn*(f: Option[PgFunc1[int64, int64]]): Option[PgFunc1[int64, int64]] = f
proc optNestedFn*(f: Option[PgFunc1[string, PgFunc1[int64, int64]]]): Option[PgFunc1[string, PgFunc1[int64, int64]]] = f

proc seqFnParamAndRet*(fns: seq[PgFunc1[int64, int64]]): seq[PgFunc1[int64, int64]] = fns
proc seqNestedFn*(fns: seq[PgFunc1[string, PgFunc1[int64, int64]]]): seq[PgFunc1[string, PgFunc1[int64, int64]]] = fns
proc optSeqFn*(fns: Option[seq[PgFunc1[int64, int64]]]): Option[seq[PgFunc1[int64, int64]]] = fns

iterator iterFn*(f: PgFunc1[int64, int64]): PgFunc1[int64, int64] =
  yield f

iterator iterOptFn*(f: Option[PgFunc1[int64, int64]]): Option[PgFunc1[int64, int64]] =
  yield f

proc regClassId*(tbl: PgRegClass): PgRegClass {.stable.} = tbl
proc optRegClass*(tbl: Option[PgRegClass]): Option[PgRegClass] = tbl
proc seqRegClass*(tbls: seq[PgRegClass]): seq[PgRegClass] = tbls
proc optSeqRegClass*(tbls: Option[seq[PgRegClass]]): Option[seq[PgRegClass]] = tbls
"""
    let r = runPass1("pgfunc_ddl_all", mainCode)
    if r.exitCode != 0:
      echo r.output
    check r.exitCode == 0
    check "record" notin r.sql.toLowerAscii()

    # Composite object fields
    check "\"fn\" regprocedure" in r.sql
    check "\"tbl\" regclass" in r.sql

    # PgFunc0..3
    check "FUNCTION call0(regprocedure) returns regprocedure" in r.sql
    check "FUNCTION call1(regprocedure) returns regprocedure" in r.sql
    check "FUNCTION call2(regprocedure) returns regprocedure" in r.sql
    check "FUNCTION call3(regprocedure) returns regprocedure" in r.sql

    # Nested generic brackets
    check "FUNCTION nestedFn(regprocedure) returns regprocedure" in r.sql
    check "FUNCTION optNestedFn(regprocedure DEFAULT NULL) returns regprocedure" in r.sql

    # Option & seq
    check "FUNCTION optFn(regprocedure DEFAULT NULL) returns regprocedure" in r.sql
    check "FUNCTION seqFnParamAndRet(regprocedure[]) returns SETOF regprocedure" in r.sql
    check "FUNCTION seqNestedFn(regprocedure[]) returns SETOF regprocedure" in r.sql
    check "FUNCTION optSeqFn(regprocedure[] DEFAULT NULL) returns regprocedure[]" in r.sql

    # Iterators
    check "FUNCTION iterFn(regprocedure) returns SETOF regprocedure" in r.sql
    check "FUNCTION iterOptFn(regprocedure DEFAULT NULL) returns SETOF regprocedure" in r.sql

    # PgRegClass
    check "FUNCTION regClassId(regclass) returns regclass" in r.sql
    check "FUNCTION optRegClass(regclass DEFAULT NULL) returns regclass" in r.sql
    check "FUNCTION seqRegClass(regclass[]) returns SETOF regclass" in r.sql
    check "FUNCTION optSeqRegClass(regclass[] DEFAULT NULL) returns regclass[]" in r.sql

    # Ensure Option UDFs are NOT marked STRICT
    for blk in r.sql.split("CREATE OR REPLACE FUNCTION "):
      if blk.startsWith("optFn(") or blk.startsWith("optRegClass(") or blk.startsWith("optSeqFn("):
        check "STRICT" notin blk

  test "overloads PgFunc vs PgRegClass distinctly and rejects colliding PgFunc signatures":
    let okCode = """
import pgxcrown
proc handle*(x: PgFunc1[int64, int64]): int64 = 1
proc handle*(x: PgRegClass): int64 = 2
"""
    let rOk = runPass1("pgfunc_overload_ok", okCode)
    if rOk.exitCode != 0:
      echo rOk.output
    check rOk.exitCode == 0
    check "FUNCTION handle(regprocedure) returns int8" in rOk.sql
    check "FUNCTION handle(regclass) returns int8" in rOk.sql

    let badCode = """
import pgxcrown
proc collide*(x: PgFunc1[int64, int64]): int64 = 1
proc collide*(x: PgFunc2[string, string, bool]): int64 = 2
"""
    let rBad = runPass1("pgfunc_overload_bad", badCode)
    check rBad.exitCode != 0
    check "SQL overload signature collision" in rBad.output

suite "PgFunc0..3 & PgRegClass macro ABI layer":
  test "type classifiers, volatility threading, param unpacking, return encoding, and iterator context":
    macro checkPgFuncMacroLayer(): bool =
      # Classifiers
      doAssert hasOuterBracketType("PgFunc1[string, PgFunc1[int64, int64]]", "PgFunc1[")
      doAssert not hasOuterBracketType("PgFunc1[int64] + PgFunc1[string]", "PgFunc1[")
      doAssert isPgFuncType("PgFunc0[int64]")
      doAssert isPgFuncType("PgFunc1[int64, int64]")
      doAssert isPgFuncType("PgFunc2[int64, string, bool]")
      doAssert isPgFuncType("PgFunc3[int64, int64, int64, int64]")
      doAssert isPgFuncType("PgFunc1[string, PgFunc1[int64, int64]]")
      doAssert not isPgFuncType("PgFunc4[int64]")
      doAssert isPgRegClassType("PgRegClass")
      doAssert isPgFuncOrRegClassSeq("seq[PgFunc1[string, PgFunc1[int64, int64]]]")
      doAssert isPgFuncOrRegClassSeq("seq[PgRegClass]")
      doAssert not isPgFuncOrRegClassSeq("seq[int64]")

      doAssert isBuiltinParamOrSeq("PgFunc0[int64]")
      doAssert isBuiltinParamOrSeq("PgFunc1[string, PgFunc1[int64, int64]]")
      doAssert isBuiltinParamOrSeq("seq[PgFunc1[int64, int64]]")
      doAssert isBuiltinParamOrSeq("PgRegClass")
      doAssert isBuiltinParamOrSeq("seq[PgRegClass]")
      doAssert not isDatumFetchedParam("PgFunc1[int64, int64]")
      doAssert not isDatumFetchedParam("PgRegClass")
      doAssert isDatumFetchedParam("seq[PgFunc1[int64, int64]]")
      doAssert isDatumFetchedParam("seq[PgRegClass]")

      # Volatility mapping in buildRawParamFetch
      let immFlags = RoutinePragmaFlags(isImmutable: true)
      let stFlags = RoutinePragmaFlags(isStable: true)
      let volFlags = RoutinePragmaFlags()

      let immFetch = buildRawParamFetch("PgFunc1[int64, int64]", parseExpr("PgFunc1[int64, int64]"), newIntLitNode(0), false, immFlags)
      doAssert "pgxOpenFunc" in immFetch.repr
      doAssert "getOid" in immFetch.repr
      doAssert "pvImmutable" in immFetch.repr

      let stFetch = buildRawParamFetch("PgFunc1[string, PgFunc1[int64, int64]]", parseExpr("PgFunc1[string, PgFunc1[int64, int64]]"), newIntLitNode(0), false, stFlags)
      doAssert "pgxOpenFunc" in stFetch.repr
      doAssert "pvStable" in stFetch.repr

      let volSeqFetch = buildRawParamFetch("seq[PgFunc2[int64, string, bool]]", parseExpr("seq[PgFunc2[int64, string, bool]]"), newIntLitNode(0), false, volFlags)
      doAssert "getArrayOid" in volSeqFetch.repr
      doAssert "pgxOpenFunc" in volSeqFetch.repr
      doAssert "pvVolatile" in volSeqFetch.repr

      let rcFetch = buildRawParamFetch("PgRegClass", parseExpr("PgRegClass"), newIntLitNode(0), false, volFlags)
      doAssert "PgRegClass" in rcFetch.repr
      doAssert "getOid" in rcFetch.repr

      let rcSeqFetch = buildRawParamFetch("seq[PgRegClass]", parseExpr("seq[PgRegClass]"), newIntLitNode(0), false, volFlags)
      doAssert "getArrayOid" in rcSeqFetch.repr
      doAssert "PgRegClass" in rcSeqFetch.repr

      # Adapter & inline param decls preserve PgFunc/PgRegClass and never call tupleHeaderToObject
      let sampleFn = parseStmt("""
proc applyFn(f: PgFunc1[int64, int64], optF: Option[PgFunc1[string, PgFunc1[int64, int64]]],
             fs: seq[PgFunc1[int64, int64]], rc: PgRegClass,
             optRc: Option[PgRegClass], rcs: seq[PgRegClass]): PgFunc1[int64, int64] {.immutable.} =
  f
""")[0]
      var adapterVars = newNimNode(nnkVarSection)
      let argSyms = buildAdapterParamDecls(sampleFn, adapterVars, immFlags)
      doAssert argSyms.len == 6
      let avTxt = adapterVars.repr
      doAssert "tupleHeaderToObject" notin avTxt
      doAssert "seqTupleHeaderToObjects" notin avTxt
      doAssert "pvImmutable" in avTxt
      doAssert "isArgNull" in avTxt
      doAssert "getArrayOid" in avTxt

      var inlineVars = newNimNode(nnkVarSection)
      buildParamDecls(sampleFn, inlineVars, cloneInCtx = false, addUserResult = true, flags = stFlags)
      let ivTxt = inlineVars.repr
      doAssert "tupleHeaderToObject" notin ivTxt
      doAssert "seqTupleHeaderToObjects" notin ivTxt
      doAssert "pvStable" in ivTxt

      # Return encoding uses toDatum / toPgArray (never objectToDatum)
      let fConv = buildDatumConvExpr("PgFunc1[string, PgFunc1[int64, int64]]", macros.ident("fn"))
      doAssert "toDatum" in fConv.repr
      doAssert "objectToDatum" notin fConv.repr

      let rcConv = buildDatumConvExpr("PgRegClass", macros.ident("tbl"))
      doAssert "toDatum" in rcConv.repr
      doAssert "objectToDatum" notin rcConv.repr

      let fSeqConv = buildDatumConvExpr("seq[PgFunc1[int64, int64]]", macros.ident("fns"))
      doAssert "toPgArray" in fSeqConv.repr
      doAssert "objectToDatum" notin fSeqConv.repr

      let rcSeqConv = buildDatumConvExpr("seq[PgRegClass]", macros.ident("tbls"))
      doAssert "toPgArray" in rcSeqConv.repr
      doAssert "objectToDatum" notin rcSeqConv.repr

      # wrapIteratorReturn switches MemoryContext BEFORE pgxOpenFunc runs and threads volatility
      let iterFn = parseStmt("""
iterator streamFn(f: PgFunc1[int64, int64]): PgFunc1[int64, int64] {.stable.} =
  yield f
""")[0]
      let wrappedIter = wrapIteratorReturn(iterFn.body, iterFn, stFlags)
      let iterTxt = wrappedIter.repr
      let switchPos = iterTxt.find("MemoryContextSwitchTo")
      let openPos = iterTxt.find("pgxOpenFunc")
      doAssert switchPos >= 0
      doAssert openPos > switchPos
      doAssert "pvStable" in iterTxt
      doAssert "tupleHeaderToObject" notin iterTxt
      newLit(true)

    check checkPgFuncMacroLayer()

if dirExists(sharedCacheDir):
  removeDir(sharedCacheDir)
