## Declarative pragmas for **Pgxcrown** PostgreSQL extensions.
##
## Every pragma in this module serves one of three roles:
##
## 1. **Compile-time safety**: enforces Nim effect constraints (`noSideEffect`,
##    `forbids: [IOEffect, TimeEffect, DbReadEffect, DbWriteEffect]`) so SQL
##    volatility guarantees are checked before C compilation.
## 2. **PostgreSQL DDL generation**: tells Pass 1 (`pgx.nim`) what SQL clauses
##    to emit (`IMMUTABLE`, `STABLE`, `VOLATILE`, `PARALLEL SAFE`,
##    `SECURITY DEFINER`, `LEAKPROOF`, `SET search_path`, `CREATE TYPE`, etc.).
## 3. **Extension lifecycle & visibility**: marks custom base-type callbacks,
##    background worker entrypoints, initialization hooks, shared-memory types,
##    and internal helpers omitted from the SQL surface.
##
## Pragmas are re-exported by `import pgxcrown`.

import std/macros

type
  DbReadEffect* = object of RootEffect
    ## Compile-time effect tag marking PostgreSQL database reads (SPI queries).
  DbWriteEffect* = object of RootEffect
    ## Compile-time effect tag marking PostgreSQL database writes (SPI DML/DDL).

# -----------------------------------------------------------------------------
# Effect & SQL Volatility / Parallelism Pragmas
# -----------------------------------------------------------------------------

template trusted*() {.pragma: [raises: [ValueError], forbids: [IOEffect, TimeEffect], tags: []].}
  ## Base effect contract shared by all SQL-exported volatility pragmas.
  ##
  ## Allows raising `ValueError` (mapped to SQL `ERROR` by the Panic Shield)
  ## while forbidding host `IOEffect` and `TimeEffect` side effects.

template immutable*() {.pragma: [noSideEffect, trusted, forbids: [DbReadEffect, DbWriteEffect]].}
  ## Marks a routine as PostgreSQL `IMMUTABLE` (pure function of its arguments).
  ##
  ## Nim effect contract: `noSideEffect`, `trusted`, and forbids both
  ## `DbReadEffect` and `DbWriteEffect`.

template stable*() {.pragma: [trusted, forbids: [DbWriteEffect]].}
  ## Marks a routine as PostgreSQL `STABLE` (may read database state via SPI,
  ## must not modify the database).
  ##
  ## Nim effect contract: `trusted`, forbids `DbWriteEffect`.

template volatile*() {.pragma: [trusted].}
  ## Marks a routine as PostgreSQL `VOLATILE` (default PostgreSQL volatility;
  ## allowed to perform database reads and writes via SPI).

template parallelSafe*() {.pragma: [trusted].}
  ## Emits PostgreSQL `PARALLEL SAFE`, indicating the routine can run freely
  ## inside parallel query workers.

template parallelRestricted*() {.pragma: [trusted].}
  ## Emits PostgreSQL `PARALLEL RESTRICTED`, indicating the routine must run
  ## in the parallel leader process only.

template calledOnNullInput*() {.pragma.}
  ## Emits PostgreSQL `CALLED ON NULL INPUT` instead of `STRICT`.
  ##
  ## Use when a function accepts SQL `NULL` arguments and handles them
  ## explicitly (for example via `Option[T]` or default parameter values).

# -----------------------------------------------------------------------------
# Declarative Custom Base Type Pragmas
# -----------------------------------------------------------------------------

template pgxType*(baseType: typed) {.pragma.}
  ## Declares a `distinct` scalar Nim type as a custom PostgreSQL base type
  ## (`CREATE TYPE ... (LIKE = <baseType>, ...)`).
  ##
  ## Example: `type Iban* {.pgxType: string.} = distinct string`

template pgxInput*() {.pragma.}
  ## Marks a proc as the PostgreSQL `INPUT` callback for a `{.pgxType.}` base
  ## type (inferred from the proc's return type).

template pgxInput*(customType: typed) {.pragma.}
  ## Marks a proc as the PostgreSQL `INPUT` callback for the explicit
  ## `customType`.

template pgxOutput*() {.pragma.}
  ## Marks a proc as the PostgreSQL `OUTPUT` callback for a `{.pgxType.}` base
  ## type (inferred from the proc's parameter type).

template pgxOutput*(customType: typed) {.pragma.}
  ## Marks a proc as the PostgreSQL `OUTPUT` callback for the explicit
  ## `customType`.

template pgxReceive*() {.pragma.}
  ## Marks a proc as the PostgreSQL binary `RECEIVE` callback for a
  ## `{.pgxType.}` base type (inferred from its return type).

template pgxReceive*(customType: typed) {.pragma.}
  ## Marks a proc as the PostgreSQL binary `RECEIVE` callback for the explicit
  ## `customType`.

template pgxSend*() {.pragma.}
  ## Marks a proc as the PostgreSQL binary `SEND` callback for a `{.pgxType.}`
  ## base type (inferred from its parameter type).

template pgxSend*(customType: typed) {.pragma.}
  ## Marks a proc as the PostgreSQL binary `SEND` callback for the explicit
  ## `customType`.

# -----------------------------------------------------------------------------
# Declarative Custom Aggregate Pragma
# -----------------------------------------------------------------------------

template pgxAggregate*(
  name: string = "",
  parallelSafe: bool = false,
  parallelRestricted: bool = false,
  initcond: string = "",
  sspace: int32 = 0,
  finalfuncModify: string = ""
) {.pragma.}
  ## Declares a Nim `object` or `distinct` scalar type as a custom PostgreSQL
  ## aggregate (`CREATE AGGREGATE`).
  ##
  ## Supports `{.pgxAggregate.}`, `{.pgxAggregate: "agg_name".}`, and named
  ## arguments such as `{.pgxAggregate(name = "agg_name", parallelSafe = true, initcond = "0").}`.

# -----------------------------------------------------------------------------
# Function Security & Extension Metadata Pragmas
# -----------------------------------------------------------------------------

template securityDefiner*() {.pragma.}
  ## Emits PostgreSQL `SECURITY DEFINER`, executing the routine with the
  ## privileges of its owner rather than the calling role.

template securityInvoker*() {.pragma.}
  ## Emits PostgreSQL `SECURITY INVOKER` (PostgreSQL default behavior).

template leakproof*() {.pragma.}
  ## Emits PostgreSQL `LEAKPROOF`, promising the routine reveals no information
  ## about its arguments other than via its return value.

template searchPath*(path: string) {.pragma.}
  ## Emits PostgreSQL `SET search_path = <path>` on the generated routine DDL.
  ##
  ## Strongly recommended alongside `{.securityDefiner.}` to prevent
  ## `search_path` hijacking.

macro pgxExtension*(args: varargs[untyped]): untyped =
  ## Declares extension-level metadata (`version`, `comment`, `relocatable`,
  ## `trusted`, `schema`, `requires`) parsed at Pass 1 to render `<ext>.control`.
  ##
  ## Produces no runtime code.
  newStmtList()

# -----------------------------------------------------------------------------
# Lifecycle, Background Worker & Visibility Pragmas
# -----------------------------------------------------------------------------

template pgxWorker*() {.pragma.}
  ## Marks a zero-argument proc as a PostgreSQL Background Worker entrypoint
  ## and generates its C `PGDLLEXPORT` symbol.

template pgxWorker*(name: string) {.pragma.}
  ## Marks a proc as a PostgreSQL Background Worker entrypoint with an explicit
  ## worker name.

template pgxInit*() {.pragma.}
  ## Marks a proc to run deterministically during PostgreSQL module loading
  ## (`_PG_init`).

template pgxShmem*() {.pragma.}
  ## Marks a POD type or helper as shared-memory-only so Pass 1 omits it from
  ## generated SQL `CREATE TYPE` / `CREATE FUNCTION` DDL.

template noSql*() {.pragma.}
  ## Excludes an exported Nim proc from the generated PostgreSQL SQL surface
  ## while keeping it callable from other Nim modules.
