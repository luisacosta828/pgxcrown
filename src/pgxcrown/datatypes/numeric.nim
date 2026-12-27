## Arbitrary-precision PostgreSQL decimal (`numeric`) type for **Pgxcrown**.
##
## `PgNumeric` is implemented as an **object variant** with private storage:
##
## - `pnkLiteral`: pure-Nim validated decimal literal (usable in host unit tests
##   without a running PostgreSQL backend).
## - `pnkBackend`: detoasted PostgreSQL `Numeric` varlena pointer manipulated
##   via `PG_TRY`-guarded helpers in `c_headers/pgx_types.h` so PostgreSQL
##   errors convert cleanly to Nim `ValueError` instead of `siglongjmp`ing past
##   ARC destructors.

import std/[hashes, json, strutils]
import ./datum
import ./basic
import ../private/pg_abi

{.push header: "pgx_types.h".}
proc pgx_datum_get_numeric(d: Datum): pointer {.importc.}
proc pgx_numeric_get_datum(n: pointer): Datum {.importc.}
proc pgx_numeric_copy(n: pointer): pointer {.importc.}
proc pgx_int64_to_numeric(v: int64): pointer {.importc.}
proc pgx_numeric_is_nan(n: pointer): bool {.importc.}
proc pgx_numeric_is_inf(n: pointer): bool {.importc.}
proc pgx_numeric_add(a, b: pointer, err: ptr bool): pointer {.importc.}
proc pgx_numeric_sub(a, b: pointer, err: ptr bool): pointer {.importc.}
proc pgx_numeric_mul(a, b: pointer, err: ptr bool): pointer {.importc.}
proc pgx_numeric_div(a, b: pointer, err: ptr bool): pointer {.importc.}
proc pgx_numeric_mod(a, b: pointer, err: ptr bool): pointer {.importc.}
{.pop.}

type
  PgNumericKind* = enum
    ## Discriminator describing whether a `PgNumeric` stores a validated literal
    ## or a PostgreSQL backend `Numeric` varlena pointer.
    pnkLiteral
    pnkBackend

  PgNumeric* = object
    ## Arbitrary-precision PostgreSQL `NUMERIC` value.
    case kind*: PgNumericKind
    of pnkLiteral:
      lit: string
    of pnkBackend:
      raw: pointer

const NumericErrBufLen = 256

proc raiseNumericErr(fallback: string, errBuf: array[NumericErrBufLen, char]) {.noReturn, noSideEffect, raises: [ValueError], tags: [].} =
  let msg = $cast[cstring](unsafeAddr errBuf[0])
  if msg.len > 0:
    raise newException(ValueError, msg)
  raise newException(ValueError, fallback)

proc validateNumericLiteral*(s: string): string {.noSideEffect, raises: [ValueError], tags: [].} =
  ## Validates and canonicalizes a SQL `NUMERIC` literal string (accepts `NaN` / `±Infinity`).
  let t = s.strip()
  if t.len == 0:
    raise newException(ValueError, "Empty numeric literal")
  let lower = t.toLowerAscii()
  if lower == "nan":
    return "NaN"
  if lower in ["infinity", "+infinity", "inf", "+inf"]:
    return "Infinity"
  if lower in ["-infinity", "-inf"]:
    return "-Infinity"

  var i = 0
  if t[i] in {'+', '-'}:
    inc i
  var sawDigit = false
  while i < t.len and t[i] in '0'..'9':
    sawDigit = true
    inc i
  if i < t.len and t[i] == '.':
    inc i
    while i < t.len and t[i] in '0'..'9':
      sawDigit = true
      inc i
  if not sawDigit:
    raise newException(ValueError, "Invalid numeric literal: " & s)
  if i < t.len and t[i] in {'e', 'E'}:
    inc i
    if i < t.len and t[i] in {'+', '-'}:
      inc i
    var expDigits = 0
    while i < t.len and t[i] in '0'..'9':
      inc expDigits
      inc i
    if expDigits == 0:
      raise newException(ValueError, "Invalid exponent in numeric literal: " & s)
  if i != t.len:
    raise newException(ValueError, "Unexpected characters in numeric literal: " & s)
  t

proc initPgNumericZero*(): PgNumeric {.inline, noSideEffect, tags: [].} =
  ## Returns exact numeric `0`.
  PgNumeric(kind: pnkLiteral, lit: "0")

proc pgNumeric*(s: string): PgNumeric {.noSideEffect, raises: [ValueError], tags: [].} =
  ## Constructs an arbitrary-precision `PgNumeric` from a validated decimal literal.
  PgNumeric(kind: pnkLiteral, lit: validateNumericLiteral(s))

proc toPgNumeric*(v: int64 | int | int32 | int16 | int8 | uint32 | uint16 | uint8 | uint64): PgNumeric {.inline, noSideEffect, tags: [].} =
  ## Constructs a `PgNumeric` literal from any Nim integer value.
  PgNumeric(kind: pnkLiteral, lit: $v)

proc toPgNumeric*(v: float64): PgNumeric {.noSideEffect, raises: [ValueError], tags: [].} =
  ## Constructs a `PgNumeric` literal from a `float64`.
  PgNumeric(kind: pnkLiteral, lit: validateNumericLiteral($v))

proc isBackend*(n: PgNumeric): bool {.inline, noSideEffect, tags: [].} =
  ## Returns `true` when `n` holds a PostgreSQL backend `Numeric` pointer.
  n.kind == pnkBackend

var
  pgxNumOutHook: proc(raw: pointer): string {.nimcall, noSideEffect, raises: [], tags: [].} = nil
  pgxNumIsNanHook: proc(raw: pointer): bool {.nimcall, noSideEffect, raises: [], tags: [].} = nil
  pgxNumIsInfHook: proc(raw: pointer): bool {.nimcall, noSideEffect, raises: [], tags: [].} = nil
  pgxNumCmpHook: proc(a, b: PgNumeric): int {.nimcall, noSideEffect, raises: [ValueError], tags: [].} = nil

proc `$`*(n: PgNumeric): string {.noSideEffect, raises: [], tags: [].} =
  case n.kind
  of pnkLiteral:
    if n.lit.len > 0: n.lit else: "0"
  of pnkBackend:
    if n.raw == nil:
      return "0"
    {.cast(noSideEffect).}:
      {.cast(tags: []).}:
        if pgxNumOutHook != nil:
          return pgxNumOutHook(n.raw)
        "0"

proc `%`*(n: PgNumeric): JsonNode {.inline, noSideEffect, tags: [].} =
  {.cast(tags: []).}:
    newJString($n)

# -----------------------------------------------------------------------------
# Pure-Nim Fallback Literal Normalization (for host unit tests without Postgres)
# -----------------------------------------------------------------------------

type
  DecimalRank = tuple[kind: int, neg: bool, exp: int, sig: string]

proc parseDecimalRank(rawLit: string): DecimalRank =
  let t = (if rawLit.len > 0: rawLit else: "0")
  if t == "NaN":
    return (3, false, 0, "")
  if t == "Infinity":
    return (2, false, 0, "")
  if t == "-Infinity":
    return (1, true, 0, "")

  var i = 0
  var neg = false
  if i < t.len and t[i] == '-':
    neg = true
    inc i
  elif i < t.len and t[i] == '+':
    inc i

  var intPart = ""
  while i < t.len and t[i] in '0'..'9':
    intPart.add(t[i])
    inc i
  var fracPart = ""
  if i < t.len and t[i] == '.':
    inc i
    while i < t.len and t[i] in '0'..'9':
      fracPart.add(t[i])
      inc i
  var expOffset = 0
  if i < t.len and t[i] in {'e', 'E'}:
    inc i
    var expSign = 1
    if i < t.len and t[i] == '-':
      expSign = -1
      inc i
    elif i < t.len and t[i] == '+':
      inc i
    var eVal = 0
    while i < t.len and t[i] in '0'..'9':
      eVal = eVal * 10 + (ord(t[i]) - ord('0'))
      inc i
    expOffset = expSign * eVal

  var digits = intPart & fracPart
  let fracLen = fracPart.len
  var firstNonZero = 0
  while firstNonZero < digits.len and digits[firstNonZero] == '0':
    inc firstNonZero
  if firstNonZero == digits.len:
    return (0, false, 0, "0")
  var lastNonZero = digits.len - 1
  while lastNonZero > firstNonZero and digits[lastNonZero] == '0':
    dec lastNonZero
  let sig = digits[firstNonZero .. lastNonZero]
  let sciExp = (digits.len - fracLen - 1 - firstNonZero) + expOffset
  (0, neg, sciExp, sig)

proc cmpNumericLiterals(aLit, bLit: string): int {.noSideEffect, tags: [].} =
  let a = parseDecimalRank(aLit)
  let b = parseDecimalRank(bLit)
  # Special Postgres ordering: -Infinity (1) < Finite (0) < +Infinity (2) < NaN (3)
  proc pgOrderBucket(r: DecimalRank): int =
    case r.kind
    of 1: 0
    of 0: 1
    of 2: 2
    else: 3
  let ba = pgOrderBucket(a)
  let bb = pgOrderBucket(b)
  if ba != bb:
    return (if ba < bb: -1 else: 1)
  if a.kind != 0:
    return 0
  if a.sig == "0" and b.sig == "0":
    return 0
  if a.neg != b.neg:
    return (if a.neg: -1 else: 1)
  var magCmp = 0
  if a.exp != b.exp:
    magCmp = (if a.exp < b.exp: -1 else: 1)
  else:
    magCmp = system.cmp(a.sig, b.sig)
  if a.neg: -magCmp else: magCmp

# -----------------------------------------------------------------------------
# PostgreSQL Backend Materialization & PG_TRY-Guarded Decimal Arithmetic
# -----------------------------------------------------------------------------

proc materializeNumeric(n: PgNumeric): pointer {.noSideEffect, raises: [ValueError], tags: [].}

proc pgxNumOutImpl(raw: pointer): string {.nimcall, noSideEffect, raises: [], tags: [].} =
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      var hadErr = false
      var errBuf: array[256, char]
      let cs = pgx_numeric_out_safe(raw, addr hadErr, cast[cstring](addr errBuf[0]), csize_t(errBuf.len))
      if hadErr or cs == nil:
        return "0"
      result = $cs
      pfree(cs)

proc pgxNumIsNanImpl(raw: pointer): bool {.nimcall, noSideEffect, raises: [], tags: [].} =
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      pgx_numeric_is_nan(raw)

proc pgxNumIsInfImpl(raw: pointer): bool {.nimcall, noSideEffect, raises: [], tags: [].} =
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      pgx_numeric_is_inf(raw)

proc pgxNumCmpImpl(a, b: PgNumeric): int {.nimcall, noSideEffect, raises: [ValueError], tags: [].} =
  let pa = materializeNumeric(a)
  let pb = materializeNumeric(b)
  var hadErr = false
  var errBuf: array[NumericErrBufLen, char]
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      let r = pgx_numeric_cmp_safe(pa, pb, addr hadErr, cast[cstring](addr errBuf[0]), csize_t(NumericErrBufLen))
      if hadErr:
        raiseNumericErr("Numeric comparison failed", errBuf)
      int(r)

proc installNumericBackendHooks() {.inline, noSideEffect, tags: [].} =
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      if pgxNumOutHook == nil:
        pgxNumOutHook = pgxNumOutImpl
        pgxNumIsNanHook = pgxNumIsNanImpl
        pgxNumIsInfHook = pgxNumIsInfImpl
        pgxNumCmpHook = pgxNumCmpImpl

proc materializeNumeric(n: PgNumeric): pointer {.noSideEffect, raises: [ValueError], tags: [].} =
  installNumericBackendHooks()
  if n.kind == pnkBackend and n.raw != nil:
    return n.raw
  let litStr = if n.kind == pnkLiteral and n.lit.len > 0: n.lit else: "0"
  var hadErr = false
  var errBuf: array[NumericErrBufLen, char]
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      let res = pgx_numeric_in_safe(cstring(litStr), addr hadErr, cast[cstring](addr errBuf[0]), csize_t(NumericErrBufLen))
      if hadErr or res == nil:
        raiseNumericErr("Failed to materialize numeric value: " & litStr, errBuf)
      res

proc isNaN*(n: PgNumeric): bool {.noSideEffect, tags: [].} =
  ## Returns `true` when `n` represents SQL `NaN`.
  case n.kind
  of pnkLiteral:
    n.lit == "NaN"
  of pnkBackend:
    if n.raw == nil:
      return false
    {.cast(noSideEffect).}:
      {.cast(tags: []).}:
        if pgxNumIsNanHook != nil:
          return pgxNumIsNanHook(n.raw)
        false

proc isInf*(n: PgNumeric): bool {.noSideEffect, tags: [].} =
  ## Returns `true` when `n` represents SQL `+Infinity` or `-Infinity`.
  case n.kind
  of pnkLiteral:
    n.lit in ["Infinity", "-Infinity"]
  of pnkBackend:
    if n.raw == nil:
      return false
    {.cast(noSideEffect).}:
      {.cast(tags: []).}:
        if pgxNumIsInfHook != nil:
          return pgxNumIsInfHook(n.raw)
        false

proc toPgNumericBackend*(v: int64): PgNumeric {.noSideEffect, tags: [].} =
  ## Constructs a backend-backed `PgNumeric` from an `int64`.
  installNumericBackendHooks()
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      PgNumeric(kind: pnkBackend, raw: pgx_int64_to_numeric(v))

proc toInt64*(n: PgNumeric): int64 {.noSideEffect, raises: [ValueError], tags: [].} =
  ## Converts a `PgNumeric` to `int64` via `PG_TRY`-guarded PostgreSQL `numeric_int8`.
  let p = materializeNumeric(n)
  var hadErr = false
  var errBuf: array[NumericErrBufLen, char]
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      let r = pgx_numeric_to_int64_safe(p, addr hadErr, cast[cstring](addr errBuf[0]), csize_t(NumericErrBufLen))
      if hadErr:
        raiseNumericErr("Numeric value out of range for int64", errBuf)
      r

proc toFloat64*(n: PgNumeric): float64 {.noSideEffect, raises: [ValueError], tags: [].} =
  ## Converts a `PgNumeric` to `float64` via `PG_TRY`-guarded PostgreSQL `numeric_float8`.
  let p = materializeNumeric(n)
  var hadErr = false
  var errBuf: array[NumericErrBufLen, char]
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      let r = pgx_numeric_to_float8_safe(p, addr hadErr, cast[cstring](addr errBuf[0]), csize_t(NumericErrBufLen))
      if hadErr:
        raiseNumericErr("Numeric value out of range for float64", errBuf)
      r

proc `+`*(a, b: PgNumeric): PgNumeric {.noSideEffect, raises: [ValueError], tags: [].} =
  let pa = materializeNumeric(a)
  let pb = materializeNumeric(b)
  var err = false
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      let res = pgx_numeric_add(pa, pb, addr err)
      if err or res == nil:
        raise newException(ValueError, "Numeric addition overflow or invalid operand")
      PgNumeric(kind: pnkBackend, raw: res)

proc `-`*(a, b: PgNumeric): PgNumeric {.noSideEffect, raises: [ValueError], tags: [].} =
  let pa = materializeNumeric(a)
  let pb = materializeNumeric(b)
  var err = false
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      let res = pgx_numeric_sub(pa, pb, addr err)
      if err or res == nil:
        raise newException(ValueError, "Numeric subtraction overflow or invalid operand")
      PgNumeric(kind: pnkBackend, raw: res)

proc `*`*(a, b: PgNumeric): PgNumeric {.noSideEffect, raises: [ValueError], tags: [].} =
  let pa = materializeNumeric(a)
  let pb = materializeNumeric(b)
  var err = false
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      let res = pgx_numeric_mul(pa, pb, addr err)
      if err or res == nil:
        raise newException(ValueError, "Numeric multiplication overflow or invalid operand")
      PgNumeric(kind: pnkBackend, raw: res)

proc divExact*(a, b: PgNumeric): PgNumeric {.noSideEffect, raises: [ValueError], tags: [].} =
  ## Performs exact arbitrary-precision division via PostgreSQL's `numeric_div_opt_error`.
  let pa = materializeNumeric(a)
  let pb = materializeNumeric(b)
  var err = false
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      let res = pgx_numeric_div(pa, pb, addr err)
      if err or res == nil:
        raise newException(ValueError, "Numeric division by zero or overflow")
      PgNumeric(kind: pnkBackend, raw: res)

proc `/`*(a, b: PgNumeric): PgNumeric {.inline, noSideEffect, raises: [ValueError], tags: [].} =
  divExact(a, b)

proc `mod`*(a, b: PgNumeric): PgNumeric {.noSideEffect, raises: [ValueError], tags: [].} =
  let pa = materializeNumeric(a)
  let pb = materializeNumeric(b)
  var err = false
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      let res = pgx_numeric_mod(pa, pb, addr err)
      if err or res == nil:
        raise newException(ValueError, "Numeric modulo by zero or overflow")
      PgNumeric(kind: pnkBackend, raw: res)

proc `-`*(a: PgNumeric): PgNumeric {.noSideEffect, raises: [ValueError], tags: [].} =
  let pa = materializeNumeric(a)
  var hadErr = false
  var errBuf: array[NumericErrBufLen, char]
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      let res = pgx_numeric_uminus_safe(pa, addr hadErr, cast[cstring](addr errBuf[0]), csize_t(NumericErrBufLen))
      if hadErr or res == nil:
        raiseNumericErr("Numeric negation failed", errBuf)
      PgNumeric(kind: pnkBackend, raw: res)

proc abs*(a: PgNumeric): PgNumeric {.noSideEffect, raises: [ValueError], tags: [].} =
  let pa = materializeNumeric(a)
  var hadErr = false
  var errBuf: array[NumericErrBufLen, char]
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      let res = pgx_numeric_abs_safe(pa, addr hadErr, cast[cstring](addr errBuf[0]), csize_t(NumericErrBufLen))
      if hadErr or res == nil:
        raiseNumericErr("Numeric abs failed", errBuf)
      PgNumeric(kind: pnkBackend, raw: res)

proc round*(a: PgNumeric, scale: int32 = 0): PgNumeric {.noSideEffect, raises: [ValueError], tags: [].} =
  let pa = materializeNumeric(a)
  var hadErr = false
  var errBuf: array[NumericErrBufLen, char]
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      let res = pgx_numeric_round_safe(pa, scale, addr hadErr, cast[cstring](addr errBuf[0]), csize_t(NumericErrBufLen))
      if hadErr or res == nil:
        raiseNumericErr("Numeric round failed", errBuf)
      PgNumeric(kind: pnkBackend, raw: res)

proc trunc*(a: PgNumeric, scale: int32 = 0): PgNumeric {.noSideEffect, raises: [ValueError], tags: [].} =
  let pa = materializeNumeric(a)
  var hadErr = false
  var errBuf: array[NumericErrBufLen, char]
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      let res = pgx_numeric_trunc_safe(pa, scale, addr hadErr, cast[cstring](addr errBuf[0]), csize_t(NumericErrBufLen))
      if hadErr or res == nil:
        raiseNumericErr("Numeric trunc failed", errBuf)
      PgNumeric(kind: pnkBackend, raw: res)

proc cmp*(a, b: PgNumeric): int {.noSideEffect, raises: [ValueError], tags: [].} =
  if a.kind == pnkLiteral and b.kind == pnkLiteral:
    return cmpNumericLiterals(a.lit, b.lit)
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      if pgxNumCmpHook != nil:
        return pgxNumCmpHook(a, b)
      cmpNumericLiterals($a, $b)

proc `==`*(a, b: PgNumeric): bool {.noSideEffect, tags: [].} =
  try:
    cmp(a, b) == 0
  except ValueError:
    false

proc `<`*(a, b: PgNumeric): bool {.noSideEffect, raises: [ValueError], tags: [].} =
  cmp(a, b) < 0

proc `<=`*(a, b: PgNumeric): bool {.noSideEffect, raises: [ValueError], tags: [].} =
  cmp(a, b) <= 0

proc hash*(n: PgNumeric): Hash {.noSideEffect, tags: [].} =
  let r = parseDecimalRank($n)
  var h: Hash = 0
  h = h !& r.kind !& ord(r.neg) !& r.exp
  h = h !& hash(r.sig)
  !$h

# Extraction & Return FFI for PostgreSQL Datum
proc getPgNumeric*(datum: Datum): PgNumeric {.inline, noSideEffect, tags: [].} =
  ## Extracts a `PgNumeric` value from a PostgreSQL `numeric` `Datum`.
  installNumericBackendHooks()
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      if datum == Datum(0):
        return initPgNumericZero()
      PgNumeric(kind: pnkBackend, raw: pgx_datum_get_numeric(datum))

proc returnPgNumeric*(n: PgNumeric): Datum {.noSideEffect, raises: [ValueError], tags: [].} =
  ## Serializes a `PgNumeric` value to a PostgreSQL `numeric` `Datum`.
  let p = materializeNumeric(n)
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      pgx_numeric_get_datum(p)

proc clonePgNumericInCtx*(n: PgNumeric): PgNumeric {.noSideEffect, tags: [].} =
  ## Clones `n`'s PostgreSQL `Numeric` varlena into `CurrentMemoryContext` (`multi_call_memory_ctx`).
  case n.kind
  of pnkLiteral:
    PgNumeric(kind: pnkLiteral, lit: n.lit)
  of pnkBackend:
    if n.raw == nil:
      return initPgNumericZero()
    {.cast(noSideEffect).}:
      {.cast(tags: []).}:
        PgNumeric(kind: pnkBackend, raw: pgx_numeric_copy(n.raw))
