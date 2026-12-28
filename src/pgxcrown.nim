import std/[options, json]
import pgxcrown/runtime/compiler
import pgxcrown/pragmas
import pgxcrown/datatypes/datum
import pgxcrown/datatypes/codec
import pgxcrown/datatypes/heaptuples
import pgxcrown/datatypes/vector
import pgxcrown/datatypes/arrays
import pgxcrown/datatypes/jsonb
import pgxcrown/datatypes/strings
import pgxcrown/datatypes/bytea
import pgxcrown/datatypes/uuid
import pgxcrown/datatypes/temporal
import pgxcrown/datatypes/numeric
from pgxcrown/datatypes/converters import toString, optPgTextToOptString, toSeq, optPgVectorToOptSeq
import pgxcrown/pgxmacros
import pgxcrown/reports/reports
import pgxcrown/runtime/query_builder
import pgxcrown/runtime/spi
import pgxcrown/runtime/bgworker
import pgxcrown/runtime/native_functions
import pgxcrown/runtime/allocator
import pgxcrown/runtime/memcontext
import pgxcrown/runtime/lwlock
import pgxcrown/runtime/shmem
import pgxcrown/runtime/shm_mq
import pgxcrown/runtime/xact
import pgxcrown/runtime/integrity
import pgxcrown/runtime/integrity_runtime
import pgxcrown/runtime/guc
import pgxcrown/runtime/aggregates
import pgxcrown/runtime/pgfunc
import pgxcrown/hooks/registry
import pgxcrown/plugin_api

const pgTargetVersion* {.intdefine.}: int = 0

template PGX_SUBMODULE_HEADERS*() =
  const DLL* = "PGDLLEXPORT $# $#$#"
  const V1_DEF* = "PGDLLEXPORT $# $#(PG_FUNCTION_ARGS)"
  {.pragma: pgdllexport, codegenDecl: DLL, exportc.}
  {.pragma: pgv1 , codegenDecl: V1_DEF, exportc, dynlib.}
  {.pragma: pgv1_plnim , codegenDecl: "PGDLLEXPORT $# $#$#", exportc, dynlib.}
  {.emit: """/*INCLUDESECTION*/
#include "postgres.h"
#include "fmgr.h"
#include "funcapi.h"
""".}

template PG_MODULE_MAGIC*() =
  PGX_SUBMODULE_HEADERS()
  {.emit: """PG_MODULE_MAGIC;""".}


template PG_FUNCTION_INFO_V1*(funcname: typed) =
  {.emit: ["""PG_FUNCTION_INFO_V1(""", funcname.astToStr, """);"""] .}


template ActivateHooks*() =
  {.pragma: user_hook, codegenDecl: "static $1 $2", exportc.}
  {.pragma: original_hook, codegenDecl: "$1 $2", exportc, nodecl.}
  {.pragma: pginitexport, codegenDecl: "PGDLLEXPORT $# _PG_init(void)", exportc.}

  {.emit: """/*INCLUDESECTION*/
    #include "postgres.h"
    #include "fmgr.h"
#if defined(__GNUC__) || defined(__clang__)
    __attribute__((weak)) int pgx_force_libc_alloc = 0;
    __attribute__((constructor(101))) static void pgx_hook_pre_nim_init(void) {
      pgx_force_libc_alloc++;
    }
    static void pgx_hook_post_nim_init(void) {
      if (pgx_force_libc_alloc > 0) {
        pgx_force_libc_alloc--;
      }
    }
#else
    static void pgx_hook_post_nim_init(void) {}
#endif
  """.}
  proc pgxHookPostNimInit() {.importc: "pgx_hook_post_nim_init", nodecl.}
  pgxHookPostNimInit()

proc toParam*(v: PgText): QueryParam {.inline.} = toQueryParamEx(v)
proc toColumnExpr*(v: PgText): ColumnExpr {.inline.} =
  ColumnExpr(expr: quoteLiteral(toOwned(v)), alias: "")
converter toQueryParam*(v: PgText): QueryParam = toParam(v)
proc desc*(d: Datum): string {.error: "Raw PostgreSQL Datum cannot be used with .desc; pass a ColumnRef, SqlIdent, or column name string.".}
proc asc*(d: Datum): string {.error: "Raw PostgreSQL Datum cannot be used with .asc; pass a ColumnRef, SqlIdent, or column name string.".}
when (NimMajor, NimMinor) >= (2, 2):
  {.push warning[InvalidCmpOp]: off.}
proc `==`*(c: ColumnRef, val: PgText): SqlExpr {.inline.} = c == toParam(val)
proc `!=`*(c: ColumnRef, val: PgText): SqlExpr {.inline.} = c != toParam(val)
proc `==`*(c: ColumnExpr, val: PgText): SqlExpr {.inline.} = c == toParam(val)
proc `!=`*(c: ColumnExpr, val: PgText): SqlExpr {.inline.} = c != toParam(val)
when (NimMajor, NimMinor) >= (2, 2):
  {.pop.}
proc Set*(step: UpdateStep or UpdateSetStep, col: ColumnRef, val: PgText): UpdateSetStep {.inline.} =
  Set(step, col, toParam(val))
proc toParam*[T](v: PgVector[T]): QueryParam {.inline.} = toQueryParamEx(v)
converter toQueryParam*[T](v: PgVector[T]): QueryParam = toParam(v)
proc toParam*(v: PgBytea): QueryParam {.inline.} = toQueryParamEx(v)
converter toQueryParam*(v: PgBytea): QueryParam = toParam(v)
proc toParam*(v: PgUuid): QueryParam {.inline.} = toQueryParamEx(v)
converter toQueryParam*(v: PgUuid): QueryParam = toParam(v)
proc toParam*(v: PgDate): QueryParam {.inline.} = toQueryParamEx(v)
converter toQueryParam*(v: PgDate): QueryParam = toParam(v)
proc toParam*(v: PgTimestamp): QueryParam {.inline.} = toQueryParamEx(v)
converter toQueryParam*(v: PgTimestamp): QueryParam = toParam(v)
proc toParam*(v: PgTimestampTz): QueryParam {.inline.} = toQueryParamEx(v)
converter toQueryParam*(v: PgTimestampTz): QueryParam = toParam(v)
proc toParam*(v: PgInterval): QueryParam {.inline.} = toQueryParamEx(v)
converter toQueryParam*(v: PgInterval): QueryParam = toParam(v)
proc toParam*(v: PgNumeric): QueryParam {.inline.} = toQueryParamEx(v)
converter toQueryParam*(v: PgNumeric): QueryParam = toParam(v)


export options, json
export compiler
export pragmas
export datum
export codec
export toString, optPgTextToOptString, toSeq, optPgVectorToOptSeq
export pgx, pgxWithSym, pgxOverloadSym, pgxBindAggregate
export reports
export heaptuples
export vector
export arrays
export jsonb
export bytea
export uuid
export temporal
export numeric
export query_builder
export spi
export strings
export bgworker
export native_functions
export allocator
export memcontext
export lwlock
export shmem
export shm_mq
export xact
export integrity
export integrity_runtime
export guc
export aggregates
export PgVolatility, PgRegClass, PgFunc0, PgFunc1, PgFunc2, PgFunc3,
  call, callOpt, oid, name, volatility, isStrict, isValid, `$`, `==`,
  pgxSqlType, pgxOid, pgxArrayOid, pgxElemMeta, pgxFromDatum, pgxToDatum
export registry
export plugin_api

