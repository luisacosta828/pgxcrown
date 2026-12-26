import pgxcrown
import pgxcrown/lowlevel
import std/[options, strutils]

# -----------------------------------------------------------------------------
# 🛡️ Pgxcrown v0.13.0: Default Parameters & NULL Defense Test Suite
# Target: PostgreSQL 14
# -----------------------------------------------------------------------------

# Test 1: Default String and Int parameters in SQL DDL
proc test_default_params*(name: string = "World", count: int = 1): string =
  return "Hello " & name & " x" & $count

# Test 2: Default Boolean parameter
proc test_default_bool*(flag: bool = true): string =
  if flag:
    return "Flag is ON"
  else:
    return "Flag is OFF"

# Test 3: Option[T] parameter (handles NULL safely)
proc test_option_param*(a: int, b: Option[int]): int =
  if b.isNone:
    return a
  else:
    return a + b.get

# Test 4: Option[T] return type (returns SQL NULL when none)
proc test_option_return*(val: int): Option[int] =
  if val < 0:
    return none(int)
  else:
    return some(val * 2)

# Test 5: Combined Option and Default parameters
proc test_option_and_default*(x: int, opt: Option[string] = none(string)): string =
  if opt.isSome:
    return "Val: " & $x & " Opt: " & opt.get
  else:
    return "Val: " & $x & " Opt: NULL"

var gOptionFinallyRuns {.global.}: int32 = 0

proc test_option_return_finally*(returnNone: bool): Option[string] =
  try:
    if returnNone:
      return none(string)
    else:
      return some("present")
  finally:
    inc gOptionFinallyRuns

proc test_option_finally_count*(): int32 {.volatile.} =
  gOptionFinallyRuns

proc test_format_float*(x: float64, prec: int32 = 2): string {.immutable.} =
  formatFloat(x, ffDecimal, int(prec))

var gLegacyFinallyRuns {.global.}: int32 = 0
var gLegacyArcDestroyRuns {.global.}: int32 = 0

type
  LegacyArcGuard = object
    armed: bool

proc `=copy`(dest: var LegacyArcGuard, src: LegacyArcGuard) {.error.}

proc `=destroy`(g: LegacyArcGuard) =
  if g.armed:
    inc gLegacyArcDestroyRuns

proc test_legacy_return_int32_finally*(val: int32): int32 =
  try:
    returnInt32(val)
  finally:
    inc gLegacyFinallyRuns

proc test_legacy_return_bool_finally*(val: bool): bool =
  try:
    returnBool(val)
  finally:
    inc gLegacyFinallyRuns

proc test_legacy_return_float8_finally*(val: float64): float64 =
  try:
    returnFloat8(val)
  finally:
    inc gLegacyFinallyRuns

proc test_legacy_return_int16_finally*(val: int16): int16 =
  try:
    returnInt16(val)
  finally:
    inc gLegacyFinallyRuns

proc test_legacy_return_uint32_finally*(val: uint32): uint32 =
  try:
    returnUInt32(val)
  finally:
    inc gLegacyFinallyRuns

proc test_legacy_return_uint16_finally*(val: uint16): uint16 =
  try:
    returnUInt16(val)
  finally:
    inc gLegacyFinallyRuns

proc test_legacy_return_float4_finally*(val: float32): float32 =
  try:
    returnFloat4(val)
  finally:
    inc gLegacyFinallyRuns

proc test_legacy_return_cstring_finally*(prefix: string): cstring =
  let built = $prefix & "_copied"
  try:
    returnCString(built)
  finally:
    inc gLegacyFinallyRuns

proc test_legacy_return_int32_bare*(val: int32): int32 =
  returnInt32(val)

proc test_legacy_return_null_option*(returnNullFlag: bool, val: int32): Option[int32] =
  if returnNullFlag:
    returnNull()
  else:
    return some(val)

proc test_legacy_return_null_bare*(): Option[int32] =
  returnNull()

proc test_legacy_return_null_scalar*(returnNullFlag: bool, val: int32): int32 =
  if returnNullFlag:
    returnNull()
  val * 2

proc test_legacy_return_nested_finally*(val: int32): int32 =
  try:
    try:
      returnInt32(val)
    finally:
      inc gLegacyFinallyRuns
  finally:
    inc gLegacyFinallyRuns

proc test_legacy_return_arc_destroy*(val: int32): int32 =
  var guard {.used.} = LegacyArcGuard(armed: true)
  let localBuf = "arc_" & $val
  try:
    returnInt32(val + int32(localBuf.len))
  finally:
    inc gLegacyFinallyRuns

proc test_legacy_finally_count*(): int32 {.volatile.} =
  gLegacyFinallyRuns

proc test_legacy_arc_destroy_count*(): int32 {.volatile.} =
  gLegacyArcDestroyRuns
