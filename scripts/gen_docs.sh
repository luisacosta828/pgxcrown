#!/usr/bin/env bash
set -euo pipefail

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
