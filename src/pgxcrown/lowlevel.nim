## Opt-in low-level PostgreSQL C-ABI primitives and legacy compatibility layer.
##
## Standard **Pgxcrown** extensions only need `import pgxcrown`, which exposes
## the safe high-level API (`codec`, `PgText`, `PgVector`, `PgBytea`, `PgUuid`,
## temporal/numeric types, `QueryBuilder`, `SPI`, `pragmas`, and `plugin_api`)
## without leaking raw C-bridge macros (`SRF_RETURN_*`, `PG_GETARG_*`) or
## implicit `Datum` / `cstring` converters.
##
## Import `pgxcrown/lowlevel` explicitly only when you need:
## - Raw `DatumGet*` / `*GetDatum`, `DirectFunctionCall1..9`, `PGType`,
##   `FunctionCallInfo`, `Name`, or `syscache` key encoding.
## - Legacy `returnInt32` / `returnNull` / `returnCString` / `SRF_RETURN_*`
##   templates while migrating older extensions.
## - Legacy implicit `Datum <-> scalar / string / JsonNode` and `cstring -> string`
##   converters (Tiers 2–4 in `pgxcrown/datatypes/converters`).
##
## .. code-block:: nim
##   import pgxcrown
##   import pgxcrown/lowlevel

import ./datatypes/basic
import ./datatypes/converters
import ./runtime/allocator
import ./runtime/memcontext

export basic except palloc, pfree, MemoryContextSwitchTo
export converters
export allocator.palloc, allocator.pfree, memcontext.MemoryContextSwitchTo
