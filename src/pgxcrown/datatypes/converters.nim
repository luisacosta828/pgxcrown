## Centralized Registry of Implicit Datatype Converters in **Pgxcrown**.
##
## Every implicit `converter` under `src/pgxcrown/datatypes/` is isolated in
## this single auditable module. All other datatype submodules (`datum`,
## `basic`, `strings`, `vector`, `bytea`, `uuid`, `temporal`, `numeric`,
## `jsonb`, `codec`, `arrays`, `heaptuples`) are **100% converter-free**.
##
## ## Converter Architecture Overview (78 total across Pgxcrown)
##
## 1. **Tier 1 — Zero-Copy View → Owned Bridges (4 converters, here):**
##    Active ergonomic bridges allowing user UDFs that take `PgText` /
##    `PgVector[T]` (or `Option` variants) to interoperate transparently with
##    `string` / `seq[T]`. Note: `toString` can occasionally cause UFCS
##    resolution against `string`-accepting procs (e.g. `query_builder.raw`).
## 2. **Tier 2 — Legacy `Datum ↔ Scalar / Name / CString` (32 converters, here):**
##    Retained for backward compatibility with older low-level extensions and
##    tests. Prefer explicit `DatumGet*` / `*GetDatum` or `codec.fromDatum` /
##    `codec.toDatum`. Scheduled for opt-in/deprecation in Commit 4.
## 3. **Tier 3 — Legacy `Datum ↔ String / CString` (3 converters, here, high-risk):**
##    `DatumToNimString` detoasts and copies via `TextDatumGetCString` + `pfree`,
##    `StringToDatum` allocates a PostgreSQL `text` datum, and
##    `CstringToNimString` copies arbitrary `cstring` pointers. Scheduled for
##    opt-in/deprecation in Commit 4.
## 4. **Tier 4 — Legacy `Datum ↔ JSONB` (4 converters, here, conflict hazard):**
##    Compete with `Datum` scalar converters when `JsonNode` / `JsonbView` and
##    `Datum` appear in overloaded expressions. Internal modules use explicit
##    `decodeJsonNode` / `encodeJsonNode` / `decodeJsonbView` / `encodeJsonbView`
##    from `datatypes/jsonb`. Scheduled for opt-in/deprecation in Commit 4.
## 5. **QueryBuilder SQL DSL Converters (35 converters, outside this module):**
##    22 `toQueryParam` + 4 `toOrderExpr` in `pgxcrown/query_builder`, plus
##    9 `Pg*` `toQueryParam` bridges in `pgxcrown.nim`. These belong strictly
##    to the SQL DSL layer rather than raw PostgreSQL `Datum` conversion.
##
## .. code-block:: nim
##   import pgxcrown/datatypes/codec
##   # Preferred converter-free API:
##   # let d = toDatum(42'i64)
##   # let n = fromDatum[int64](d)

import std/[options, json]
import datum
import ../private/pg_abi
import basic
import strings
import vector
import jsonb

# =============================================================================
# Tier 1 — Zero-Copy View -> Owned Bridges (4 converters, active)
# =============================================================================

converter toString*(t: PgText): string {.inline, noSideEffect, tags: [].} =
  ## Implicitly copies a zero-copy `PgText` view into an owned `string`.
  t.toOwned()

converter optPgTextToOptString*(o: Option[PgText]): Option[string] {.inline, noSideEffect, tags: [].} =
  ## Converts `Option[PgText]` parameters into `Option[string]` for inter-UDF
  ## and return compatibility.
  if o.isSome: some(o.get.toOwned())
  else: none(string)

converter toSeq*[T](v: PgVector[T]): seq[T] {.inline, noSideEffect, tags: [].} =
  ## Implicitly copies a read-only `PgVector[T]` view into an owned `seq[T]`.
  toSeqImpl(v)

converter optPgVectorToOptSeq*[T](o: Option[PgVector[T]]): Option[seq[T]] {.inline, noSideEffect, tags: [].} =
  ## Converts `Option[PgVector[T]]` into `Option[seq[T]]` for inter-UDF
  ## compatibility.
  if o.isSome: some(toSeqImpl(o.get))
  else: none(seq[T])

# =============================================================================
# Tier 2 — Legacy Datum <-> Scalar / Name / CString (32 converters)
#
# Deprecated direction: prefer `codec.fromDatum[T]` / `codec.toDatum` or
# explicit `DatumGet*` / `*GetDatum` helpers.
# =============================================================================

converter DatumToObjectId*(x: Datum): Oid = DatumGetObjectId(x)
converter DatumToInt64*(x: Datum): int64 = DatumGetInt64(x)
converter DatumToInt32*(x: Datum): int32 = DatumGetInt32(x)
converter DatumToInt*(x: Datum): int = int(DatumGetInt64(x))
converter DatumToInt16*(x: Datum): int16 = DatumGetInt16(x)
converter DatumToInt8*(x: Datum): int8 = DatumGetInt8(x)
converter DatumToUInt64*(x: Datum): uint64 = DatumGetUInt64(x)
converter DatumToUInt*(x: Datum): uint = uint(DatumGetUInt64(x))
converter DatumToUInt16*(x: Datum): uint16 = DatumGetUInt16(x)
converter DatumToUInt8*(x: Datum): uint8 = DatumGetUInt8(x)
converter DatumToChar*(x: Datum): cchar = DatumGetChar(x)
converter DatumToBool*(x: Datum): bool = DatumGetBool(x)
converter DatumToFloat4*(x: Datum): float32 = DatumGetFloat4(x)
converter DatumToFloat8*(x: Datum): float64 = DatumGetFloat8(x)
converter DatumToCString*(x: Datum): cstring = DatumGetCString(x)
converter DatumToName*(x: Datum): Name = DatumGetName(x)

converter ObjectIdToDatum*(value: Oid): Datum = ObjectIdGetDatum(value)
converter Int64ToDatum*(value: int64): Datum = Int64GetDatum(value)
converter Int32ToDatum*(value: int32): Datum = Int32GetDatum(value)
converter IntToDatum*(value: int): Datum = Int64GetDatum(int64(value))
converter Int16ToDatum*(value: int16): Datum = Int16GetDatum(value)
converter Int8ToDatum*(value: int8): Datum = Int8GetDatum(value)
converter UInt64ToDatum*(value: uint64): Datum = UInt64GetDatum(value)
converter UIntToDatum*(value: uint): Datum = UInt64GetDatum(uint64(value))
converter UInt16ToDatum*(value: uint16): Datum = UInt16GetDatum(value)
converter UInt8ToDatum*(value: uint8): Datum = UInt8GetDatum(value)
converter CharToDatum*(value: cchar): Datum = CharGetDatum(value)
converter BoolToDatum*(value: bool): Datum = BoolGetDatum(value)
converter Float4ToDatum*(value: float32): Datum = Float4GetDatum(value)
converter Float8ToDatum*(value: float64): Datum = Float8GetDatum(value)
converter CStringToDatum*(value: cstring): Datum = CStringGetDatum(value)
converter NameToDatum*(value: Name): Datum = NameGetDatum(value)

# =============================================================================
# Tier 3 — Legacy Datum <-> String / CString (3 converters, high-risk)
#
# Performs heap copies / `palloc` allocations implicitly.
# =============================================================================

converter DatumToNimString*(x: Datum): string =
  ## Implicitly detoasts a `text` `Datum` into an owned Nim `string` (returns
  ## `""` for `Datum(0)`) and frees the temporary C buffer with `pfree`.
  if x == Datum(0):
    return ""
  let cs = TextDatumGetCString(x)
  if cs != nil:
    result = $cs
    pfree(cs)
  else:
    result = ""

converter CstringToNimString*(value: cstring): string =
  ## Implicitly copies a C string into an owned Nim `string` (`""` for `nil`).
  if value == nil: "" else: $value

converter StringToDatum*(value: string): Datum =
  ## Implicitly allocates a PostgreSQL `text` `Datum` from a Nim `string`.
  CStringGetTextDatum(cstring(value))

# =============================================================================
# Tier 4 — Legacy Datum <-> JSONB (4 converters, conflict hazard)
#
# Competes with Tier 2/3 converters in ambiguous `Datum` expressions.
# Prefer explicit `decodeJsonbView`, `decodeJsonNode`, `encodeJsonNode`, and
# `encodeJsonbView` from `pgxcrown/datatypes/jsonb`.
# =============================================================================

converter DatumToJsonbView*(d: Datum): JsonbView {.inline, noSideEffect, tags: [].} =
  ## Implicitly wraps a `jsonb` `Datum` in a zero-copy `JsonbView`.
  decodeJsonbView(d)

converter DatumToJsonNode*(x: Datum): JsonNode {.noSideEffect, tags: [].} =
  ## Implicitly decodes a `jsonb` `Datum` into a mutable `JsonNode`.
  decodeJsonNode(x)

converter JsonNodeToDatum*(j: JsonNode): Datum {.noSideEffect, tags: [].} =
  ## Implicitly encodes a `JsonNode` into a newly allocated `jsonb` `Datum`.
  encodeJsonNode(j)

converter JsonbViewToDatum*(j: JsonbView): Datum {.noSideEffect, tags: [].} =
  ## Implicitly returns the backing `Datum` of `j` or encodes it as `jsonb`.
  encodeJsonbView(j)
