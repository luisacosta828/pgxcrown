## ============================================================================
## Lesson 04: Rich Binary Data Types & JSONB
## ============================================================================
## Builds on : Lesson 03 (03_enums_composites_and_arrays)
## Teaches   : Native binary FFI types — `JsonNode` (`jsonb`), 16-byte POD
##             `PgUuid`, NUL-safe zero-copy `PgBytea`, kernel-guarded
##             arbitrary-precision `PgNumeric`, and microsecond temporal types
##             (`PgDate`, `PgTimestamp`, `PgTimestampTz`, `PgInterval`).
## Next      : Lesson 05 (05_custom_base_type)
## ============================================================================

import pgxcrown
import std/[json, options, strutils]

proc ex04_json_tag*(payload: JsonNode, tag: string = "verified"): JsonNode =
  ## `JsonNode` bridges directly to PostgreSQL binary `jsonb` (not text JSON).
  result = payload.copy()
  result["status"] = %tag
  result["field_count"] = %(payload.len + 1)

proc ex04_json_get*(doc: JsonNode, key: string): Option[string] =
  ## Combine `JsonNode` with `Option[string]` to return SQL `NULL` when missing.
  if doc.kind == JObject and doc.hasKey(key) and doc[key].kind == JString:
    return some(doc[key].getStr)
  none(string)

proc ex04_uuid_info*(u: PgUuid): string {.immutable, parallelSafe.} =
  ## `PgUuid` is a native 16-byte POD value with RFC version/variant accessors.
  "ver=" & $u.version() & ",var=" & $u.variant() & ",str=" & $u

proc ex04_bytea_stats*(b: PgBytea): string {.immutable, parallelSafe.} =
  ## `PgBytea` is a zero-copy, NUL-byte-safe view over PostgreSQL `bytea`.
  var nuls = 0
  var xorSum = 0'u8
  for item in b:
    if item == 0x00'u8:
      inc nuls
    xorSum = xorSum xor item
  "len=" & $b.len & ",nuls=" & $nuls & ",xor=" & toHex(xorSum, 2).toLowerAscii() & ",hex=" & $b

proc ex04_bytea_xor*(b: PgBytea, mask: int32 = 255): PgBytea {.immutable, parallelSafe.} =
  ## `toPgBytea` wraps owned bytes into a PostgreSQL `bytea` Datum.
  let m = byte(mask and 0xff'i32)
  var outBytes = newSeq[byte](b.len)
  for i in 0 ..< b.len:
    outBytes[i] = b[i] xor m
  toPgBytea(outBytes)

proc ex04_numeric_total*(price: PgNumeric, qty: PgNumeric, taxRate: PgNumeric): PgNumeric {.immutable, parallelSafe.} =
  ## `PgNumeric` delegates arithmetic and rounding to PostgreSQL's own numeric
  ## kernel functions, guarded by `PG_TRY`/`PG_CATCH` boundaries.
  let factor = pgNumeric("1") + taxRate
  (price * qty * factor).round(2)

proc ex04_date_shift*(d: PgDate, delta: int32): PgDate {.immutable, parallelSafe.} =
  ## `PgDate` uses PostgreSQL's Julian day representation; `+ delta` shifts days.
  d + delta

proc ex04_ts_add_seconds*(ts: PgTimestamp, secs: int64): PgTimestamp {.immutable, parallelSafe.} =
  ## `PgTimestamp` stores microsecond precision (`UsecsPerSec = 1_000_000`).
  ts.addUsecs(secs * UsecsPerSec)

proc ex04_tstz_norm_utc*(ts: PgTimestampTz): PgTimestampTz {.immutable, parallelSafe.} =
  ## `PgTimestampTz` bridges to Nim's `std/times.Time` while preserving infinity.
  if not ts.isFinite():
    return ts
  ts.toTime().toPgTimestampTz()

proc ex04_interval_add_us*(iv: PgInterval, extraUs: int64): PgInterval {.immutable, parallelSafe.} =
  ## `PgInterval` supports direct microsecond arithmetic with PostgreSQL `interval`.
  iv + initPgInterval(microseconds = extraUs)
