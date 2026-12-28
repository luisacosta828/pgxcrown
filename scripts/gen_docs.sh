#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$REPO_ROOT"

OUT_DIR="docs/api"
mkdir -p "$OUT_DIR"
rm -rf "${OUT_DIR:?}"/*

MODULES=(
  src/pgxcrown.nim
  src/pgxcrown/lowlevel.nim
  src/pgxcrown/pragmas.nim
  src/pgxcrown/plugin_api.nim
  src/pgxcrown/pgxmacros.nim
  src/pgxcrown/runtime/query_builder.nim
  src/pgxcrown/runtime/spi.nim
  src/pgxcrown/runtime/bgworker.nim
  src/pgxcrown/runtime/shmem.nim
  src/pgxcrown/runtime/lwlock.nim
  src/pgxcrown/runtime/shm_mq.nim
  src/pgxcrown/runtime/guc.nim
  src/pgxcrown/runtime/pgfunc.nim
  src/pgxcrown/runtime/aggregates.nim
  src/pgxcrown/runtime/xact.nim
  src/pgxcrown/runtime/allocator.nim
  src/pgxcrown/runtime/memcontext.nim
  src/pgxcrown/runtime/integrity.nim
  src/pgxcrown/runtime/integrity_runtime.nim
  src/pgxcrown/runtime/native_functions.nim
  src/pgxcrown/runtime/compiler.nim
  src/pgxcrown/reports/reports.nim
  src/pgxcrown/reports/errcodes.nim
  src/pgxcrown/hooks/registry.nim
  src/pgxcrown/hooks/emit_hook.nim
  src/pgxcrown/hooks/executor_hook.nim
  src/pgxcrown/hooks/utility_hook.nim
  src/pgxcrown/hooks/post_parse_hook.nim
  src/pgxcrown/datatypes/datum.nim
  src/pgxcrown/datatypes/codec.nim
  src/pgxcrown/datatypes/converters.nim
  src/pgxcrown/datatypes/basic.nim
  src/pgxcrown/datatypes/strings.nim
  src/pgxcrown/datatypes/vector.nim
  src/pgxcrown/datatypes/bytea.nim
  src/pgxcrown/datatypes/uuid.nim
  src/pgxcrown/datatypes/temporal.nim
  src/pgxcrown/datatypes/numeric.nim
  src/pgxcrown/datatypes/jsonb.nim
  src/pgxcrown/datatypes/arrays.nim
  src/pgxcrown/datatypes/heaptuples.nim
  src/pgxcrown/private/pg_abi.nim
  src/pgxcrown/private/macros/abi.nim
  src/pgxcrown/private/macros/agg_codegen.nim
  src/pgxcrown/private/macros/ast.nim
  src/pgxcrown/private/macros/cache.nim
  src/pgxcrown/private/macros/checks.nim
  src/pgxcrown/private/macros/returns.nim
  src/pgxcrown/tool/ext_meta.nim
)

for mod in "${MODULES[@]}"; do
  echo "[nim doc] $mod"
  nim doc \
    --hints:off \
    --index:on \
    --path:src \
    --git.url:https://github.com/luisacosta828/pgxcrown \
    --git.commit:master \
    --outdir:"$OUT_DIR" \
    "$mod"
done

echo "[nim buildIndex] $OUT_DIR/theindex.html"
nim buildIndex -o:"$OUT_DIR/theindex.html" "$OUT_DIR"
rm -f "$OUT_DIR"/*.idx

echo "Generated API docs in $OUT_DIR ($(ls -1 "$OUT_DIR"/*.html | wc -l) HTML pages)"
