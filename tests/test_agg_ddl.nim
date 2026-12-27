## Host unit tests for Custom Aggregates Pass 1 AST extraction, DDL generation,
## validation errors, overloading, Pass 4 pgxBindAggregate emission, and
## SchemaSnapshot migrations (`src/pgxcrown/tool/pgx.nim` & `ext_meta.nim`).

import std/[json, os, osproc, strutils, unittest]
import ../src/pgxcrown/tool/ext_meta

let repoRoot = currentSourcePath().parentDir().parentDir()
let pgxSrcDir = repoRoot / "src"
let cHeadersDir = pgxSrcDir / "pgxcrown" / "c_headers"

proc getPgIncludeDir(): string =
  let (outp, code) = execCmdEx("pg_config --includedir-server")
  if code == 0:
    result = outp.strip()
  else:
    result = ""

let pgIncludeDir = getPgIncludeDir()

type
  Pass1Result = object
    exitCode: int
    output: string
    sql: string
    functionsJson: string
    stagedMain: string
    stagedSub: string
    schemaJson: string
    migSql: string

let sharedCacheDir = getTempDir() / ("pgx_agg_shared_cache_" & $getCurrentProcessId())

proc runPass1(
  projName: string,
  mainCode: string,
  subFiles: seq[tuple[relPath: string, code: string]] = @[],
  version: string = "0.1.0",
  existingBuildDir: string = ""
): Pass1Result =
  let tmpRoot =
    if existingBuildDir.len > 0: existingBuildDir
    else: getTempDir() / ("pgx_agg_test_" & projName & "_" & $getCurrentProcessId())
  let projDir = tmpRoot / projName
  let srcDir = projDir / "src"
  let stagedDir = projDir / ".pgx_build" / "staged_src"
  let outDir = projDir / "out"
  let cacheDir = sharedCacheDir
  let pass1File = projDir / ".pgx_build" / "pass1.nim"

  if dirExists(stagedDir): removeDir(stagedDir)
  if dirExists(outDir): removeDir(outDir)
  createDir(srcDir)
  createDir(stagedDir)
  createDir(outDir)
  createDir(cacheDir)

  writeFile(projDir / "pgxext.json", """{"version": """" & version & """"}""" & "\n")
  writeFile(srcDir / "main.nim", mainCode)
  writeFile(stagedDir / "main.nim", mainCode)
  for sf in subFiles:
    let srcSub = srcDir / sf.relPath
    let stagedSub = stagedDir / sf.relPath
    createDir(srcSub.parentDir())
    createDir(stagedSub.parentDir())
    writeFile(srcSub, sf.code)
    writeFile(stagedSub, sf.code)

  writeFile(pass1File, "{.warning[UnusedImport]: off.}\nimport pgxcrown/tool/pgx\n")

  var cmd = "nim c --skipParentCfg:on --skipProjCfg:on --noMain --compileOnly --mm:arc" &
            " --path:" & quoteShell(pgxSrcDir) &
            " --path:" & quoteShell(stagedDir) &
            " --nimcache:" & quoteShell(cacheDir) &
            " --passC:" & quoteShell("-I" & cHeadersDir)
  if pgIncludeDir.len > 0:
    cmd.add " --passC:" & quoteShell("-I" & pgIncludeDir)
  cmd.add " -d:pgxProjectDir=" & quoteShell(projDir) &
          " -d:pgxRealOutDir=" & quoteShell(outDir) &
          " -d:entrypoint=" & quoteShell(stagedDir / "main.nim") &
          " " & quoteShell(pass1File)

  let (outp, code) = execCmdEx(cmd)
  result.exitCode = code
  result.output = outp
  if fileExists(outDir / (projName & ".sql")):
    result.sql = readFile(outDir / (projName & ".sql"))
  if fileExists(outDir / (projName & ".functions.json")):
    result.functionsJson = readFile(outDir / (projName & ".functions.json"))
  if fileExists(stagedDir / "main.nim"):
    result.stagedMain = readFile(stagedDir / "main.nim")
  if subFiles.len > 0 and fileExists(stagedDir / subFiles[0].relPath):
    result.stagedSub = readFile(stagedDir / subFiles[0].relPath)
  let snapPath = projDir / ".pgx_build" / ("schema_" & version & ".json")
  if fileExists(snapPath):
    result.schemaJson = readFile(snapPath)
  let migDir = projDir / "migrations"
  if dirExists(migDir):
    for kind, p in walkDir(migDir):
      if kind == pcFile and "--" & version & ".sql" in p and p.count("--") == 2:
        result.migSql = readFile(p)

  if existingBuildDir.len == 0 and dirExists(tmpRoot):
    removeDir(tmpRoot)

suite "Custom Aggregates ext_meta SchemaSnapshot":
  test "AggregateSchema round-trips JSON and legacy snapshots default to empty":
    let legacyJson = parseJson("""{
      "version": "0.1.0",
      "enums": [],
      "composites": [],
      "baseTypes": [],
      "routines": []
    }""")
    let legacy = jsonToSnapshot(legacyJson)
    check legacy.aggregates.len == 0

    let snap = SchemaSnapshot(
      version: "0.2.0",
      aggregates: @[
        AggregateSchema(
          sigKey: "running_avg(float8)",
          ddl: "CREATE AGGREGATE running_avg(float8) (\n  SFUNC = __pgx_agg_running_avg_00000001_sfunc,\n  STYPE = internal\n);"
        )
      ]
    )
    let rt = jsonToSnapshot(snapshotToJson(snap))
    check rt.aggregates.len == 1
    check rt.aggregates[0].sigKey == "running_avg(float8)"
    check "CREATE AGGREGATE running_avg(float8)" in rt.aggregates[0].ddl

  test "diffSnapshotsAndBuildMigration emits DROP/CREATE AGGREGATE between routines and post SQL":
    let prev = SchemaSnapshot(
      version: "0.1.0",
      aggregates: @[
        AggregateSchema(
          sigKey: "keep_agg(int8)",
          ddl: "CREATE AGGREGATE keep_agg(int8) (SFUNC = s1, STYPE = int8);"
        ),
        AggregateSchema(
          sigKey: "mod_agg(float8)",
          ddl: "CREATE AGGREGATE mod_agg(float8) (SFUNC = s_old, STYPE = internal, FINALFUNC = f_old);"
        ),
        AggregateSchema(
          sigKey: "old_agg(*)",
          ddl: "CREATE AGGREGATE old_agg(*) (SFUNC = s_drop, STYPE = int8);"
        )
      ]
    )
    let cur = SchemaSnapshot(
      version: "0.2.0",
      routines: @[
        RoutineSchema(sigKey: "helper_fn()", ddl: "CREATE OR REPLACE FUNCTION helper_fn() returns int4 as 'ext', 'sym' language c;")
      ],
      aggregates: @[
        AggregateSchema(
          sigKey: "keep_agg(int8)",
          ddl: "CREATE AGGREGATE keep_agg(int8) (SFUNC = s1, STYPE = int8);"
        ),
        AggregateSchema(
          sigKey: "mod_agg(float8)",
          ddl: "CREATE AGGREGATE mod_agg(float8) (SFUNC = s_new, STYPE = internal, FINALFUNC = f_new, PARALLEL = SAFE);"
        ),
        AggregateSchema(
          sigKey: "new_agg(text)",
          ddl: "CREATE AGGREGATE new_agg(text) (SFUNC = s_add, STYPE = text);"
        )
      ],
      customSql: @[
        CustomSqlSchema(id: "post_view", phase: "post", ddl: "CREATE VIEW v AS SELECT 1;")
      ]
    )

    let mig = diffSnapshotsAndBuildMigration(prev, cur)
    let fnPos = mig.find("CREATE OR REPLACE FUNCTION helper_fn()")
    let dropModPos = mig.find("DROP AGGREGATE IF EXISTS mod_agg(float8);")
    let createModPos = mig.find("CREATE AGGREGATE mod_agg(float8)")
    let createNewPos = mig.find("CREATE AGGREGATE new_agg(text)")
    let dropOldPos = mig.find("DROP AGGREGATE IF EXISTS old_agg(*);")
    let postPos = mig.find("CREATE VIEW v AS SELECT 1;")

    check "keep_agg" notin mig
    check fnPos >= 0
    check dropModPos > fnPos
    check createModPos > dropModPos
    check createNewPos > fnPos
    check dropOldPos > fnPos
    check postPos > createModPos
    check postPos > createNewPos
    check postPos > dropOldPos

suite "Custom Aggregates Pass 1 DDL & AST generation":
  test "Object parallel-safe aggregate emits support funcs, CREATE AGGREGATE, attestation, and pgxBindAggregate":
    let mainCode = """
import pgxcrown
import std/options

pgxSql("post_use", "CREATE VIEW v_avg AS SELECT running_avg(1.0::float8);", phase = "post")

type RunningAvg* {.pgxAggregate(
  parallelSafe = true,
  sspace = 1024,
  finalfuncModify = "read_only"
).} = object
  sum: float64
  count: int64

proc step*(s: var RunningAvg, v: Option[float64]) =
  if v.isSome:
    s.sum += v.get
    s.count += 1

proc finalize*(s: RunningAvg): float64 =
  s.sum / s.count.float64

proc combine*(dst: var RunningAvg, src: RunningAvg) =
  dst.sum += src.sum
  dst.count += src.count

proc serialize*(s: RunningAvg): seq[byte] = @[]
proc deserialize*(buf: seq[byte], dst: var RunningAvg) = discard
proc init*(T: typedesc[RunningAvg]): RunningAvg = RunningAvg()

# Unrelated exported proc named step must stay a regular SQL function!
proc step*(x: int64): int64 {.immutable.} =
  x + 1

proc takesInternal*(p: internal): Internal =
  p
"""
    let r = runPass1("agg_obj_parallel", mainCode)
    check r.exitCode == 0
    if r.exitCode != 0:
      echo r.output

    # CREATE TYPE suppressed for RunningAvg
    check "CREATE TYPE \"RunningAvg\"" notin r.sql

    # Ordering: support functions -> CREATE AGGREGATE -> post custom SQL
    let sfuncPos = r.sql.find("_sfunc(")
    let aggPos = r.sql.find("CREATE AGGREGATE running_avg(float8)")
    let postPos = r.sql.find("CREATE VIEW v_avg")
    check sfuncPos >= 0
    check aggPos > sfuncPos
    check postPos > aggPos

    # Support function clauses
    check "RETURNS internal AS" in r.sql
    check "CALLED ON NULL INPUT" in r.sql
    check "RETURNS bytea AS" in r.sql
    check "(bytea, internal) RETURNS internal AS" in r.sql
    check "PARALLEL SAFE STRICT" in r.sql

    # Aggregate DDL clauses
    check "STYPE = internal" in r.sql
    check "FINALFUNC = __pgx_agg_running_avg_" in r.sql
    check "FINALFUNC_MODIFY = READ_ONLY" in r.sql
    check "COMBINEFUNC = __pgx_agg_running_avg_" in r.sql
    check "SERIALFUNC = __pgx_agg_running_avg_" in r.sql
    check "DESERIALFUNC = __pgx_agg_running_avg_" in r.sql
    check "SSPACE = 1024" in r.sql
    check "PARALLEL = SAFE" in r.sql

    # Hook procs NOT emitted as standalone SQL functions; unrelated step(int8) IS emitted
    check "CREATE OR REPLACE FUNCTION finalize(" notin r.sql
    check "CREATE OR REPLACE FUNCTION combine(" notin r.sql
    check "CREATE OR REPLACE FUNCTION serialize(" notin r.sql
    check "CREATE OR REPLACE FUNCTION deserialize(" notin r.sql
    check "CREATE OR REPLACE FUNCTION init(" notin r.sql
    check "CREATE OR REPLACE FUNCTION step(int8)" in r.sql
    check "CREATE OR REPLACE FUNCTION takesInternal(internal) returns internal" in r.sql
    # RunningAvg has no onEmpty -> finalfunc is STRICT
    check "_final(internal) RETURNS float8 AS" in r.sql
    for blk in r.sql.split("CREATE OR REPLACE FUNCTION "):
      if "_final(internal)" in blk:
        check "LANGUAGE C IMMUTABLE PARALLEL SAFE STRICT;" in blk

    # Attestations include all 5 support symbols and all are <= 63 bytes
    let atts = parseJson(r.functionsJson)
    var aggAttCount = 0
    for item in atts:
      let sym = item["cSymbol"].getStr()
      if sym.startsWith("__pgx_agg_running_avg_"):
        inc aggAttCount
        check sym.len <= 63
        check item["lang"].getStr() == "c"
        check item["volatility"].getStr() == "i"
    check aggAttCount == 5

    # Pass 4 rewritten main.nim emits pgxBindAggregate and PG_FUNCTION_INFO_V1, and does NOT wrap hooks
    let normMain = r.stagedMain.splitWhitespace().join(" ")
    check "pgxBindAggregate(RunningAvg," in normMain
    check "false, false, \"read_only\", @[\"Option[float64]\"]" in normMain
    check "PG_FUNCTION_INFO_V1(__pgx_agg_running_avg_" in r.stagedMain
    check "pgxWithSym" notin r.stagedMain or r.stagedMain.find("proc step*(s: var RunningAvg") < r.stagedMain.find("pgxWithSym")

    # Schema snapshot contains aggregate
    let snap = jsonToSnapshot(parseJson(r.schemaJson))
    check snap.aggregates.len == 1
    check snap.aggregates[0].sigKey == "running_avg(float8)"

  test "Distinct scalar aggregates: all pragma forms, INITCOND escaping, onEmpty, and PascalCase->snake_case":
    let mainCode = """
import pgxcrown

type MySum* {.pgxAggregate.} = distinct int64
proc step*(s: var MySum, v: int64) = discard

type TopK* {.pgxAggregate: "custom_top_k".} = distinct string
proc step*(s: var TopK, v: string) = discard

type LabelAgg* {.pgxAggregate(
  name = "label_agg",
  parallelRestricted = true,
  initcond = "it's"
).} = distinct string
proc step*(s: var LabelAgg, v: string) = discard
proc finalize*(s: LabelAgg): string = string(s)
proc onEmpty*(T: typedesc[LabelAgg]): string = "empty"

type ZeroCount* {.pgxAggregate(initcond = "0").} = distinct int64
proc step*(s: var ZeroCount) = discard
"""
    let r = runPass1("agg_distinct_forms", mainCode)
    check r.exitCode == 0
    if r.exitCode != 0:
      echo r.output

    check "CREATE TYPE \"MySum\"" notin r.sql
    check "CREATE TYPE \"TopK\"" notin r.sql
    check "CREATE TYPE \"LabelAgg\"" notin r.sql
    check "CREATE TYPE \"ZeroCount\"" notin r.sql

    check "CREATE AGGREGATE my_sum(int8)" in r.sql
    check "CREATE AGGREGATE custom_top_k(Text)" in r.sql
    check "CREATE AGGREGATE label_agg(Text)" in r.sql
    check "CREATE AGGREGATE zero_count(*)" in r.sql
    check "INITCOND = 'it''s'" in r.sql
    check "PARALLEL = RESTRICTED" in r.sql
    check "INITCOND = '0'" in r.sql

    # MySum has no finalize -> no FINALFUNC emitted
    let mySumAggBlock = r.sql.split("CREATE AGGREGATE my_sum(int8)")[1].split(");")[0]
    check "__pgx_agg_my_sum_" in mySumAggBlock
    check "FINALFUNC" notin mySumAggBlock
    check "CREATE OR REPLACE FUNCTION __pgx_agg_my_sum_" in r.sql
    check "CREATE OR REPLACE FUNCTION __pgx_agg_label_agg_" in r.sql
    # LabelAgg has onEmpty -> finalfunc is CALLED ON NULL INPUT
    for blk in r.sql.split("CREATE OR REPLACE FUNCTION "):
      if "__pgx_agg_label_agg_" in blk and "_final(" in blk:
        check "LANGUAGE C IMMUTABLE PARALLEL RESTRICTED CALLED ON NULL INPUT;" in blk
    check "CREATE OR REPLACE FUNCTION onEmpty(" notin r.sql
    let normMain = r.stagedMain.splitWhitespace().join(" ")
    check "pgxBindAggregate(LabelAgg," in normMain
    check "true, true, \"\", @[\"string\"]" in normMain

  test "Overloading: multiple step overloads + shared aggSqlName + >63-byte symbol truncation":
    let mainCode = """
import pgxcrown

type VeryLongCustomAggregateNameForTruncationCheckAlphaBetaGamma* {.pgxAggregate(initcond = "0").} = distinct int64
proc step*(s: var VeryLongCustomAggregateNameForTruncationCheckAlphaBetaGamma, v: int64) = discard
proc step*(s: var VeryLongCustomAggregateNameForTruncationCheckAlphaBetaGamma, v: int32) = discard

type SharedFloat* {.pgxAggregate(name = "very_long_custom_aggregate_name_for_truncation_check_alpha_beta_gamma", initcond = "0").} = distinct float64
proc step*(s: var SharedFloat, v: float64) = discard
"""
    let r = runPass1("agg_overload_len", mainCode)
    check r.exitCode == 0
    if r.exitCode != 0:
      echo r.output

    check "very_long_custom_aggregate_name_for_truncation_check_alpha_beta_gamma(int8)" in r.sql
    check "very_long_custom_aggregate_name_for_truncation_check_alpha_beta_gamma(int4)" in r.sql
    check "very_long_custom_aggregate_name_for_truncation_check_alpha_beta_gamma(float8)" in r.sql

    let atts = parseJson(r.functionsJson)
    check atts.len == 3
    var seenSyms: seq[string] = @[]
    for item in atts:
      let sym = item["cSymbol"].getStr()
      check sym.len <= 63
      check sym notin seenSyms
      seenSyms.add(sym)

  test "Multi-module aggregate places pgxBindAggregate and PG_FUNCTION_INFO_V1 in declaring module":
    let subCode = """
import pgxcrown

type SubAvg* {.pgxAggregate.} = object
  total: float64
  n: int64
"""
    let mainCode = """
import pgxcrown
import agg_state

proc step*(s: var SubAvg, x: float64) = discard
proc finalize*(s: SubAvg): float64 = s.total
"""
    let r = runPass1("agg_multimod", mainCode, subFiles = @[("agg_state.nim", subCode)])
    check r.exitCode == 0
    if r.exitCode != 0:
      echo r.output

    check "CREATE AGGREGATE sub_avg(float8)" in r.sql
    check "pgxBindAggregate(SubAvg," in r.stagedSub
    check "PG_FUNCTION_INFO_V1(__pgx_agg_sub_avg_" in r.stagedSub
    check "pgxBindAggregate(SubAvg," notin r.stagedMain

  test "Incremental Pass 1 version bump emits DROP/CREATE AGGREGATE migration":
    let sharedTmp = getTempDir() / ("pgx_agg_mig_" & $getCurrentProcessId())
    if dirExists(sharedTmp): removeDir(sharedTmp)
    try:
      let v1 = """
import pgxcrown

type RunningSum* {.pgxAggregate(initcond = "0").} = distinct int64
proc step*(s: var RunningSum, x: int64) = discard
"""
      let r1 = runPass1("agg_mig", v1, version = "0.1.0", existingBuildDir = sharedTmp)
      check r1.exitCode == 0

      let v2 = """
import pgxcrown

type RunningSum* {.pgxAggregate(initcond = "1", parallelSafe = true).} = distinct int64
proc step*(s: var RunningSum, x: int64) = discard
proc combine*(a: var RunningSum, b: RunningSum) = discard
"""
      let r2 = runPass1("agg_mig", v2, version = "0.2.0", existingBuildDir = sharedTmp)
      check r2.exitCode == 0
      check "DROP AGGREGATE IF EXISTS running_sum(int8);" in r2.migSql
      check "CREATE AGGREGATE running_sum(int8)" in r2.migSql
      check "INITCOND = '1'" in r2.migSql
      check "PARALLEL = SAFE" in r2.migSql
    finally:
      if dirExists(sharedTmp): removeDir(sharedTmp)

suite "Custom Aggregates Pass 1 validation errors":
  test "Fails when step proc is missing":
    let code = """
import pgxcrown
type MissingStep* {.pgxAggregate.} = distinct int64
"""
    let r = runPass1("err_no_step", code)
    check r.exitCode != 0
    check "must define a step proc" in r.output

  test "Fails when object aggregate is missing finalize":
    let code = """
import pgxcrown
type NoFin* {.pgxAggregate.} = object
  c: int64
proc step*(s: var NoFin, x: int64) = discard
"""
    let r = runPass1("err_obj_no_fin", code)
    check r.exitCode != 0
    check "must define a finalize proc" in r.output

  test "Fails when object aggregate specifies initcond":
    let code = """
import pgxcrown
type BadInit* {.pgxAggregate(initcond = "0").} = object
  c: int64
proc step*(s: var BadInit, x: int64) = discard
proc finalize*(s: BadInit): int64 = s.c
"""
    let r = runPass1("err_obj_initcond", code)
    check r.exitCode != 0
    check "cannot specify initcond" in r.output

  test "Fails when parallelSafe aggregate is missing combine":
    let code = """
import pgxcrown
type NoComb* {.pgxAggregate(parallelSafe = true).} = distinct int64
proc step*(s: var NoComb, x: int64) = discard
"""
    let r = runPass1("err_par_no_comb", code)
    check r.exitCode != 0
    check "must define a combine proc" in r.output

  test "Fails when aggregate signature collides with another aggregate overload":
    let code = """
import pgxcrown
type AggA* {.pgxAggregate(name = "dup_agg").} = distinct int64
proc step*(s: var AggA, x: int64) = discard
type AggB* {.pgxAggregate(name = "dup_agg").} = distinct int64
proc step*(s: var AggB, x: int64) = discard
"""
    let r = runPass1("err_agg_dup", code)
    check r.exitCode != 0
    check "Aggregate overload signature collision" in r.output

  test "Fails when aggregate signature collides with SQL function in pg_proc namespace":
    let code = """
import pgxcrown
proc my_agg*(x: int64): int64 = x
type MyAgg* {.pgxAggregate.} = distinct int64
proc step*(s: var MyAgg, x: int64) = discard
"""
    let r = runPass1("err_agg_vs_fn", code)
    check r.exitCode != 0
    check "collides with SQL function" in r.output

  test "Fails on unsupported type kind (enum)":
    let code = """
import pgxcrown
type BadEnum* {.pgxAggregate.} = enum
  beA, beB
"""
    let r = runPass1("err_bad_enum", code)
    check r.exitCode != 0
    check "only supported on object or distinct scalar types" in r.output

  test "Fails when both parallelSafe and parallelRestricted are true":
    let code = """
import pgxcrown
type BadPar* {.pgxAggregate(parallelSafe = true, parallelRestricted = true).} = distinct int64
proc step*(s: var BadPar, x: int64) = discard
"""
    let r = runPass1("err_both_par", code)
    check r.exitCode != 0
    check "both parallelSafe and parallelRestricted" in r.output

  test "Fails when finalfuncModify is invalid or has no finalize":
    let badVal = """
import pgxcrown
type BadMod* {.pgxAggregate(finalfuncModify = "bogus").} = distinct int64
proc step*(s: var BadMod, x: int64) = discard
"""
    let r1 = runPass1("err_bad_mod", badVal)
    check r1.exitCode != 0
    check "Invalid finalfuncModify" in r1.output

    let noFinMod = """
import pgxcrown
type NoFinMod* {.pgxAggregate(finalfuncModify = "read_only").} = distinct int64
proc step*(s: var NoFinMod, x: int64) = discard
"""
    let r2 = runPass1("err_nofin_mod", noFinMod)
    check r2.exitCode != 0
    check "finalfuncModify without a finalize proc" in r2.output

if dirExists(sharedCacheDir):
  removeDir(sharedCacheDir)
