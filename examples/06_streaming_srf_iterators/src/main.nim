## ============================================================================
## Lesson 06: Streaming `SETOF` Iterators, Overloading & ARC Cleanup
## ============================================================================
## Builds on : Lesson 05 (05_custom_base_type)
## Teaches   : Exported `iterator`s as O(1) streaming `SETOF` SRFs, SQL function
##             overloading, streaming `Option[T]` SQL `NULL`s, composite `SETOF`
##             rows, `{.noSql.}` internal types, and deterministic ARC `=destroy`
##             on early `LIMIT` termination or raised errors.
## Next      : Lesson 07 (07_multimodule_and_procedures)
## ============================================================================

import pgxcrown
import std/options

type
  # Exported row composite returned by `ex06_stream_events`.
  ex06_event_row* = object
    seq_no*: int32
    label*: string
    is_even*: bool

  # `{.noSql.}` prevents internal helper structs from leaking into `pg_type`.
  StreamCleanupGuard {.noSql.} = object
    active: bool

var ex06Cleanups {.global.}: int32 = 0

# ARC invokes `=destroy` deterministically even if SQL stops early via `LIMIT`
# or an exception aborts mid-stream.
proc `=destroy`(g: StreamCleanupGuard) =
  if g.active:
    inc ex06Cleanups

# Exported iterators generate O(1)-memory streaming PostgreSQL SRFs (unlike
# returning `seq[T]`, which materializes every row in memory first).
iterator ex06_stream_range*(n: int64): int64 {.immutable, parallelSafe.} =
  ## Overload #1: `ex06_stream_range(bigint)` -> `SETOF bigint`.
  var i: int64 = 1
  while i <= n:
    yield i
    inc i

iterator ex06_stream_range*(startVal, endVal: int64): int64 {.immutable, parallelSafe.} =
  ## Overload #2: `ex06_stream_range(bigint, bigint)` with a mangled C symbol.
  var i = startVal
  while i <= endVal:
    yield i
    inc i

iterator ex06_stream_nullable*(prefix: string, count: int32): Option[string] {.immutable, parallelSafe.} =
  ## Yielding `none(string)` streams an SQL `NULL` row without ending the SRF.
  for i in 1'i32 .. count:
    if (i mod 2'i32) == 0'i32:
      yield some(prefix & "-" & $i)
    else:
      yield none(string)

iterator ex06_stream_events*(count: int32): ex06_event_row {.immutable, parallelSafe.} =
  ## Streaming composite rows (`RETURNS SETOF ex06_event_row`).
  for i in 1'i32 .. count:
    yield ex06_event_row(
      seq_no: i,
      label: "event-" & $i,
      is_even: (i mod 2'i32) == 0'i32
    )

iterator ex06_stream_guarded*(total: int32, failAt: int32 = 0): int32 =
  ## Demonstrates deterministic cleanup via `=destroy` on normal end, `LIMIT`,
  ## or mid-stream error.
  var guard = StreamCleanupGuard(active: true)
  for i in 1'i32 .. total:
    if failAt > 0'i32 and i == failAt:
      raise newException(ValueError, "intentional stream abort at row " & $i)
    yield i
  guard.active = false
  inc ex06Cleanups

proc ex06_cleanup_count*(): int32 {.volatile.} =
  ex06Cleanups
