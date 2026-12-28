## Core PostgreSQL `Datum`, `Oid`, canonical type OID constants, and array
## element layout metadata.
##
## This module is intentionally **converter-free** and contains **zero C FFI
## procedures** so both the extension runtime and pure-Nim L0 layers can share
## canonical type identities without pulling in PostgreSQL runtime macros or
## implicit `Datum` conversions.

{.push header: "postgres.h".}

type
  Datum* {.importc: "Datum".} = distinct uint64
    ## Opaque 64-bit PostgreSQL value representation (`Datum`).
    ##
    ## Defined as `distinct uint64` so raw `Datum` values cannot be confused
    ## with integers, pointers, or booleans via implicit conversions.

  Oid* {.importc: "Oid".} = cuint
    ## PostgreSQL object identifier (`Oid`).

{.pop.}

const NullDatum* = Datum(0)
  ## Sentinel zero `Datum` used for SQL `NULL` (paired with `isnull = true`).

proc `==`*(a, b: Datum): bool {.borrow.}
  ## Bitwise equality comparison between two raw `Datum` values.

proc `$`*(d: Datum): string {.inline, noSideEffect, tags: [].} =
  ## Decimal string representation of the underlying 64-bit `Datum` bits.
  $uint64(d)

proc isZero*(d: Datum): bool {.inline, noSideEffect, tags: [].} =
  ## Returns `true` when the raw `Datum` bit pattern is zero.
  uint64(d) == 0'u64

# -----------------------------------------------------------------------------
# Canonical PostgreSQL Built-in Scalar Type OIDs
# -----------------------------------------------------------------------------

const
  BOOLOID*: Oid = 16.Oid
  BYTEAOID*: Oid = 17.Oid
  CHAROID*: Oid = 18.Oid
  NAMEOID*: Oid = 19.Oid
  INT8OID*: Oid = 20.Oid
  INT2OID*: Oid = 21.Oid
  INT4OID*: Oid = 23.Oid
  REGPROCOID*: Oid = 24.Oid
  TEXTOID*: Oid = 25.Oid
  OIDOID*: Oid = 26.Oid
  JSONOID*: Oid = 114.Oid
  FLOAT4OID*: Oid = 700.Oid
  FLOAT8OID*: Oid = 701.Oid
  UNKNOWNOID*: Oid = 705.Oid
  BPCHAROID*: Oid = 1042.Oid
  VARCHAROID*: Oid = 1043.Oid
  DATEOID*: Oid = 1082.Oid
  TIMESTAMPOID*: Oid = 1114.Oid
  TIMESTAMPTZOID*: Oid = 1184.Oid
  INTERVALOID*: Oid = 1186.Oid
  NUMERICOID*: Oid = 1700.Oid
  REGPROCEDUREOID*: Oid = 2202.Oid
  REGCLASSOID*: Oid = 2205.Oid
  RECORDOID*: Oid = 2249.Oid
  CSTRINGOID*: Oid = 2275.Oid
  INTERNALOID*: Oid = 2281.Oid
  UUIDOID*: Oid = 2950.Oid
  JSONBOID*: Oid = 3802.Oid

# -----------------------------------------------------------------------------
# Canonical PostgreSQL Built-in Array Type OIDs
# -----------------------------------------------------------------------------

const
  JSONARRAYOID*: Oid = 199.Oid
  BOOLARRAYOID*: Oid = 1000.Oid
  BYTEAARRAYOID*: Oid = 1001.Oid
  INT2ARRAYOID*: Oid = 1005.Oid
  INT4ARRAYOID*: Oid = 1007.Oid
  TEXTARRAYOID*: Oid = 1009.Oid
  BPCHARARRAYOID*: Oid = 1014.Oid
  VARCHARARRAYOID*: Oid = 1015.Oid
  INT8ARRAYOID*: Oid = 1016.Oid
  FLOAT4ARRAYOID*: Oid = 1021.Oid
  FLOAT8ARRAYOID*: Oid = 1022.Oid
  OIDARRAYOID*: Oid = 1028.Oid
  TIMESTAMPARRAYOID*: Oid = 1115.Oid
  DATEARRAYOID*: Oid = 1182.Oid
  TIMESTAMPTZARRAYOID*: Oid = 1185.Oid
  INTERVALARRAYOID*: Oid = 1187.Oid
  NUMERICARRAYOID*: Oid = 1231.Oid
  REGPROCEDUREARRAYOID*: Oid = 2208.Oid
  REGCLASSARRAYOID*: Oid = 2210.Oid
  RECORDARRAYOID*: Oid = 2287.Oid
  UUIDARRAYOID*: Oid = 2951.Oid
  JSONBARRAYOID*: Oid = 3807.Oid

# -----------------------------------------------------------------------------
# Array Element Layout Metadata
# -----------------------------------------------------------------------------

type
  PgElemMeta* = object
    ## Binary storage layout metadata describing a PostgreSQL array element type
    ## (mirrors the `elmtype`, `elmlen`, `elmbyval`, `elmalign` parameters of
    ## `construct_array` and `deconstruct_array`).
    oid*: Oid
    len*: cint
    byVal*: bool
    align*: cchar

proc initPgElemMeta*(oid: Oid, len: cint, byVal: bool, align: cchar): PgElemMeta {.inline, noSideEffect, tags: [].} =
  ## Constructs a `PgElemMeta` descriptor.
  PgElemMeta(oid: oid, len: len, byVal: byVal, align: align)

## Example:
##
## .. code-block:: nim
##   import pgxcrown/datatypes/datum
##   assert NullDatum.isZero
##   assert INT8OID == 20.Oid
##   assert FLOAT8OID == 701.Oid
##   assert TEXTOID == 25.Oid
##   let m = initPgElemMeta(INT8OID, 8'i32, true, 'd'.cchar)
##   assert m.oid == INT8OID
##   assert m.byVal
