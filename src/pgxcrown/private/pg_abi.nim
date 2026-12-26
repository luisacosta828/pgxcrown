## Internal PostgreSQL C-ABI declarations shared across **Pgxcrown** runtime
## modules.
##
## **Internal module — never exported by `src/pgxcrown.nim`.**
##
## Centralizes server memory allocation (`utils/palloc.h` instead of frontend
## `common/fe_memutils.h`), varlena macros, memory-context callbacks, and
## `c_headers/pgx_types.h` helpers so individual datatype modules do not
## duplicate C imports or `-I c_headers` compiler flags.

import std/os
import ../datatypes/datum

const PgxAbiCHeadersDir = currentSourcePath.parentDir.parentDir / "c_headers"
{.passC: "-I" & quoteShell(PgxAbiCHeadersDir).}

{.push header: "postgres.h".}
proc pstrdup*(x: cstring): cstring {.importc.}
proc VARDATA*(x: pointer): cstring {.importc.}
proc VARDATA_ANY*(x: pointer): cstring {.importc.}
proc VARSIZE_ANY_EXHDR*(x: pointer): csize_t {.importc.}
proc PG_DETOAST_DATUM_PACKED*(d: Datum): pointer {.importc.}
{.pop.}

{.push header: "utils/palloc.h".}
type
  MemoryContextCallbackFunction* = proc(arg: pointer) {.cdecl, gcsafe.}
  MemoryContextCallback* {.importc: "MemoryContextCallback".} = object
    cbFunc* {.importc: "func".}: MemoryContextCallbackFunction
    arg*: pointer
    next*: ptr MemoryContextCallback

proc palloc*(x: cuint): pointer {.importc.}
proc palloc0*(size: csize_t): pointer {.importc: "palloc0".}
proc pfree*(data: pointer) {.importc, noconv, cdecl, noSideEffect, gcsafe.}
proc MemoryContextRegisterResetCallback*(context: pointer, cb: ptr MemoryContextCallback) {.importc: "MemoryContextRegisterResetCallback".}
{.pop.}

template safePfree*(data: pointer) =
  ## Calls PostgreSQL `pfree` only when `data` is non-nil.
  if data != nil:
    pfree(data)

{.push header: "funcapi.h".}
proc MemoryContextSwitchTo*(context: pointer): pointer {.importc: "MemoryContextSwitchTo".}
{.pop.}

{.push header: "pgx_types.h".}
proc pgx_lookup_type_oid*(typname: cstring): Oid {.importc.}
proc pgx_get_array_type_oid*(elemOid: Oid): Oid {.importc.}
proc pgx_enum_label_to_oid*(typname: cstring, label: cstring): Oid {.importc.}
proc pgx_enum_oid_to_label*(enumOid: Oid): cstring {.importc.}
proc pgxDirectCall0*(fn: pointer, retIsNull: ptr bool = nil): Datum {.importc: "pgx_direct_call0", noSideEffect, gcsafe, tags: [].}
proc pgxDirectCallN*(fn: pointer, nargs: cint, args: ptr Datum, nulls: ptr bool, retIsNull: ptr bool = nil): Datum {.importc: "pgx_direct_call_n", noSideEffect, gcsafe, tags: [].}
{.pop.}
