## ============================================================================
## Lesson 01: Scalar UDFs, Volatility & Parallel Safety
## ============================================================================
## Builds on : None — Start here!
## Teaches   : Exporting procs with `*` to generate SQL UDFs (`pg_proc`),
##             volatility pragmas (`immutable`, `stable`, `volatile`),
##             `parallelSafe`, and explicit SQL integer/float widths.
## Next      : Lesson 02 (02_defaults_nulls_and_errors)
## ============================================================================

import pgxcrown
import std/strutils

# Backend-local mutable state (persists within a single PostgreSQL session).
# Never export `{.global.}` vars; mutate them only from `{.volatile.}` procs.
var ex01SeqCounter {.global.}: int32 = 0

proc ex01_greet*(target: string): string {.immutable, parallelSafe.} =
  ## Any proc exported with `*` automatically generates a SQL function and V1
  ## C wrapper. `{.immutable.}` enforces `noSideEffect` (`provolatile = 'i'`);
  ## `{.parallelSafe.}` lets PostgreSQL run it inside parallel workers.
  "Hello, " & target & " from pgxcrown!"

proc ex01_add*(a, b: int32): int32 {.immutable, parallelSafe.} =
  ## Explicit fixed widths map predictably to SQL: `int32` -> `int4` (INTEGER).
  ## Note: unannotated `int`/`uint` map to `int8` (BIGINT) and `float` to `float8`.
  a + b

proc ex01_slugify*(raw: string): string {.immutable, parallelSafe.} =
  ## Standard Nim library helpers (`std/strutils`) work out of the box inside
  ## PostgreSQL; allocations route transparently to PG's `MemoryContext` (`palloc`).
  var parts: seq[string] = @[]
  for token in raw.strip().toLowerAscii().splitWhitespace():
    if token.len > 0:
      parts.add(token)
  parts.join("-")

proc ex01_discount*(amount: float64, pct: float64): float64 {.stable.} =
  ## `{.stable.}` (`provolatile = 's'`) allows consistent reads within a single
  ## SQL statement without promising cross-statement immutability.
  amount * (1.0 - pct / 100.0)

proc ex01_next_seq*(): int32 {.volatile.} =
  ## `{.volatile.}` (`provolatile = 'v'`) is required whenever a UDF mutates
  ## session state or performs side effects; PostgreSQL will not cache results.
  inc ex01SeqCounter
  ex01SeqCounter
