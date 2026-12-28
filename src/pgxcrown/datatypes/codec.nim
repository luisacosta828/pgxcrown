## Unified, converter-free PostgreSQL type codec built on Nim 2.4.0 `concept`,
## `mixin`, and `distinct` dispatch.
##
## Single source of truth for:
## - SQL type names (`pgSqlType`) and PostgreSQL OIDs (`pgOid`, `pgArrayOid`)
## - Array element binary layout metadata (`pgElemMeta`)
## - Ownership tracking for `pfree` after `construct_array` / `heap_form_tuple`
##   (`pgDatumNeedsFree`, `toDatumTracked`)
## - Bidirectional `Datum` encoding/decoding (`toDatum`, `fromDatum`, `cloneInCtx`)
## - Enum/catalog helpers (`sqlTypeNameFor`, `oidToEnum`, `enumToDatum`)
## - Compile-time contracts (`PgEncodable`, `PgDecodable`, `PgCodec`, `PgArrayElem`)
##
## ## Numeric Width Contract (64-bit Unified)
## - `int` / `uint` -> `bigint` (`INT8OID`, 8 bytes, pass-by-value, `'d'` align)
## - `float` -> `double precision` (`FLOAT8OID`, 8 bytes, pass-by-value, `'d'` align)
## - Explicit 32-bit: `int32` -> `integer` (`INT4OID`), `uint32` / `Oid` -> `oid` (`OIDOID`),
##   `float32` -> `real` (`FLOAT4OID`).
##
## ## Plugin Extensibility
## Custom types (including `distinct` and `object` types) automatically integrate
## by exporting `pgxSqlType`, `pgxToDatum`, and `pgxFromDatum`.
##
## .. code-block:: nim
##   import pgxcrown/datatypes/codec
##   static:
##     assert int is PgCodec
##     assert int32 is PgArrayElem
##   assert pgSqlType[int]() == "bigint"
##   assert pgOid[int]() == INT8OID

import std/[json, options, strutils, typetraits]
import datum
import ../private/pg_abi
import basic
import strings
import bytea
import uuid
import temporal
import numeric
import jsonb

export PgElemMeta, initPgElemMeta

# =============================================================================
# 1. Enum & Type-Name Helpers (Single Source of Truth)
# =============================================================================

proc sqlTypeNameFor*[T](): string {.inline, noSideEffect, tags: [].} =
  ## Returns the unqualified Nim type name matching SQL `CREATE TYPE` declarations.
  let raw = typetraits.name(T)
  if "." in raw: raw.split('.')[^1] else: raw

proc oidToEnum*[E: enum](oid: Oid): E {.noSideEffect, raises: [ValueError], tags: [].} =
  ## Converts a PostgreSQL `pg_enum.oid` value to its corresponding Nim enum value.
  if oid == 0.Oid:
    return default(E)
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      let cs = pgx_enum_oid_to_label(oid)
      if cs == nil:
        raise newException(ValueError,
          "Unknown PostgreSQL enum OID " & $uint32(oid) & " for enum " & sqlTypeNameFor[E]())
      let label = $cs
      pfree(cast[pointer](cs))
      parseEnum[E](label)

proc enumToDatum*[E: enum](val: E): Datum {.noSideEffect, raises: [ValueError], tags: [].} =
  ## Resolves a Nim enum value to its PostgreSQL `pg_enum.oid` `Datum` via catalog lookup.
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      let tname = sqlTypeNameFor[E]()
      let label = $val
      let oid = pgx_enum_label_to_oid(cstring(tname), cstring(label))
      if oid == 0.Oid:
        raise newException(ValueError,
          "PostgreSQL enum type/value not found for " & tname & "." & label)
      ObjectIdGetDatum(oid)

# =============================================================================
# 2. Type Metadata: SQL Name, OID, Array OID, Element Layout, Free Tracking
# =============================================================================

proc pgSqlType*[T](_: typedesc[T]): string {.noSideEffect, tags: [].} =
  ## Returns the canonical PostgreSQL SQL type name for `T`.
  ## Respects plugin-defined `pgxSqlType(_: typedesc[T])` overrides first.
  mixin pgxSqlType
  when compiles(pgxSqlType(T)):
    {.cast(noSideEffect).}:
      {.cast(tags: []).}:
        pgxSqlType(T)
  elif T is bool: "boolean"
  elif T is int8 or T is uint8 or T is char or T is cchar: "char"
  elif T is int16 or T is cshort or T is uint16: "smallint"
  elif T is int32 or T is cint: "integer"
  elif T is int64 or T is clonglong or T is int or T is uint64 or T is uint: "bigint"
  elif T is uint32 or T is cuint: "oid"
  elif T is float32 or T is cfloat: "real"
  elif T is float64 or T is float or T is cdouble: "double precision"
  elif T is string or T is cstring or T is PgText: "text"
  elif T is PgBytea: "bytea"
  elif T is PgUuid: "uuid"
  elif T is PgDate: "date"
  elif T is PgTimestamp: "timestamp"
  elif T is PgTimestampTz: "timestamptz"
  elif T is PgInterval: "interval"
  elif T is PgNumeric: "numeric"
  elif T is JsonNode or T is JsonbView: "jsonb"
  elif T is Option:
    pgSqlType(typeof(default(T).get))
  elif T is seq:
    pgSqlType(typeof(default(T)[0])) & "[]"
  elif T is distinct:
    pgSqlType(distinctBase(T))
  elif T is enum or T is object or T is tuple:
    sqlTypeNameFor[T]()
  else:
    "text"

proc pgSqlType*[T](): string {.inline, noSideEffect, tags: [].} =
  ## Convenience zero-argument overload delegating to `pgSqlType(T)`.
  pgSqlType(T)

proc pgArrayOid*[T](_: typedesc[T]): Oid {.noSideEffect, tags: [].} =
  ## Returns the PostgreSQL array type `Oid` for arrays whose element type is `T`.
  mixin pgxArrayOid
  when compiles(pgxArrayOid(T)):
    {.cast(noSideEffect).}:
      {.cast(tags: []).}:
        pgxArrayOid(T)
  elif T is bool: BOOLARRAYOID
  elif T is int16 or T is cshort or T is uint16: INT2ARRAYOID
  elif T is int32 or T is cint: INT4ARRAYOID
  elif T is int64 or T is clonglong or T is int or T is uint64 or T is uint: INT8ARRAYOID
  elif T is uint32 or T is cuint: OIDARRAYOID
  elif T is float32 or T is cfloat: FLOAT4ARRAYOID
  elif T is float64 or T is float or T is cdouble: FLOAT8ARRAYOID
  elif T is PgBytea: BYTEAARRAYOID
  elif T is PgDate: DATEARRAYOID
  elif T is PgTimestamp: TIMESTAMPARRAYOID
  elif T is PgTimestampTz: TIMESTAMPTZARRAYOID
  elif T is PgInterval: INTERVALARRAYOID
  elif T is PgNumeric: NUMERICARRAYOID
  elif T is PgUuid: UUIDARRAYOID
  elif T is JsonNode or T is JsonbView: JSONBARRAYOID
  elif T is enum:
    {.cast(noSideEffect).}:
      {.cast(tags: []).}:
        let elemOid = pgx_lookup_type_oid(cstring(sqlTypeNameFor[T]()))
        let arrOid = pgx_get_array_type_oid(elemOid)
        if arrOid != 0.Oid: arrOid else: RECORDARRAYOID
  elif T is distinct:
    pgArrayOid(distinctBase(T))
  else:
    TEXTARRAYOID

proc pgArrayOid*[T](): Oid {.inline, noSideEffect, tags: [].} =
  ## Convenience zero-argument overload delegating to `pgArrayOid(T)`.
  pgArrayOid(T)

proc pgOid*[T](_: typedesc[T]): Oid {.noSideEffect, tags: [].} =
  ## Returns the canonical PostgreSQL scalar (or array/composite) `Oid` for `T`.
  mixin pgxSqlType, pgxOid
  when compiles(pgxOid(T)):
    {.cast(noSideEffect).}:
      {.cast(tags: []).}:
        pgxOid(T)
  elif T is bool: BOOLOID
  elif T is int8 or T is uint8 or T is char or T is cchar: CHAROID
  elif T is int16 or T is cshort or T is uint16: INT2OID
  elif T is int32 or T is cint: INT4OID
  elif T is int64 or T is clonglong or T is int or T is uint64 or T is uint: INT8OID
  elif T is uint32 or T is cuint: OIDOID
  elif T is float32 or T is cfloat: FLOAT4OID
  elif T is float64 or T is float or T is cdouble: FLOAT8OID
  elif T is string or T is cstring or T is PgText: TEXTOID
  elif T is PgBytea: BYTEAOID
  elif T is PgUuid: UUIDOID
  elif T is PgDate: DATEOID
  elif T is PgTimestamp: TIMESTAMPOID
  elif T is PgTimestampTz: TIMESTAMPTZOID
  elif T is PgInterval: INTERVALOID
  elif T is PgNumeric: NUMERICOID
  elif T is JsonNode or T is JsonbView: JSONBOID
  elif T is enum:
    {.cast(noSideEffect).}:
      {.cast(tags: []).}:
        let enumOid = pgx_lookup_type_oid(cstring(sqlTypeNameFor[T]()))
        if enumOid != 0.Oid: enumOid else: TEXTOID
  elif T is distinct:
    when compiles(pgxSqlType(T)):
      {.cast(noSideEffect).}:
        {.cast(tags: []).}:
          let looked = pgx_lookup_type_oid(cstring(pgxSqlType(T)))
          if looked != 0.Oid: looked else: pgOid(distinctBase(T))
    else:
      pgOid(distinctBase(T))
  elif T is Option:
    pgOid(typeof(default(T).get))
  elif T is seq:
    pgArrayOid(typeof(default(T)[0]))
  elif T is object or T is tuple:
    when compiles(pgxSqlType(T)):
      {.cast(noSideEffect).}:
        {.cast(tags: []).}:
          let looked = pgx_lookup_type_oid(cstring(pgxSqlType(T)))
          if looked != 0.Oid: looked else: RECORDOID
    else:
      {.cast(noSideEffect).}:
        {.cast(tags: []).}:
          let looked = pgx_lookup_type_oid(cstring(sqlTypeNameFor[T]()))
          if looked != 0.Oid: looked else: RECORDOID
  else:
    TEXTOID

proc pgOid*[T](): Oid {.inline, noSideEffect, tags: [].} =
  ## Convenience zero-argument overload delegating to `pgOid(T)`.
  pgOid(T)

proc pgElemMeta*[T](_: typedesc[T]): PgElemMeta {.noSideEffect, tags: [].} =
  ## Returns the canonical PostgreSQL array element layout descriptor
  ## `(oid, len, byVal, align)` for `construct_array` / `deconstruct_array`.
  mixin pgxElemMeta
  when compiles(pgxElemMeta(T)):
    {.cast(noSideEffect).}:
      {.cast(tags: []).}:
        pgxElemMeta(T)
  elif T is bool: initPgElemMeta(BOOLOID, 1'i32, true, 'c'.cchar)
  elif T is int8 or T is uint8 or T is char or T is cchar: initPgElemMeta(CHAROID, 1'i32, true, 'c'.cchar)
  elif T is int16 or T is cshort or T is uint16: initPgElemMeta(INT2OID, 2'i32, true, 's'.cchar)
  elif T is int32 or T is cint: initPgElemMeta(INT4OID, 4'i32, true, 'i'.cchar)
  elif T is int64 or T is clonglong or T is int or T is uint64 or T is uint: initPgElemMeta(INT8OID, 8'i32, true, 'd'.cchar)
  elif T is uint32 or T is cuint: initPgElemMeta(OIDOID, 4'i32, true, 'i'.cchar)
  elif T is float32 or T is cfloat: initPgElemMeta(FLOAT4OID, 4'i32, true, 'i'.cchar)
  elif T is float64 or T is float or T is cdouble: initPgElemMeta(FLOAT8OID, 8'i32, true, 'd'.cchar)
  elif T is PgBytea: initPgElemMeta(BYTEAOID, -1'i32, false, 'i'.cchar)
  elif T is PgUuid: initPgElemMeta(UUIDOID, 16'i32, false, 'c'.cchar)
  elif T is PgDate: initPgElemMeta(DATEOID, 4'i32, true, 'i'.cchar)
  elif T is PgTimestamp: initPgElemMeta(TIMESTAMPOID, 8'i32, true, 'd'.cchar)
  elif T is PgTimestampTz: initPgElemMeta(TIMESTAMPTZOID, 8'i32, true, 'd'.cchar)
  elif T is PgInterval: initPgElemMeta(INTERVALOID, 16'i32, false, 'd'.cchar)
  elif T is PgNumeric: initPgElemMeta(NUMERICOID, -1'i32, false, 'i'.cchar)
  elif T is JsonNode or T is JsonbView: initPgElemMeta(JSONBOID, -1'i32, false, 'i'.cchar)
  elif T is enum:
    {.cast(noSideEffect).}:
      {.cast(tags: []).}:
        initPgElemMeta(pgx_lookup_type_oid(cstring(sqlTypeNameFor[T]())), 4'i32, true, 'i'.cchar)
  elif T is distinct:
    pgElemMeta(distinctBase(T))
  else:
    initPgElemMeta(TEXTOID, -1'i32, false, 'i'.cchar)

proc pgElemMeta*[T](): PgElemMeta {.inline, noSideEffect, tags: [].} =
  ## Convenience zero-argument overload delegating to `pgElemMeta(T)`.
  pgElemMeta(T)

proc pgDatumNeedsFree*[T](_: typedesc[T]): bool {.inline, noSideEffect, tags: [].} =
  ## Returns `true` when `toDatum(val: T)` always allocates a fresh backend
  ## buffer that can be safely freed with `pfree` immediately after copying
  ## into an array or tuple (`construct_array` / `heap_form_tuple`).
  ##
  ## Conservative defaults:
  ## - Plugin types implementing `pgxToDatum` return `false` because the plugin
  ##   owns its allocation semantics.
  ## - `PgNumeric` and `JsonbView` return `false` because they may return a
  ##   borrowed backend `Datum`.
  mixin pgxToDatum
  when compiles(pgxToDatum(default(T))):
    false
  elif T is string or T is cstring or T is PgText or T is PgBytea or
       T is PgUuid or T is PgInterval or T is JsonNode:
    true
  elif T is distinct:
    pgDatumNeedsFree(distinctBase(T))
  else:
    false

proc pgDatumNeedsFree*[T](): bool {.inline, noSideEffect, tags: [].} =
  ## Convenience zero-argument overload delegating to `pgDatumNeedsFree(T)`.
  pgDatumNeedsFree(T)

# =============================================================================
# 3. Bidirectional Datum Codecs (`fromDatum`, `toDatum`, `toDatumTracked`, `cloneInCtx`)
# =============================================================================

proc fromDatum*[T](_: typedesc[T], d: Datum): T {.noSideEffect, tags: [].} =
  ## Decodes a raw PostgreSQL `Datum` into a typed Nim value `T`.
  ## Respects plugin-defined `pgxFromDatum` overrides first.
  mixin pgxFromDatum
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      when compiles(pgxFromDatum(T, d)):
        pgxFromDatum(T, d)
      elif compiles(pgxFromDatum(d, T)):
        pgxFromDatum(d, T)
      elif T is Datum:
        d
      elif T is bool:
        DatumGetBool(d)
      elif T is int8:
        DatumGetInt8(d)
      elif T is uint8:
        DatumGetUInt8(d)
      elif T is int16 or T is cshort:
        T(DatumGetInt16(d))
      elif T is uint16:
        DatumGetUInt16(d)
      elif T is int32 or T is cint:
        T(DatumGetInt32(d))
      elif T is int64 or T is clonglong or T is int:
        T(DatumGetInt64(d))
      elif T is uint64 or T is uint:
        T(DatumGetUInt64(d))
      elif T is uint32 or T is cuint:
        T(DatumGetObjectId(d))
      elif T is float32 or T is cfloat:
        T(DatumGetFloat4(d))
      elif T is float64 or T is float or T is cdouble:
        T(DatumGetFloat8(d))
      elif T is char or T is cchar:
        T(DatumGetChar(d))
      elif T is PgText:
        if d == Datum(0): default(T) else: getPgText(d)
      elif T is PgBytea:
        if d == Datum(0): default(T) else: getPgBytea(d)
      elif T is PgUuid:
        if d == Datum(0): default(T) else: getPgUuid(d)
      elif T is PgDate:
        getPgDate(d)
      elif T is PgTimestamp:
        getPgTimestamp(d)
      elif T is PgTimestampTz:
        getPgTimestampTz(d)
      elif T is PgInterval:
        if d == Datum(0): default(T) else: getPgInterval(d)
      elif T is PgNumeric:
        if d == Datum(0): default(T) else: getPgNumeric(d)
      elif T is JsonNode:
        if d == Datum(0): newJNull() else: decodeJsonNode(d)
      elif T is JsonbView:
        decodeJsonbView(d)
      elif T is enum:
        oidToEnum[T](DatumGetObjectId(d))
      elif T is distinct:
        T(fromDatum(distinctBase(T), d))
      elif T is string:
        if d == Datum(0):
          ""
        else:
          let cs = TextDatumGetCString(d)
          if cs != nil:
            let s = $cs
            pfree(cs)
            s
          else:
            ""
      elif T is cstring:
        DatumGetCString(d)
      else:
        {.error: "No pgxcrown codec defined for type " & typetraits.name(T) &
                 "; export pgxFromDatum/pgxToDatum/pgxSqlType for custom types.".}

proc fromDatum*[T](d: Datum): T {.inline, noSideEffect, tags: [].} =
  ## Convenience overload `fromDatum[T](d)` delegating to `fromDatum(T, d)`.
  fromDatum(T, d)

proc toDatum*[T](val: T): Datum {.noSideEffect, tags: [].} =
  ## Encodes a typed Nim value `val: T` into a PostgreSQL `Datum`.
  ## Respects plugin-defined `pgxToDatum` overrides first.
  mixin pgxToDatum
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      when compiles(pgxToDatum(val)):
        pgxToDatum(val)
      elif T is Datum:
        val
      elif T is bool:
        BoolGetDatum(val)
      elif T is int8:
        Int8GetDatum(val)
      elif T is uint8:
        UInt8GetDatum(val)
      elif T is int16 or T is cshort:
        Int16GetDatum(int16(val))
      elif T is uint16:
        UInt16GetDatum(val)
      elif T is int32 or T is cint:
        Int32GetDatum(int32(val))
      elif T is int64 or T is clonglong or T is int:
        Int64GetDatum(int64(val))
      elif T is uint64 or T is uint:
        UInt64GetDatum(uint64(val))
      elif T is uint32 or T is cuint:
        ObjectIdGetDatum(Oid(val))
      elif T is float32 or T is cfloat:
        Float4GetDatum(float32(val))
      elif T is float64 or T is float or T is cdouble:
        Float8GetDatum(float64(val))
      elif T is char or T is cchar:
        CharGetDatum(cchar(val))
      elif T is string:
        CStringGetTextDatum(cstring(val))
      elif T is cstring:
        CStringGetTextDatum(val)
      elif T is PgText:
        returnPgText(val)
      elif T is PgBytea:
        returnPgBytea(val)
      elif T is PgUuid:
        returnPgUuid(val)
      elif T is PgDate:
        returnPgDate(val)
      elif T is PgTimestamp:
        returnPgTimestamp(val)
      elif T is PgTimestampTz:
        returnPgTimestampTz(val)
      elif T is PgInterval:
        returnPgInterval(val)
      elif T is PgNumeric:
        returnPgNumeric(val)
      elif T is JsonNode:
        encodeJsonNode(val)
      elif T is JsonbView:
        encodeJsonbView(val)
      elif T is enum:
        enumToDatum(val)
      elif T is distinct:
        toDatum(distinctBase(T)(val))
      else:
        {.error: "No pgxcrown codec defined for type " & typetraits.name(T) &
                 "; export pgxToDatum/pgxFromDatum/pgxSqlType for custom types.".}

proc toDatumTracked*[T](val: T, needFree: var bool): Datum {.inline, noSideEffect, tags: [].} =
  ## Encodes `val` to a `Datum` and sets `needFree` to `pgDatumNeedsFree(T)`.
  needFree = pgDatumNeedsFree(T)
  toDatum(val)

proc cloneInCtx*[T](val: T, targetCtx: pointer): Datum {.noSideEffect, tags: [].} =
  ## Encodes `val` inside PostgreSQL memory context `targetCtx` (for example
  ## `multi_call_memory_ctx`) and restores the previous context on exit.
  ## When `targetCtx` is `nil`, encodes directly in the current context.
  if targetCtx == nil:
    return toDatum(val)
  {.cast(noSideEffect).}:
    {.cast(tags: []).}:
      let oldCtx = pg_abi.MemoryContextSwitchTo(targetCtx)
      try:
        toDatum(val)
      finally:
        if oldCtx != nil:
          discard pg_abi.MemoryContextSwitchTo(oldCtx)

# =============================================================================
# 4. Nim 2.4.0 Compile-Time Concepts
# =============================================================================

type
  PgEncodable* = concept
    ## Any type that can be serialized to a PostgreSQL `Datum` via `toDatum`.
    proc toDatum(x: Self): Datum

  PgDecodable* = concept
    ## Any type that can be deserialized from a PostgreSQL `Datum` via `fromDatum`.
    proc fromDatum(t: typedesc[Self], d: Datum): Self

  PgCodec* = concept
    ## Complete bidirectional PostgreSQL codec contract.
    proc toDatum(x: Self): Datum
    proc fromDatum(t: typedesc[Self], d: Datum): Self
    proc pgSqlType(t: typedesc[Self]): string
    proc pgOid(t: typedesc[Self]): Oid

  PgArrayElem* = concept
    ## Any type usable as an element of a PostgreSQL array via `fromPgArray` / `toPgArray`.
    proc toDatum(x: Self): Datum
    proc fromDatum(t: typedesc[Self], d: Datum): Self
    proc pgElemMeta(t: typedesc[Self]): PgElemMeta
