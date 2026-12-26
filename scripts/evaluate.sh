#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
EVAL_BIN="$ROOT/.build/bin/RockyEvaluator"
if [[ ! -x "$EVAL_BIN" ]]; then
  "$ROOT/scripts/build_app.sh"
fi
exec "$EVAL_BIN" "$@"
