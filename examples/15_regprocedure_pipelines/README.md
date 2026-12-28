# Example 15: Typed `PgFunc` (`regprocedure`) & `PgRegClass` Pipelines

> [← Prev: 14 — Declarative Custom Aggregates](../14_custom_aggregates/README.md) · [Examples Index](../README.md)

## What This Example Demonstrates

This example shows how to use Pgxcrown's typed `regprocedure` (`PgFunc0..3`) and `regclass` (`PgRegClass`) types seamlessly through `PgCodec`—without manual constructors, implicit coercions, or linking against external C libraries:

- **`ex15_map_i64` & `ex15_apply_opt`**: explicit `.call(x)` and `.callOpt(x)` invocation against PostgreSQL built-ins (like `abs(bigint)`) and user SQL/PLpgSQL functions, with compile-time rejection of `Option[T]` input parameters.
- **`ex15_select_and_run`**: higher-order composition where a `PgFunc1[string, PgFunc1[int64, int64]]` factory selects and returns another validated `regprocedure` handle.
- **`ex15_rel_oid`**: exact-OID `PgRegClass` relation reference (distinct from generic `Oid`).
- **`ex15_run_pipeline`**: data-driven `jsonb` pipeline stored in a PostgreSQL table (`ex15_steps(step_order, source_rel regclass, fn regprocedure)`), decoded directly via Binary SPI `fetch[Ex15Step]` and executed row-by-row inside a streaming `iterator` SRF with early `LIMIT` termination.
- **Exact OID contract (`42804`)**: passing a mismatched `regprocedure` signature is rejected with `datatype_mismatch` before executing user code.

## File Layout

```text
15_regprocedure_pipelines/
├── pgxext.json                         # Extension metadata (.control)
├── src/
│   └── main.nim                        # PgFunc/PgRegClass UDFs, SPI fetch, and streaming pipeline
├── tests/
│   ├── sql/
│   │   └── regprocedure_pipelines.sql  # Built-ins, factory, NULLs, pipeline, LIMIT, and 42804 checks
│   └── expected/
│       └── regprocedure_pipelines.out  # Exact expected psql output
└── README.md
```

## Building & Testing

```bash
pgxtool build-extension examples/15_regprocedure_pipelines
pgxtool verify examples/15_regprocedure_pipelines
pgxtool test examples/15_regprocedure_pipelines --pg 18
pgxtool test examples/15_regprocedure_pipelines --all
```
