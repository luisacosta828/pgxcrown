# Example 14: Declarative Custom Aggregates (`{.pgxAggregate.}`)

> [← Prev: 13 — Shared-Memory Key-Value Cache](../13_shmem_kv_cache/README.md) · [Examples Index](../README.md)

## What This Example Demonstrates

This example builds four PostgreSQL custom aggregates using Pgxcrown's single `{.pgxAggregate.}` pragma and `mixin`-based hook model (`step`, `finalize`, `init`, `onEmpty`, `combine`, `serialize`, `deserialize`):

- **`ex14_sum` (`distinct int64`)**: direct SQL `STYPE = bigint` accumulator with native `INITCOND = '0'`, zero per-group wrapper allocations, no `finalize` required, and `PARALLEL = SAFE` using only `combine`.
- **`ex14_avg` (POD `object`)**: `STYPE = internal` aggregate whose `serialize`/`deserialize` hooks are auto-generated via `supportsCopyMem`, enabling `PARALLEL = SAFE` with zero serialization boilerplate.
- **`ex14_min_pos` (`object` + `init` / `onEmpty`)**: overrides `init(_: typedesc[S])` for a non-zero initial state and `onEmpty(_: typedesc[S])` to return `0.0` instead of SQL `NULL` on empty groups.
- **`ex14_topk` (ARC `object` + `PgBytea` codecs)**: stores owned `seq[string]` and `Option[string]` inside `aggcontext` with deterministic `MemoryContextCallback` cleanup (`=destroy`), safe `LIMIT` early exit, and custom `serialize`/`deserialize` for `PARALLEL = SAFE`.

## File Layout

```text
14_custom_aggregates/
├── pgxext.json                       # Extension metadata (.control)
├── src/
│   └── main.nim                      # Ex14Sum, Ex14Avg, Ex14MinPos, Ex14TopK
├── tests/
│   ├── sql/
│   │   └── custom_aggregates.sql     # Empty groups, NULLs, GROUP BY, LIMIT, parallel plan checks
│   └── expected/
│       └── custom_aggregates.out     # Exact expected psql output
└── README.md
```

## Building & Testing

```bash
pgxtool build-extension examples/14_custom_aggregates
pgxtool verify examples/14_custom_aggregates
pgxtool test examples/14_custom_aggregates --pg 18
pgxtool test examples/14_custom_aggregates --all
```
