## ============================================================================
## Lesson 02: Default Parameters, NULL Defense & SQLSTATE Errors
## ============================================================================
## Builds on : Lesson 01 (01_hello_scalar_udf)
## Teaches   : SQL `DEFAULT` parameters, bidirectional `Option[T]` NULLs,
##             default `STRICT` vs `{.calledOnNullInput.}`, typed `raisePgError`
##             with SQLSTATE codes/hints, and the automatic Panic Shield.
## Next      : Lesson 03 (03_enums_composites_and_arrays)
## ============================================================================

import pgxcrown
import std/[options, strutils]

proc ex02_greet_default*(name: string = "World", timesCount: int32 = 1): string {.immutable, parallelSafe.} =
  ## Nim default values emit PostgreSQL SQL `DEFAULT` clauses automatically.
  ## Standard Nim exceptions (e.g. `ValueError`) are trapped by Pgxcrown's
  ## automatic Panic Shield and converted into safe PostgreSQL `ERROR`s.
  if timesCount < 1'i32:
    raise newException(ValueError, "timesCount must be >= 1")
  "Hello " & name & " x" & $timesCount

proc ex02_safe_divide*(num: int32, den: Option[int32] = none(int32)): Option[int32] {.immutable, parallelSafe.} =
  ## `Option[T]` maps cleanly to SQL `NULL` on both input and output.
  ## Returning `none(T)` yields SQL `NULL`; `raisePgError` emits an exact
  ## PostgreSQL SQLSTATE (here `22012` = division_by_zero) with optional `hint`.
  if den.isNone:
    return none(int32)
  if den.get == 0'i32:
    raisePgError("22012", "division by zero in ex02_safe_divide", hint = "Pass a non-zero divisor or NULL")
  some(num div den.get)

proc ex02_coalesce_label*(label: string, fallback: string = "anonymous"): string {.calledOnNullInput, immutable, parallelSafe.} =
  ## By default, UDFs without `Option[T]` are emitted as `STRICT` (PG skips the
  ## call and returns NULL if any arg is NULL). `{.calledOnNullInput.}` disables
  ## `STRICT` so NULL arguments arrive as safe zero-values ("" for `string`).
  let cleanLabel = label.strip()
  if cleanLabel.len > 0:
    return cleanLabel
  let cleanFallback = fallback.strip()
  if cleanFallback.len > 0:
    return cleanFallback
  "anonymous"

proc ex02_validate_port*(port: int32): int32 {.immutable, parallelSafe.} =
  ## Validation errors raised with `ValueError` abort only the current query,
  ## never the PostgreSQL backend process.
  if port < 1'i32 or port > 65535'i32:
    raise newException(ValueError, "port must be between 1 and 65535")
  port

proc ex02_require_tag*(tag: string): string {.immutable, parallelSafe.} =
  ## SQLSTATE `22023` = invalid_parameter_value.
  let cleaned = tag.strip()
  if cleaned.len == 0:
    raisePgError("22023", "tag cannot be empty", hint = "Pass a non-blank string")
  cleaned.toUpperAscii()

proc ex02_checked_add*(a, b: int32): int32 {.immutable, parallelSafe.} =
  ## Nim `OverflowDefect` is trapped by the `PG_TRY` Panic Shield instead of
  ## crashing PostgreSQL with `SIGABRT`.
  a + b

proc ex02_pick_item*(idx: int32): string {.immutable, parallelSafe.} =
  ## Out-of-bounds `IndexDefect` is likewise trapped and converted to `ERROR`.
  let items = ["alpha", "beta", "gamma"]
  items[idx]
