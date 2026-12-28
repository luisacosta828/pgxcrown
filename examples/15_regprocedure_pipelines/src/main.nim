## ============================================================================
## Lesson 15: Typed `PgFunc` (`regprocedure`) & `PgRegClass` Pipelines
## ============================================================================
## Builds on : Lessons 06, 08, 14 (streaming SRFs, Binary SPI v2, custom types)
## Teaches   : Higher-order PostgreSQL functions with zero manual constructors:
##             - `PgFunc0..3` (`regprocedure`) and `PgRegClass` (`regclass`)
##               integrated directly into `PgCodec`
##             - Explicit `.call(...)` and `.callOpt(...)` invocation (no `()`
##               overload, exact OID matching, ACL/volatility/subtransaction guards)
##             - Functions returning `PgFunc` (`regprocedure`)
##             - Table-driven `jsonb` pipelines decoded automatically via
##               Binary SPI `fetch[Ex15Step]` and executed row-by-row inside a
##               streaming `iterator` SRF with early `LIMIT` cleanup
## Next      : Lesson 15 complete — see examples/README.md for benchmarks.
## ============================================================================

import std/[json, options]
import pgxcrown

pgxExtension:
  version = "0.1.0"
  comment = "Pgxcrown example 15: typed PgFunc (regprocedure) & PgRegClass pipelines"
  relocatable = true
  trusted = true

type
  # Internal DTO decoded via Binary SPI v2 — `fn` and `source_rel` open through `PgCodec`.
  Ex15Step {.noSql.} = object
    step_order: int32
    source_rel: PgRegClass
    fn: PgFunc1[JsonNode, JsonNode]

# 1. Explicit `.call(x)` mapping over a zero-copy `PgVector[int64]`
proc ex15_map_i64*(vals: PgVector[int64], fn: PgFunc1[int64, int64]): seq[int64] =
  for x in vals:
    result.add(fn.call(x))

# 2. Explicit `.callOpt(x)` turning SQL NULL callback results into `Option[int64]`
proc ex15_apply_opt*(x: int64, fn: PgFunc1[int64, int64]): Option[int64] =
  fn.callOpt(x)

# 3. Higher-order composition: a `PgFunc` returning another validated `PgFunc`
proc ex15_select_and_run*(
  tag: string,
  val: int64,
  factory: PgFunc1[string, PgFunc1[int64, int64]]
): int64 =
  let inner = factory.call(tag)
  inner.call(val)

# 4. Exact-OID `PgRegClass` reference (distinct from generic `Oid`)
proc ex15_rel_oid*(rel: PgRegClass): int64 =
  int64(rel.oid)

# 5. Table-driven `jsonb` pipeline executed row-by-row in a streaming `iterator` SRF
iterator ex15_run_pipeline*(docs: seq[JsonNode]): JsonNode =
  let t = table("ex15_steps")
  let steps = fetch[Ex15Step](
    Select(t.step_order, t.source_rel, t.fn)
      .From(t)
      .OrderBy(t.step_order.asc)
  )
  for doc in docs:
    var cur = doc
    for st in steps:
      doAssert st.source_rel.isValid and st.fn.isValid
      cur = st.fn.call(cur)
    yield cur
