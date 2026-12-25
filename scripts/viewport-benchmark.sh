#!/bin/sh
# Measures the 3D view on a deliberately dense part. Separate from scripts/check.sh, because it
# needs a screen that is awake and opens a window on it for about twelve seconds.
#
#   scripts/viewport-benchmark.sh
#
# It makes the 508-face, 3.4-million-triangle plate in scripts/viewport-parts, orbits it for ten
# seconds, and picks every face. It fails if more than two frames take over 25 ms, or if a pick
# is not the face drawn at that pixel. The part is made afresh in a temporary folder.
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

PYTHONDONTWRITEBYTECODE=1 uv run python - "$work/dense.pkvm" <<'PY'
import sys
from pathlib import Path

sys.path.insert(0, "scripts/viewport-parts")
import export_part

part = export_part.load_part(Path("scripts/viewport-parts/dense_part.py"))
export_part.export(part, Path(sys.argv[1]), 0.001, 0.05, "dense_part.py")
PY

VIEWPORT_BENCHMARK_MODEL="$work/dense.pkvm" swift test -c release -Xswiftc -enable-testing \
    --package-path app/Packages/ThreeDPOKit --scratch-path "$work/build" --filter ViewportTests.Benchmark \
    > "$work/log" 2>&1 || { cat "$work/log"; exit 1; }
grep '^benchmark:' "$work/log"
# A runner that quits early still reports success, so look for its last word.
grep -q 'Test run with 2 tests.* passed' "$work/log" || { cat "$work/log"; echo "The benchmark did not finish."; exit 1; }
