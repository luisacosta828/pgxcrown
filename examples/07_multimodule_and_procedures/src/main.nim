## ============================================================================
## Lesson 07: Multi-Module Extensions, SQL Procedures & Security Pragmas
## ============================================================================
## Builds on : Lesson 06 (06_streaming_srf_iterators)
## Teaches   : Splitting SQL UDFs across modules (`billing_ops.nim`), the
##             `pgxExtension:` metadata block, deterministic `{.pgxInit.}` order,
##             `{.noSql.}` helpers, void procs -> SQL `PROCEDURE` (`CALL`),
##             `{.leakproof.}`, and `{.securityDefiner, searchPath.}` vs
##             `{.securityInvoker.}`.
## Next      : Lesson 08 (08_query_builder_and_binary_spi)
## ============================================================================

import pgxcrown
import ./billing_ops

# `pgxExtension:` declares `.control` metadata directly from Nim code.
pgxExtension:
  version = "0.1.0"
  comment = "Multi-module pgxcrown extension with SQL PROCEDURE, SECURITY DEFINER, and LEAKPROOF"
  relocatable = true
  trusted = true

var mainInitBias: int32 = 0

# `{.pgxInit.}` procs run automatically in `_PG_init` in dependency order:
# imported modules (`billing_ops.nim`) run before `main.nim`.
proc initMainModule() {.pgxInit.} =
  mainInitBias = 7'i32

proc ex07_init_status*(): int32 {.volatile.} =
  ## Verifies deterministic {.pgxInit.} execution across `billing_ops.nim` and `main.nim`.
  billingInitBias + mainInitBias

proc ex07_reset_ledger*() {.volatile.} =
  ## SQL PROCEDURE (`CALL ex07_reset_ledger()`) with zero return value.
  billingLedgerCents = 0'i64
