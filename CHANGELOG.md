# Changelog

All notable changes to **Pgxcrown** are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.35.0] - 2026-12-27

### Added
- **Typed Function Handles (`PgFunc0..3`) & `PgRegClass`**: Added validated, ARC-managed `regprocedure` handles (`PgFunc0[R]`–`PgFunc3[A, B, C, R]`, `PgVolatility`, explicit `.call`/`.callOpt`, introspection, `PgCodec` hooks, SPI decoding, nested `PgFunc`/`Option`/`seq`, composite/`JsonNode` marshaling) backed by `c_headers/pgx_func.h` (exact `PROCOID` signature validation, PG 14–18 `ACL_EXECUTE` checks, volatility hierarchy enforcement, two-context lifetime with `MemoryContextCallback`, and internal subtransaction isolation in `pgx_func_call_safe`), plus `PgRegClass` (`regclass`) DDL/macro support and full PG 14–18 E2E coverage (`tests/pgfunc_suite/`).
- **Custom Aggregates v1 (`{.pgxAggregate.}`)**: Declarative PostgreSQL `CREATE AGGREGATE` support for both defunctionalized `object` state (`STYPE = internal` inside `aggcontext` with deterministic ARC `MemoryContextCallback` cleanup) and `distinct Scalar` state, including `mixin` hooks (`init`, `onEmpty`, `serialize`, `deserialize`), automatic POD serialization, recursive compile-time borrowed-view rejection (`checkNoBorrowedViews`), `parallelSafe`/`parallelRestricted`, `finalfuncModify`, 0-arg `(*)`, overloading, `pgxBindAggregate`, `SchemaSnapshot` migrations, and full PG 14–18 E2E coverage (`tests/aggregates_suite/`).
- **Progressive Examples 14 & 15**: Added `examples/14_custom_aggregates/` and `examples/15_regprocedure_pipelines/` (verified across PostgreSQL 14–18) and updated `README.md` / `examples/README.md` to `01 → 15`.

### Changed
- Replaced `DirectFunctionCall` inter-UDF round-trip stubs with direct native Nim calls (`buildPureNimProc` + thin V1 adapter in `pgxmacros.nim` and `private/macros/abi.nim`), eliminating `Datum` double-boxing and restoring native `try/except`, `finally`, and ARC destructors across UDF boundaries.
- Switched `.github/workflows/build.yml` to dynamic auto-discovery of `tests/*/tests/sql` E2E suites (matching `scripts/test_matrix.sh`), and restricted `.github/workflows/docker-ghcr.yml` versioned `:14-x.y.z`..`:18-x.y.z` tags strictly to `refs/tags/v*` pushes.
- Split `private/macros/aggregates.nim` → `private/macros/agg_codegen.nim` so `docs/api/` publishes separate `aggregates.html` and `agg_codegen.html` pages (50 HTML pages, 0 warnings).

### Fixed
- Replaced remaining unguarded `numeric_out` / `enum_out` calls with `PG_TRY`-safe helpers (`pgx_numeric_out_safe`, `pgx_enum_oid_to_label`) and removed 10 obsolete unguarded numeric helpers plus `pgx_direct_call0`/`pgx_direct_call_n` from `c_headers/pgx_types.h`.

## [0.34.0] - 2026-12-26

### Added
- **`pgxcrown/pragmas`**: Dedicated, documented pragma module (`immutable`, `stable`, `volatile`, `parallelSafe`, `calledOnNullInput`, `securityDefiner`, `leakproof`, `searchPath`, `pgxType`, `pgxInput`, `pgxOutput`, `pgxShared`, `pgxShmem`, `pgxInit`, `noSql`, and related annotations).
- **`pgxcrown/datatypes/datum` & `pgxcrown/datatypes/codec`**: Core `Datum`/`Oid` definitions and OID constants alongside a Nim 2.4+ `PgCodec` concept with `mixin` hooks and `distinct` scalar dispatch.
- **`pgxcrown/datatypes/converters`**: Centralized implicit converters module, keeping the remaining 12 `datatypes/*` modules converter-free.
- **`pgxcrown/lowlevel`**: Opt-in escape hatch for raw PostgreSQL `Datum`/`FmgrInfo`/`return*`/`SRF_RETURN_*` C-ABI helpers and legacy convenience converters.
- **API Reference Portal (`docs/api/`)**: Generated 21-module `nim doc` HTML documentation via `scripts/gen_docs.sh`, linked from `docs/index.html`.
- **Test Suites**: Added `tests/test_codec.nim` and `tests/test_pgxmacros_layers.nim` covering the codec layer, narrowed default exports, and `pgxmacros` internal layer boundaries.
- **`pgxtool pull`**: New CLI command to refresh prebuilt GHCR PostgreSQL 14–18 container images (`--pg`, `--all`, `--release`/`--tag`, `--image`, or local `--build`), with shared version-list parsing in `oci_driver.nim` and unit tests in `tests/test_oci_driver.nim`.

### Changed
- **64-bit numeric unification**: `int` / `int64` / `uint` / `uint64` now map uniformly to PostgreSQL `BIGINT` (`int8`), and `float` / `float64` map to `DOUBLE PRECISION` (`float8`). Use `int32` for `INTEGER` (`int4`), `uint32`/`Oid` for `OID`, and `float32` for `REAL` (`float4`).
- **Encapsulated datatypes**: Refactored `PgVector[T]`, `PgBytea`, `PgNumeric`, `PgJsonb`, and `PgText` as object variants with private fields. `PgVector[T]` is strictly a zero-copy read-only view (use `@v` or `v.toOwned()` for a mutable `seq[T]`).
- **Narrowed default `import pgxcrown` surface**: Moved `datatypes/basic` and legacy implicit converters behind opt-in `import pgxcrown/lowlevel`.
- **Modularized `pgxmacros` compiler**: Converted `pgxmacros.nim` from `include` to a real `import` module exporting only `pgx`, `pgxWithSym`, and `pgxOverloadSym` with `bindSym` macro hygiene. Split internals into 5 acyclic layers under `src/pgxcrown/private/macros/{cache,checks,ast,abi,returns}.nim` and renamed `explainWrapper` to `generatePgxWrapper`.
- **Clean repository layout**: Separated PostgreSQL backend modules into `src/pgxcrown/runtime/` (15 modules) and the host CLI toolchain into `src/pgxcrown/tool/` (`pgxtool`, `scaffolding/`, `security/`, `templates/`, `test_engine/`, and helpers); updated `pgxcrown.nimble` (`bin = @["pgxcrown/tool/pgxtool"]`).
- **Documentation overhaul**: Streamlined `README.md` into a concise, scannable entry point and moved ongoing release and migration notes into `CHANGELOG.md`.
- **Progressive `01` → `13` examples learning path**: Added uniform lesson headers, inline Nim feature annotations, and Prev/Next README navigation across `examples/01`–`12`; promoted and renamed `examples/pg_redis_cache` to `examples/13_shmem_kv_cache` with a trademark-free `kv_*` / `pg_kv.*` API; moved standalone workloads under `examples/benchmarks/`.

### Fixed
- Replaced raw `{.emit: "PG_RETURN_..."}` in legacy `return*` and `SRF_RETURN_*` templates with native Nim `return` statements so ARC destructors and `finally` blocks execute reliably, and fixed an ARC use-after-free in `returnCString`.
- Guarded C FFI calls for `PgNumeric` and `PgJsonb` with `PG_TRY`/`PG_CATCH` boundaries in `c_headers/pgx_types.h`.
- Fixed binary `BoundParam` (`toParam`) marshaling for `Pg*` types in `pgxcrown.nim` and plugin `distinct` dispatch in `runtime/query_builder.nim`.
- Prevented Nim 2.4.0 premature compile-time constant-folding of `CacheTable`/`CacheCounter` lookups in `private/macros/cache.nim`.
- Updated `.github/workflows/release.yml` to compile `src/pgxcrown/tool/pgxtool.nim`, hardened release/GHCR tag-version validation and pinned `PGXCROWN_SOURCE=nimble` installs, added CI coverage for progressive examples `01`–`13` and `pgxtool pull`, and polished `docs/` and `examples/` snippets.

### Migration Notes (from `v0.33.1`)
1. **64-bit integer & float mappings**: `int`/`uint` now map to `BIGINT` (`int8`) and `float` to `DOUBLE PRECISION` (`float8`). Change signatures to `int32`, `uint32`/`Oid`, or `float32` where SQL `int4`, `oid`, or `float4` is required.
2. **Low-level C-ABI opt-in**: Add `import pgxcrown/lowlevel` if your extension calls raw `Datum` macros, `return*`, `safePfree`, or legacy implicit converters.
3. **Read-only `PgVector[T]`**: Convert with `@v` or `v.toOwned()` when a mutable `seq[T]` is needed.
4. **Internal module paths**: Backend modules moved under `pgxcrown/runtime/*` and CLI modules under `pgxcrown/tool/*`. Standard extensions using `import pgxcrown` require no path changes.

## [0.33.1] - 2026-12-17

### Added
- Added `examples/pg_redis_cache`, a shared-memory Redis-style cache showcase with 9 SQL use cases.

### Fixed
- Ensured `finally` blocks run on `Option` `NULL` returns.
- Allowed `pg_*` custom GUC prefixes.
- Added `effectsOf` annotations on `initShmemStruct` and globally undefined `pg_snprintf` to avoid macro collisions.

## [0.33.0] - 2026-11-23

### Added
- Plugin API (`plugin_api.nim`) with ordered `pgxSql` (`pre`/`post`) DDL blocks, `registerPgxPluginInit`, and `mixin` trait contracts.
- Modular project scaffolding (`pgxtool new --template`, `pgxtool list-templates`) with 6 built-in templates (`starter-udf`, `base-type`, `bgworker-service`, `hook-observability`, `plugin-custom-type`, `secure-service`).
- 12 progressive, PostgreSQL 14–18 E2E-verified examples (`examples/01`–`12`) with English documentation.
- RBAC-enforced custom GUCs and composable PostgreSQL engine hooks (`hooks/registry`).

## [0.32.0] - 2026-11-23

### Added
- 3-layer Security v2 ELF audit pipeline (`pgxtool verify --require-signature`) with SHA-256 and RFC 4231 HMAC-SHA256 integrity manifests and live catalog attestation (`verifyCatalogIntegrity`, `loadedSoSha256`).
- Binary SPI v2 with parameterized `QueryBuilder`, kept prepared plans (`spiPrepare(..., keep = true)`), and streaming binary cursors.
- Transaction and subtransaction callbacks (`onPreCommit`, `onCommit`, `onAbort`, `registerSubXactCallback`) with `pgxWithLibcAlloc` isolation and Anti-PANIC Shield.

[Unreleased]: https://github.com/luisacosta828/pgxcrown/compare/v0.34.0...HEAD
[0.34.0]: https://github.com/luisacosta828/pgxcrown/compare/v0.33.1...v0.34.0
[0.33.1]: https://github.com/luisacosta828/pgxcrown/compare/v0.33.0...v0.33.1
[0.33.0]: https://github.com/luisacosta828/pgxcrown/compare/v0.32.0...v0.33.0
[0.32.0]: https://github.com/luisacosta828/pgxcrown/compare/v0.31.0...v0.32.0
