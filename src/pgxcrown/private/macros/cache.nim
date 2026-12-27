## Layer 1 — Compile-Time Cache & Type/Routine Registry for **Pgxcrown** Macros.
##
## **Internal module — never exported by `src/pgxcrown.nim`.**
##
## Centralizes all active `std/macrocache` tables and the monotonic wrapper
## index counter (`fnIdx`) shared across the macro pipeline:
## - `pgxFunctions`, `pgxOverloadedNames`: scalar routine & overload tracking.
## - `pgxScalarNames`, `pgxSrfNames`: distinguishes `SETOF`/SRF-only routines
##   so `DirectFunctionCall` calls to SRF routines are rejected at compile time.
## - `pgxEnums`, `pgxDistinct`: custom PostgreSQL enum and distinct type maps.
##
## Dead legacy tables from earlier versions (`pgxVarDecl`, `anonTuplConstr`,
## `currentPGXCustomType`, `pgxTupleConstr`, `pgxObjectTy`, `cacheIteration`)
## have been intentionally removed.

import std/[macros, strutils, macrocache]
export macrocache.contains, macrocache.hasKey, macrocache.`[]`, macrocache.value, macrocache.inc

const
  pgxFunctions* = CacheTable"pgxfn"
  pgxOverloadedNames* = CacheTable"pgxoverloaded"
  pgxScalarNames* = CacheTable"pgxscalar"
  pgxSrfNames* = CacheTable"pgxsrf"
  pgxEnums* = CacheTable"pgxenum"
  pgxDistinct* = CacheTable"pgxDistinct"
  pgxFnIdx* = CacheCounter"pgxfnidx"

proc cachePutIfAbsent(tbl: CacheTable, key: string, val: NimNode) {.compileTime.} =
  ## Inserts `key -> val` into `tbl` only when `key` is not already registered.
  if key notin tbl:
    tbl[key] = val

proc stripStars*(s: string): string {.compileTime.} =
  ## Strips leading/trailing export markers (`*`) and surrounding whitespace
  ## from a Nim identifier or type representation.
  s.strip(chars = {'*'}).strip()

proc cleanMacroTypeName*(node: NimNode): string {.compileTime.} =
  ## Extracts the unqualified, pragma-free, export-marker-free type name from
  ## a `nnkTypeDef` name node.
  if node.kind == nnkPragmaExpr and node.len >= 1:
    return cleanMacroTypeName(node[0])
  stripStars(node.repr)

template currentFnIdx*(): int =
  ## Returns the monotonic compile-time index assigned to the wrapper currently
  ## being generated (used to keep internal helper/type names unique).
  ## Backed by `CacheCounter` and exposed as a `template` to avoid Nim 2.4.0
  ## premature constant-folding inside macro bodies.
  pgxFnIdx.value

template advanceFnIdx*() =
  ## Increments the monotonic compile-time wrapper index after emitting a routine.
  pgxFnIdx.inc

# NOTE: The four `CacheTable` query helpers below are intentionally `template`s
# (not `{.compileTime.}` `proc`s) so Nim 2.4.0 does not prematurely
# constant-fold calls with literal string arguments inside a `macro` body
# before earlier `register*` mutations execute in the VM.

template isEnumType*(name: string): bool =
  ## Returns `true` when `name` was registered as a PostgreSQL enum via `{.pgx.}`.
  name in pgxEnums

template isDistinctType*(name: string): bool =
  ## Returns `true` when `name` was registered as a PostgreSQL distinct type via `{.pgx.}`.
  name in pgxDistinct

template distinctBaseTypeStr*(name: string): string =
  ## Returns the stripped base type name for a registered distinct type `name`.
  stripStars(pgxDistinct[name].repr)

template isSrfOnlyName*(name: string): bool =
  ## Returns `true` when `name` is known exclusively as a `SETOF`/SRF routine
  ## (and has no scalar overload with the same name).
  name in pgxSrfNames and name notin pgxScalarNames

proc registerEnum*(obj: NimNode) {.compileTime.} =
  ## Registers an `nnkTypeDef` defining an enum type under both its raw and
  ## cleaned names so macro lookups handle exported and pragma-annotated enums.
  let rawName = obj[0][0].repr
  pgxEnums.cachePutIfAbsent(rawName, obj)
  pgxEnums.cachePutIfAbsent(cleanMacroTypeName(obj[0]), obj)

proc registerDistinct*(obj: NimNode) {.compileTime.} =
  ## Registers an `nnkTypeDef` defining a `distinct` type mapped to its base type node.
  let cleanName = cleanMacroTypeName(obj[0])
  pgxDistinct.cachePutIfAbsent(cleanName, obj[2][0])

proc registerRoutine*(
  fn: NimNode,
  fnBaseName: string,
  cSym: string,
  isSrf: bool,
  isOverloadedHint: bool
) {.compileTime.} =
  ## Records a wrapped routine in the SRF, scalar, and overload cache tables.
  ## Preserves the exact overload detection rule used by `pgx` / `pgxOverloadSym`.
  let isOverloadedSym = isOverloadedHint or (fn.kind != nnkIteratorDef and fnBaseName in pgxFunctions)
  if isSrf:
    pgxSrfNames.cachePutIfAbsent(fnBaseName, ident(fnBaseName))
  else:
    pgxScalarNames.cachePutIfAbsent(fnBaseName, ident(fnBaseName))
    if isOverloadedSym:
      pgxOverloadedNames.cachePutIfAbsent(fnBaseName, ident(fnBaseName))
      pgxFunctions.cachePutIfAbsent(cSym, fn.params)
    else:
      pgxFunctions.cachePutIfAbsent(fnBaseName, fn.params)
