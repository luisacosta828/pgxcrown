<div align="center">

# 👑 Pgxcrown

### High-Performance, Memory-Safe Native PostgreSQL Extension Framework for Nim

[![Build](https://github.com/luisacosta828/pgxcrown/actions/workflows/build.yml/badge.svg)](https://github.com/luisacosta828/pgxcrown/actions/workflows/build.yml)
[![Nim Version](https://img.shields.io/badge/Nim-2.0%2B-FFE953?logo=nim&logoColor=white)](https://nim-lang.org/)
[![PostgreSQL Support](https://img.shields.io/badge/PostgreSQL-14%20--%2018-336791?logo=postgresql&logoColor=white)](https://www.postgresql.org/)
[![Release](https://img.shields.io/badge/Release-v0.35.0-00E599?logo=github)](https://github.com/luisacosta828/pgxcrown/releases)
[![GHCR Containers](https://img.shields.io/badge/GHCR-PG%2014%20--%2018-2496ED?logo=docker&logoColor=white)](https://github.com/luisacosta828/pgxcrown/pkgs/container/pgxcrown)
[![API Docs](https://img.shields.io/badge/Docs-API%20Reference-4B32C3)](https://luisacosta828.github.io/pgxcrown/api/pgxcrown.html)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

<br/>

<img src="banner.jpg" alt="Pgxcrown Banner" width="100%" />

<br/>

**Pgxcrown** compiles expressive, ARC-managed [Nim](https://nim-lang.org/) into native [PostgreSQL](https://www.postgresql.org/) 14–18 C extensions (`.so` / `.dll`), handling varlena views, `MemoryContext` allocation, `PG_TRY` safety, DDL generation, and isolated multi-version testing out of the box.

[Quickstart](#-60-second-quickstart) · [Capabilities](#-capabilities-at-a-glance) · [Architecture](#-architecture) · [Types](#-supported-type-mappings) · [CLI](#-pgxtool-cli-reference) · [Examples](examples/README.md) · [API Docs](docs/api/pgxcrown.html) · [Changelog](CHANGELOG.md)

</div>

---

## Why Pgxcrown?

- **Zero-Copy Engine Views**: Direct pointer-slice `PgText`, NUL-safe `PgBytea`, and read-only `PgVector[T]` access PostgreSQL detoasted payloads without extra allocations or `strlen`.
- **PostgreSQL-Integrated ARC Memory**: Dynamic Nim allocations (`seq`, `string`, `ref object`) route through `MemoryContext` (`palloc`), reclaiming 100% of memory immediately on query abort.
- **Automatic Panic Shield & SQLSTATE**: Every exported UDF runs inside `PG_TRY` boundaries, turning Nim defects and typed `PgError` exceptions into clean PostgreSQL `ERROR`s instead of backend crashes.
- **Ergonomic SQL & Binary SPI v2**: Write parameterized queries (`$1`, `$2`), kept prepared plans, and streaming cursors with `QueryBuilder`, distinguishing SQL `NULL` from `""` via `Option[string]`.
- **Full Backend Power, One `.so`**: Build scalar UDFs, custom base/composite/enum types, $O(1)$ streaming `iterator` SRFs, background workers, shared memory/`LWLock` IPC, RBAC GUCs, and composable engine hooks.
- **Zero-Config Testing & Security v2**: `pgxtool` runs incremental builds, 3-layer ELF/integrity audits (`SHA-256` / `HMAC-SHA256`), and ephemeral Docker regression suites across PostgreSQL 14–18.

---

## 🚀 60-Second Quickstart

### 1. Install `pgxtool`

```bash
# Option A — Standalone binary (Docker-only, no host Nim/PG headers needed)
mkdir -p ~/.local/bin
curl -fL https://github.com/luisacosta828/pgxcrown/releases/latest/download/pgxtool-linux-amd64 -o ~/.local/bin/pgxtool
chmod +x ~/.local/bin/pgxtool
# macOS arm64: replace linux-amd64 with darwin-arm64

# Option B — Full host toolchain via Nimble
nimble install -y pgxcrown
```

### 2. Scaffold & Test

```bash
pgxtool init
pgxtool create-project analytics
pgxtool test analytics --pg 18   # builds inside GHCR & runs SQL regression tests
```

### 3. Write Extension Logic (`analytics/src/main.nim`)

```nim
import pgxcrown

type UserStats* = object
  userId*: int32
  username*: string
  score*: float64
  verified*: bool

proc format_badge*(name: PgText, score: float64): string {.immutable, parallelSafe.} =
  if score >= 90.0: "Gold: " & $name else: "Bronze: " & $name

proc get_top_stats*(minScore: float64): seq[UserStats] {.stable.} =
  let u = table("users", "u")
  Select(u.id as "userId", u.username, u.score, u.active as "verified")
    .From(u)
    .Where(u.score >= minScore and u.active == true)
    .OrderBy(u.score.desc)
    .Limit(25)
    .fetch(UserStats)
```

### 4. Verify Across Versions or Build Locally

```bash
pgxtool test analytics --all         # PostgreSQL 14, 15, 16, 17, and 18
pgxtool test ./analytics --bless     # update golden snapshots
pgxtool build-extension analytics    # local incremental .so + DDL + integrity manifest
sudo ./analytics/src/install.sh      # install into host PostgreSQL
```

---

## 🛠️ Capabilities at a Glance

| Area | Highlights | Learn More |
| :--- | :--- | :--- |
| **Scalar UDFs & Pragmas** | Compile-time `immutable`/`stable`/`volatile`/`parallelSafe`, `securityDefiner`, `leakproof`, `searchPath` | [01](examples/01_hello_scalar_udf/) · [07](examples/07_multimodule_and_procedures/) |
| **Nulls, Defaults & Errors** | `Option[T]`, `{.calledOnNullInput.}`, `raisePgError` (`SQLSTATE`), automatic Panic Shield | [02](examples/02_defaults_nulls_and_errors/) |
| **Types & Codecs** | `ENUM`, composite `object`, `distinct`, `{.pgxType.}`, `PgUuid`, `PgNumeric`, `PgBytea`, temporal, `JsonNode`, `PgCodec` | [03](examples/03_enums_composites_and_arrays/) · [04](examples/04_rich_datatypes_and_jsonb/) · [05](examples/05_custom_base_type/) |
| **Streaming SRFs** | Overloaded `SETOF` `iterator` SRFs with $O(1)$ streaming, `LIMIT` short-circuit, ARC `=destroy` | [06](examples/06_streaming_srf_iterators/) |
| **Custom Aggregates** | Single-pragma `{.pgxAggregate.}` (`distinct Scalar` direct `STYPE` & ARC `internal` state), `mixin` hooks, auto POD serialization, `PARALLEL = SAFE` | [14](examples/14_custom_aggregates/) |
| **Typed `PgFunc` (`regprocedure`)** | `PgFunc0..3` & `PgRegClass` in `PgCodec`, explicit `.call`/`.callOpt`, exact OID + ACL + volatility guards, subtransaction `PG_TRY`, table-driven pipelines | [15](examples/15_regprocedure_pipelines/) |
| **Binary SPI v2** | Parameterized `QueryBuilder`, kept prepared plans, streaming binary cursors | [08](examples/08_query_builder_and_binary_spi/) |
| **Transactions & IPC** | `onPreCommit`/`onCommit`/`onAbort`, `SAVEPOINT` callbacks, `{.pgxShared.}`, `LWLock`, `ShmChannel[T]`, `BgWorker` | [09](examples/09_xact_callbacks_and_savepoints/) · [10](examples/10_shared_memory_and_bgworker/) · [13](examples/13_shmem_kv_cache/) |
| **GUCs, Hooks & Security v2** | RBAC GUCs (`gcUserset`/`gcSuset`), composable hooks, 3-layer ELF audit, SHA-256/HMAC attestation | [11](examples/11_secure_gucs_and_composable_hooks/) |
| **Plugins & Templates** | `plugin_api` (`pre`/`post` DDL hooks, `mixin` traits), 6 built-in `pgxtool new --template` blueprints | [12](examples/12_plugins_and_custom_templates/) |

---

## 🏗️ Architecture

```text
src/
├── pgxcrown.nim            # Default public facade (safe, high-level API)
└── pgxcrown/
    ├── lowlevel.nim        # Opt-in raw Datum / FmgrInfo / return* / legacy converters
    ├── pragmas.nim         # Documented SQL, volatility, type, and lifecycle pragmas
    ├── plugin_api.nim      # Third-party Nim plugin contract (DDL phases, init hooks)
    ├── pgxmacros.nim       # Thin public macro facade (pgx, pgxWithSym, pgxOverloadSym, pgxBindAggregate)
    ├── datatypes/          # Encapsulated SQL types, datum/OIDs, PgCodec, centralized converters
    ├── runtime/            # PostgreSQL backend modules (SPI, QueryBuilder, aggregates, pgfunc, workers, shmem, GUCs, xact)
    ├── hooks/              # Composable PostgreSQL engine hook registry
    ├── catalog/            # Live catalog helpers and integrity verification
    ├── reports/            # Build and audit reporting
    ├── tool/               # Host CLI toolchain (pgxtool, scaffolding, templates, security, test_engine)
    ├── c_headers/          # C ABI shims and PG_TRY guards (pgx_types.h, pgx_agg.h, pgx_func.h, ...)
    └── private/
        ├── pg_abi.nim      # Internal PostgreSQL C-ABI bindings (PG 14–18)
        └── macros/         # Acyclic compiler layers: cache, checks, ast, abi, returns, agg_codegen
```

> **Public surface contract:** Standard extensions only need `import pgxcrown`. Raw PostgreSQL `Datum` helpers, `return*` / `SRF_RETURN_*` templates, and legacy implicit converters live behind an explicit `import pgxcrown/lowlevel`. See [CHANGELOG.md](CHANGELOG.md) for migration notes from `v0.33.1`.

---

## 📊 Supported Type Mappings

| Nim Type | PostgreSQL Type | DDL | Notes |
| :--- | :--- | :--- | :--- |
| `PgText` | `TEXT` / `VARCHAR` | `Text` | Zero-copy varlena view |
| `string` / `cstring` | `TEXT` / `CSTRING` | `Text` / `cstring` | Transparent |
| `PgBytea` | `BYTEA` | `bytea` | NUL-safe binary view |
| `PgUuid` | `UUID` | `uuid` | Native 16-byte POD |
| `PgDate` / `PgTimestamp` / `PgTimestampTz` / `PgInterval` | Temporal | `date` / `timestamp` / `timestamptz` / `interval` | Microsecond precision, `std/times` bridge |
| `PgNumeric` | `NUMERIC` | `numeric` | Arbitrary-precision kernel math |
| `JsonNode` | `JSONB` | `jsonb` | Native binary FFI |
| `bool` | `BOOLEAN` | `boolean` | Native |
| `char` / `int8` / `uint8` | `"char"` | `"char"` | Single-byte internal char |
| `int16` / `uint16` | `SMALLINT` | `int2` | Native |
| `int32` | `INTEGER` | `int4` | Native |
| `int` / `int64` / `uint` / `uint64` | `BIGINT` | `int8` | Unified 64-bit mapping |
| `uint32` / `Oid` | `OID` | `oid` | Native unsigned OID |
| `PgRegClass` | `REGCLASS` | `regclass` | Exact-OID relation reference (`PgCodec`) |
| `PgFunc0[R]`–`PgFunc3[A, B, C, R]` | `REGPROCEDURE` | `regprocedure` | Typed validated handle with explicit `.call`/`.callOpt` (`PgCodec`) |
| `float32` | `REAL` | `float4` | Native |
| `float` / `float64` | `DOUBLE PRECISION` | `float8` | Unified 64-bit mapping |
| `PgVector[T]` | `T[]` | `int4[]`, `float8[]`, `text[]`, ... | Zero-copy **read-only** view (`@v` / `v.toOwned()` for mutable `seq[T]`) |
| `seq[T]` (param / field) | `T[]` | `<elem>[]` | Bidirectional PG array FFI |
| `seq[T]` / `iterator` (return) | `SETOF T` | `RETURNS SETOF <type>` | Materialized or $O(1)$ streaming SRF (`NULL` via `Option[T]`) |
| `Option[T]` | Nullable `<T>` | `<type>` | Trailing `DEFAULT NULL` |
| `distinct Base` | Underlying SQL type | Base DDL | Type-safe alias |
| `{.pgxType.}` / `object` / `enum` | Custom / Composite / Enum | `CREATE TYPE ...` | Automatic DDL & binary marshaling |
| Custom `PgCodec` | User-defined SQL type | Defined by hooks | `concept`/`mixin` extension point |

---

## 💻 `pgxtool` CLI Reference

| Command | Purpose |
| :--- | :--- |
| `pgxtool init` | Initialize local workspace (`~/.pgxtool`). |
| `pgxtool create-project <name>` | Scaffold a starter extension with `main.nim` and regression tests. |
| `pgxtool new <dir> --template <name\|path> [--var k=v]` | Scaffold from a built-in or external `template.json` template. |
| `pgxtool list-templates` | List built-in and local `$PGXTOOL_HOME/templates` blueprints. |
| `pgxtool create-worker <name>` | Scaffold an autonomous background worker daemon. |
| `pgxtool create-type <name> --base-type <type>` | Generate a custom distinct base type with parser/formatter hooks. |
| `pgxtool create-hook <name>` | Scaffold a PostgreSQL kernel hook (`emit_log`, `executor`, `process_utility`, ...). |
| `pgxtool build-extension <name> [--clean\|-f\|-v\|-d]` | Compile `.so`, generate DDL/manifests, and run security audit. |
| `pgxtool test [dir] [--pg <v>\|--all\|--local\|--preload\|--bless]` | Run SQL regression tests in Docker (PG 14–18) or locally. |
| `pgxtool pull [--pg <v>\|--all\|--release <ver>\|--build]` | Pull prebuilt GHCR PG 14–18 images (or rebuild locally with `--build`). |
| `pgxtool verify <name> [--installed] [--require-signature]` | Run 3-layer Security v2 ELF audit and SHA-256 / HMAC verification. |
| `pgxtool sync-lsp [dir] [--pg <v>]` | Refresh `nim.cfg` with PostgreSQL server include paths for LSP/`nim check`. |
| `pgxtool install <name>` | Install `.so`, `.control`, and `.sql` into PostgreSQL directories. |
| `pgxtool clean <name>` | Remove `.pgx_build` cache and generated build artifacts. |

---

## 🐳 Docker & GHCR (PostgreSQL 14–18)

Prebuilt images on GHCR bundle `postgres:<ver>`, `postgresql-server-dev-<ver>`, `gcc`, **Nim 2.4.0**, and **`pgxtool`** for PostgreSQL **14, 15, 16, 17, and 18**:

```bash
# Refresh prebuilt GHCR images (single version or full PG 14–18 matrix)
pgxtool pull --pg 18
pgxtool pull --all

# Pull or build directly in a container without host PG/Nim setup
docker run --rm -v "$PWD":/workspace -w /workspace \
  ghcr.io/luisacosta828/pgxcrown:18 pgxtool build-extension analytics

# Override the image repo explicitly when running tests
PGXCROWN_IMAGE=ghcr.io/luisacosta828/pgxcrown pgxtool test analytics --pg 18
```

Local images can be built with `./docker/build.sh` or orchestrated via `docker/compose.yaml`. See [docker/README.md](docker/README.md) for full tag and container details.

---

## 📚 Documentation, Requirements & License

- **Docs & Guides**: [GitHub Pages](https://luisacosta828.github.io/pgxcrown/) · [API Reference (`nim doc`)](docs/api/pgxcrown.html) · [Progressive Examples (01 → 15)](examples/README.md) · [Docker Reference](docker/README.md) · [Changelog](CHANGELOG.md)
- **Requirements**: Linux (`x86_64`, `aarch64`) or macOS *(Windows via WSL2/Docker)*. Docker-only mode requires only Docker + the `pgxtool` binary; native host builds require PostgreSQL 14–18 dev headers (`pg_config`), Nim >= 2.0.0, and GCC/Clang.
- **License**: [MIT License](LICENSE) © 2026 Luis Acosta
