import std/[json, options, strutils]
import pgxcrown

pgxExtension:
  version = "0.1.0"
  comment = "PgFunc0..3 and PgRegClass E2E verification suite"
  relocatable = true
  trusted = true

type
  pgfunc_pair* = object
    a*: int64
    b*: int64

  PgFuncStep = object
    fn: PgFunc1[int64, int64]
    tbl: PgRegClass

var gFinallyCount: int64 = 0

# 1. Target Nim UDFs (also called via PgFunc)
proc pgfunc_nim_double*(x: int64): int64 {.immutable, strict.} =
  x * 2'i64

proc pgfunc_nim_add*(a: int64, b: int64): int64 {.immutable, strict.} =
  a + b

# 2. PgFunc0..3 callers
proc pgfunc_call0*(fn: PgFunc0[int64]): int64 =
  fn.call()

proc pgfunc_call1*(fn: PgFunc1[int64, int64], x: int64): int64 =
  fn.call(x)

proc pgfunc_call1_text*(fn: PgFunc1[string, string], s: string): string =
  fn.call(s)

proc pgfunc_call1_secdef*(fn: PgFunc0[string]): string =
  fn.call()

proc pgfunc_call2*(fn: PgFunc2[int64, int64, int64], a: int64, b: int64): int64 =
  fn.call(a, b)

proc pgfunc_call3*(fn: PgFunc3[int64, int64, int64, int64], a: int64, b: int64, c: int64): int64 =
  fn.call(a, b, c)

# 3. Volatility-constrained callers
proc pgfunc_call1_imm*(fn: PgFunc1[int64, int64], x: int64): int64 {.immutable.} =
  fn.call(x)

proc pgfunc_call1_stable*(fn: PgFunc1[int64, int64], x: int64): int64 {.stable.} =
  fn.call(x)

# 4. Higher-order: PgFunc returning PgFunc + UDF returning PgFunc1
proc pgfunc_apply_factory*(factory: PgFunc1[string, PgFunc1[int64, int64]], key: string, x: int64): int64 =
  let inner = factory.call(key)
  inner.call(x)

proc pgfunc_identity*(fn: PgFunc1[int64, int64]): PgFunc1[int64, int64] =
  fn

# 5. PgRegClass exact OID match + UDF returning PgRegClass
proc pgfunc_regclass_eq*(a: PgRegClass, b: PgRegClass): bool =
  a.isValid and b.isValid and a == b and a.oid == b.oid

proc pgfunc_regclass_echo*(tbl: PgRegClass): PgRegClass =
  tbl

# 6. Option[PgFunc1[...]] and seq[PgFunc1[...]] pipeline
proc pgfunc_opt_call*(fn: Option[PgFunc1[int64, int64]], x: int64): int64 =
  if fn.isSome:
    fn.get.call(x)
  else:
    -999'i64

proc pgfunc_opt_echo*(fn: Option[PgFunc1[int64, int64]]): Option[PgFunc1[int64, int64]] =
  fn

proc pgfunc_pipeline*(fns: seq[PgFunc1[int64, int64]], x: int64): int64 =
  var acc = x
  for fn in fns:
    acc = fn.call(acc)
  acc

# 7. SPI fetch[PgFuncStep] decoding regprocedure & regclass columns
proc pgfunc_spi_run_steps*(expectedTbl: PgRegClass, seed: int64): string =
  let t = table("pgfunc_steps")
  let steps = fetch[PgFuncStep](Select(t.fn, t.tbl).From(t).OrderBy(t.id.asc))
  var acc = seed
  var parts: seq[string] = @[]
  for st in steps:
    doAssert st.fn.isValid
    doAssert st.tbl == expectedTbl
    acc = st.fn.call(acc)
    parts.add(st.fn.name & "=" & $acc)
  parts.join("|")

# 8. Streaming iterator SRF holding PgFunc1 across multiple yields + early LIMIT 1
iterator pgfunc_stream_apply*(fn: PgFunc1[int64, int64], n: int64): int64 =
  for i in 1'i64 .. n:
    yield fn.call(i)

# 9. Composite object and JsonNode (jsonb) passed through PgFunc1
proc pgfunc_call_pair*(fn: PgFunc1[pgfunc_pair, pgfunc_pair], p: pgfunc_pair): pgfunc_pair =
  fn.call(p)

proc pgfunc_call_json*(fn: PgFunc1[JsonNode, JsonNode], doc: JsonNode): JsonNode =
  fn.call(doc)

# 10. .call vs .callOpt on SQL NULL return + Option[R] return type
proc pgfunc_call_null_behavior*(fn: PgFunc1[int64, int64], x: int64): string =
  let optRes = fn.callOpt(x)
  let optPart = if optRes.isSome: "opt=" & $optRes.get else: "opt=NONE"
  var callPart: string
  try:
    callPart = "call=" & $fn.call(x)
  except ValueError:
    callPart = "call=NULL_VALUE_ERROR"
  optPart & ";" & callPart

proc pgfunc_call_opt_ret*(fn: PgFunc1[int64, Option[int64]], x: int64): string =
  let r = fn.call(x)
  if r.isSome: "some:" & $r.get else: "none"

# 11. Introspection (.oid, .name, .volatility, .isStrict, .isValid)
proc pgfunc_introspect*(fn: PgFunc1[int64, int64], expected: PgFunc1[int64, int64]): string =
  let volStr =
    case fn.volatility
    of pvImmutable: "i"
    of pvStable: "s"
    of pvVolatile: "v"
  "valid=" & $fn.isValid &
    ";oid_match=" & $(fn.oid == expected.oid) &
    ";name=" & fn.name &
    ";vol=" & volStr &
    ";strict=" & $fn.isStrict

# 12. PG_TRY catching P0001 while preserving SQLSTATE and running Nim finally:
proc pgfunc_reset_finally*(): int64 =
  gFinallyCount = 0'i64
  gFinallyCount

proc pgfunc_finally_count*(): int64 =
  gFinallyCount

proc pgfunc_call_finally_rethrow*(fn: PgFunc1[int64, int64], x: int64): int64 =
  try:
    return fn.call(x)
  finally:
    inc gFinallyCount

proc pgfunc_call_finally_catch*(fn: PgFunc1[int64, int64], x: int64): string =
  try:
    return "ok:" & $fn.call(x)
  except CatchableError as e:
    return "caught:" & e.msg
  finally:
    inc gFinallyCount
