## High-performance zero-copy binary `jsonb` view for **Pgxcrown**.
##
## Wraps PostgreSQL `<utils/jsonb.h>` directly so read access avoids full JSON
## parsing when inspecting nested keys or array elements. Compatible with
## PostgreSQL 14–18.

import std/[json, strutils]
import ./basic
import ../private/pg_abi

{.push header: "postgres.h".}
{.push header: "utils/jsonb.h".}

# -----------------------------------------------------------------------------
# 1. C-FFI Type Definitions from <utils/jsonb.h>
# -----------------------------------------------------------------------------
const
  jbvNull* = 0x0.cint
  jbvString* = 0x1.cint
  jbvNumeric* = 0x2.cint
  jbvBool* = 0x3.cint
  jbvArray* = 0x10.cint
  jbvObject* = 0x11.cint
  jbvBinary* = 0x12.cint
  jbvDatetime* = 0x20.cint

type
  JsonbContainer* {.importc: "JsonbContainer", bycopy.} = object

  JsonbStringVal* {.bycopy.} = object
    len*: cint
    val*: cstring

  JsonbBinaryVal* {.bycopy.} = object
    len*: cint
    data*: ptr JsonbContainer

  JsonbValUnion* {.union, bycopy.} = object
    numeric*: pointer
    boolean*: bool
    string*: JsonbStringVal
    binary*: JsonbBinaryVal

  JsonbValue* {.importc: "JsonbValue", bycopy.} = object
    `type`*: cint
    val*: JsonbValUnion

  Jsonb* {.importc: "Jsonb", bycopy.} = object
    vl_len: int32
    root*: JsonbContainer

  JsonbIterator* {.importc: "JsonbIterator".} = object
  JsonbIteratorToken* {.size: sizeof(cint).} = enum
    WJB_DONE = 0
    WJB_KEY
    WJB_VALUE
    WJB_ELEM
    WJB_BEGIN_ARRAY
    WJB_END_ARRAY
    WJB_BEGIN_OBJECT
    WJB_END_OBJECT

# -----------------------------------------------------------------------------
# 2. C Core Functions (PG 14–18)
# -----------------------------------------------------------------------------
proc DatumGetJsonbP*(d: Datum): ptr Jsonb {.importc: "DatumGetJsonbP".}

proc getKeyJsonValueFromContainer*(
  container: ptr JsonbContainer,
  keyVal: cstring,
  keyLen: cint,
  res: ptr JsonbValue
): ptr JsonbValue {.importc: "getKeyJsonValueFromContainer".}

proc getIthJsonbValueFromContainer*(
  container: ptr JsonbContainer,
  i: cuint
): ptr JsonbValue {.importc: "getIthJsonbValueFromContainer".}

proc JsonbIteratorInit*(container: ptr JsonbContainer): ptr JsonbIterator
  {.importc: "JsonbIteratorInit".}

proc JsonbIteratorNext*(
  it: ptr ptr JsonbIterator,
  val: ptr JsonbValue,
  skipNested: bool
): JsonbIteratorToken {.importc: "JsonbIteratorNext".}

{.pop.} # utils/jsonb.h

{.push header: "utils/fmgrprotos.h".}
proc numeric_out(fcinfo: FunctionCallInfo): Datum {.importc: "numeric_out", noconv, cdecl, noSideEffect, gcsafe.}
{.pop.}

{.push header: "pgx_types.h".}
proc pgx_jsonb_in_safe(s: cstring, hadErr: ptr bool, errbuf: cstring, errlen: csize_t): Datum {.importc.}
{.pop.}

{.pop.} # postgres.h

proc numericToJsonNode(num: pointer): JsonNode =
  if num == nil: return newJNull()
  let cs = cast[cstring](DirectFunctionCall1(numeric_out, cast[Datum](num)))
  if cs == nil: return newJNull()
  let s = $cs
  pfree(cs)
  if '.' notin s and 'e' notin s and 'E' notin s:
    try:
      return newJInt(parseBiggestInt(s))
    except ValueError:
      discard
  try:
    return newJFloat(parseFloat(s))
  except ValueError:
    return newJString(s)

# -----------------------------------------------------------------------------
# 3. High-Level Ergonomic Zero-Copy Type: JsonbView / PgJsonb
# -----------------------------------------------------------------------------
type
  JsonbView* = object
    ## Zero-copy read-only view into a PostgreSQL `jsonb` value.
    ## Internal pointers are private to prevent accidental mutation or corruption.
    container: ptr JsonbContainer
    val: JsonbValue
    found: bool
    rawDatum: Datum

  PgJsonb* = JsonbView
    ## Preferred alias matching the `Pg*` naming convention across `datatypes`.

proc initJsonbView*(d: Datum): JsonbView =
  ## Wraps a PostgreSQL `jsonb` `Datum` as a zero-copy `JsonbView`.
  if d == Datum(0):
    return JsonbView(found: false, rawDatum: Datum(0))
  let jb = DatumGetJsonbP(d)
  if jb == nil:
    return JsonbView(found: false, rawDatum: Datum(0))
  result.container = addr jb.root
  result.found = true
  result.rawDatum = d
  result.val.`type` = jbvBinary
  result.val.val.binary.data = addr jb.root

proc isFound*(j: JsonbView): bool {.inline, noSideEffect, tags: [].} =
  ## Returns `true` when the key/index lookup resolved to an existing element.
  j.found

proc isNull*(j: JsonbView): bool {.inline, noSideEffect, tags: [].} =
  ## Returns `true` when the view is missing or represents JSON `null`.
  not j.found or j.val.`type` == jbvNull

proc `[]`*(j: JsonbView, key: string): JsonbView =
  ## Looks up `key` inside a JSONB object without materializing the document.
  if not j.found or j.container == nil:
    return JsonbView(found: false, rawDatum: Datum(0))

  var res: JsonbValue
  let ptrRes = getKeyJsonValueFromContainer(j.container, key.cstring, key.len.cint, addr res)
  if ptrRes == nil:
    return JsonbView(found: false, rawDatum: Datum(0))

  result.found = true
  result.val = res
  result.rawDatum = Datum(0)
  if res.`type` == jbvBinary:
    result.container = res.val.binary.data

proc `[]`*(j: JsonbView, idx: int): JsonbView =
  ## Looks up element `idx` inside a JSONB array, freeing PostgreSQL's
  ## allocated `JsonbValue` wrapper immediately after copying.
  if not j.found or j.container == nil or idx < 0:
    return JsonbView(found: false, rawDatum: Datum(0))

  let ptrRes = getIthJsonbValueFromContainer(j.container, idx.cuint)
  if ptrRes == nil:
    return JsonbView(found: false, rawDatum: Datum(0))

  let copied = ptrRes[]
  pfree(ptrRes)
  result.found = true
  result.val = copied
  result.rawDatum = Datum(0)
  if copied.`type` == jbvBinary:
    result.container = copied.val.binary.data

proc `{}`*(j: JsonbView, keys: varargs[string]): JsonbView =
  ## Navigates nested JSONB object keys (e.g. `doc{"user", "tier"}`).
  result = j
  for k in keys:
    result = result[k]
    if not result.found: return JsonbView(found: false, rawDatum: Datum(0))

proc hasKey*(j: JsonbView, key: string): bool {.inline.} =
  ## Returns `true` if `key` exists on the JSONB object.
  j[key].found

proc getStr*(j: JsonbView, default = ""): string =
  ## Extracts a JSON string value, returning `default` if absent or non-string.
  if not j.found or j.val.`type` != jbvString: return default
  let length = j.val.val.string.len
  if length <= 0: return ""
  result = newString(length)
  copyMem(addr result[0], j.val.val.string.val, length)

proc getFloat*(j: JsonbView, default = 0.0): float =
  ## Extracts a JSON number as `float64` via `PG_TRY`-guarded `numeric_float8`.
  ## Returns `default` on missing/non-numeric values or conversion errors.
  if not j.found: return default
  if j.val.`type` == jbvNumeric:
    if j.val.val.numeric == nil: return default
    var hadErr = false
    let v = pgx_jsonb_numeric_to_float8_safe(j.val.val.numeric, addr hadErr)
    return if hadErr: default else: v
  elif j.val.`type` == jbvString:
    try: return parseFloat(j.getStr()) except CatchableError: return default
  return default

proc getInt*(j: JsonbView, default = 0): int =
  ## Extracts a JSON number as 64-bit `int` via `PG_TRY`-guarded `numeric_int8`.
  ## Returns `default` on missing/non-numeric values, fractional truncation errors,
  ## or integer overflow.
  if not j.found: return default
  if j.val.`type` == jbvNumeric:
    if j.val.val.numeric == nil: return default
    var hadErr = false
    let v = pgx_jsonb_numeric_to_int64_safe(j.val.val.numeric, addr hadErr)
    return if hadErr: default else: int(v)
  elif j.val.`type` == jbvString:
    try: return parseInt(j.getStr()) except CatchableError: return default
  return default

proc getBool*(j: JsonbView, default = false): bool =
  ## Extracts a JSON boolean value, returning `default` if absent or non-boolean.
  if not j.found or j.val.`type` != jbvBool: return default
  return j.val.val.boolean

iterator items*(j: JsonbView): JsonbView =
  ## Iterates over elements of a JSONB array without materializing the full array.
  if j.found and j.container != nil:
    var it = JsonbIteratorInit(j.container)
    var val: JsonbValue
    try:
      let startTok = JsonbIteratorNext(addr it, addr val, true)
      if startTok == WJB_BEGIN_ARRAY:
        while true:
          let tok = JsonbIteratorNext(addr it, addr val, true)
          if tok == WJB_END_ARRAY or tok == WJB_DONE: break
          if tok in {WJB_ELEM, WJB_BEGIN_OBJECT, WJB_BEGIN_ARRAY}:
            var elem = JsonbView(found: true, val: val, rawDatum: Datum(0))
            if val.`type` == jbvBinary:
              elem.container = val.val.binary.data
            yield elem
    finally:
      while it != nil:
        discard JsonbIteratorNext(addr it, addr val, true)

# -----------------------------------------------------------------------------
# Binary Streaming Deserializer from JsonbContainer to JsonNode
# -----------------------------------------------------------------------------
proc parseContainer*(container: ptr JsonbContainer): JsonNode =
  ## Materializes a `JsonbContainer` into a mutable `std/json` `JsonNode`.
  if container == nil: return newJNull()
  var it = JsonbIteratorInit(container)
  var val: JsonbValue
  let startTok = JsonbIteratorNext(addr it, addr val, true)

  case startTok
  of WJB_BEGIN_OBJECT:
    result = newJObject()
    while true:
      var keyVal: JsonbValue
      let kTok = JsonbIteratorNext(addr it, addr keyVal, true)
      if kTok == WJB_END_OBJECT or kTok == WJB_DONE: break
      if kTok == WJB_KEY:
        let kLen = keyVal.val.string.len
        var kStr = newString(kLen)
        if kLen > 0: copyMem(addr kStr[0], keyVal.val.string.val, kLen)

        var vVal: JsonbValue
        let vTok = JsonbIteratorNext(addr it, addr vVal, true)
        case vTok
        of WJB_VALUE, WJB_BEGIN_OBJECT, WJB_BEGIN_ARRAY:
          case vVal.`type`
          of jbvNull: result[kStr] = newJNull()
          of jbvBool: result[kStr] = newJBool(vVal.val.boolean)
          of jbvNumeric:
            result[kStr] = numericToJsonNode(vVal.val.numeric)
          of jbvString:
            let sLen = vVal.val.string.len
            var s = newString(sLen)
            if sLen > 0: copyMem(addr s[0], vVal.val.string.val, sLen)
            result[kStr] = newJString(s)
          of jbvBinary:
            if vVal.val.binary.data != nil:
              result[kStr] = parseContainer(vVal.val.binary.data)
            else:
              result[kStr] = if vTok == WJB_BEGIN_ARRAY: newJArray() else: newJObject()
          else:
            result[kStr] = newJNull()
        else:
          result[kStr] = newJNull()

  of WJB_BEGIN_ARRAY:
    result = newJArray()
    while true:
      var elemVal: JsonbValue
      let eTok = JsonbIteratorNext(addr it, addr elemVal, true)
      if eTok == WJB_END_ARRAY or eTok == WJB_DONE: break
      case eTok
      of WJB_ELEM, WJB_BEGIN_OBJECT, WJB_BEGIN_ARRAY:
        case elemVal.`type`
        of jbvNull: result.add(newJNull())
        of jbvBool: result.add(newJBool(elemVal.val.boolean))
        of jbvNumeric:
          result.add(numericToJsonNode(elemVal.val.numeric))
        of jbvString:
          let sLen = elemVal.val.string.len
          var s = newString(sLen)
          if sLen > 0: copyMem(addr s[0], elemVal.val.string.val, sLen)
          result.add(newJString(s))
        of jbvBinary:
          if elemVal.val.binary.data != nil:
            result.add(parseContainer(elemVal.val.binary.data))
          else:
            result.add(if eTok == WJB_BEGIN_ARRAY: newJArray() else: newJObject())
        else:
          result.add(newJNull())
      else:
        discard

  of WJB_ELEM:
    case val.`type`
    of jbvNull: return newJNull()
    of jbvBool: return newJBool(val.val.boolean)
    of jbvNumeric:
      return numericToJsonNode(val.val.numeric)
    of jbvString:
      let sLen = val.val.string.len
      var s = newString(sLen)
      if sLen > 0: copyMem(addr s[0], val.val.string.val, sLen)
      return newJString(s)
    else:
      return newJNull()
  else:
    return newJNull()

proc toJsonNode*(j: JsonbView): JsonNode =
  ## Converts a `JsonbView` into a mutable `std/json` `JsonNode`.
  if not j.found or j.isNull: return newJNull()
  if j.val.`type` == jbvBinary:
    return parseContainer(j.val.val.binary.data)
  elif j.container != nil:
    return parseContainer(j.container)
  else:
    case j.val.`type`
    of jbvString: return newJString(j.getStr())
    of jbvNumeric:
      return numericToJsonNode(j.val.val.numeric)
    of jbvBool: return newJBool(j.getBool())
    else: return newJNull()

proc `$`*(j: JsonbView): string =
  if not j.found: return "null"
  return $j.toJsonNode()

# -----------------------------------------------------------------------------
# 4. Explicit Datum <-> JSONB Codecs & Templates
# -----------------------------------------------------------------------------
proc decodeJsonbView*(d: Datum): JsonbView {.inline, noSideEffect, tags: [].} =
  ## Wraps a raw PostgreSQL `jsonb` `Datum` in a zero-copy `JsonbView`.
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      initJsonbView(d)

proc decodeJsonNode*(x: Datum): JsonNode {.noSideEffect, tags: [].} =
  ## Decodes a raw PostgreSQL `jsonb` `Datum` into a mutable `std/json` `JsonNode`.
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      if x == Datum(0): return newJNull()
      return initJsonbView(x).toJsonNode()

proc encodeJsonNode*(j: JsonNode): Datum {.noSideEffect, raises: [ValueError], tags: [].} =
  ## Encodes a `std/json` `JsonNode` into a newly allocated PostgreSQL `jsonb` `Datum`.
  ## Guarded via `PG_TRY`/`PG_CATCH` so invalid JSONB inputs (e.g., `NaN`/`Infinity`
  ## or `\u0000`) raise Nim `ValueError` instead of `siglongjmp`ing past ARC locals.
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      var hadErr = false
      var errBuf: array[256, char]
      let jsonStr = if isNil(j) or j.kind == JNull: "null" else: $j
      let d = pgx_jsonb_in_safe(cstring(jsonStr), addr hadErr, cast[cstring](addr errBuf[0]), csize_t(errBuf.len))
      if hadErr:
        let msg = $cast[cstring](unsafeAddr errBuf[0])
        raise newException(ValueError, if msg.len > 0: msg else: "Invalid JSONB value")
      return d

proc encodeJsonbView*(j: JsonbView): Datum {.noSideEffect, tags: [].} =
  ## Returns the underlying `Datum` when `j` is backed by a backend datum, or encodes it otherwise.
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      if j.rawDatum != Datum(0):
        return j.rawDatum
      return encodeJsonNode(j.toJsonNode())

proc getJsonNode*(datum: Datum): JsonNode {.inline.} =
  ## Decodes a `jsonb` `Datum` into a `JsonNode`.
  decodeJsonNode(datum)
