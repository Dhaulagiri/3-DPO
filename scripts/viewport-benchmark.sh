#!/bin/sh
# Measures the 3D view on a deliberately dense part. Separate from scripts/check.sh, because it
# needs a screen that is awake and opens a window on it for about twenty-five seconds.
#
#   scripts/viewport-benchmark.sh
#
# It makes the 508-face, 3.4-million-triangle plate in scripts/viewport-parts, orbits it for ten
# seconds, and picks every face. It does the same with the layers of a print that has as many lines
# as the toolkit ever sends the app. It fails if more than two frames take over 25 ms, or if a pick
# is not the face drawn at that pixel. The part and the print are made afresh in a temporary folder.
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

PYTHONDONTWRITEBYTECODE=1 uv run python - "$work/large.pklr" <<'PY'
import sys
from pathlib import Path

import numpy as np

from threedpo import layers

# Two walls round each of 600 layers of 230 x 230 mm, in pieces of a millimeter or so as a curve is,
# and wavy infill between them.
COUNT, SIDE, WAVES = 600, 230.0, 50
each = layers.MOST_LINES // COUNT
wall = np.linspace(0, 4, 801)
square = np.stack([np.interp(wall, range(5), side) for side in ([0, 1, 1, 0, 0], [0, 0, 1, 1, 0])], axis=1)
along = np.linspace(1, SIDE - 1, (each - 1600) // WAVES + 1)
wave = np.repeat((np.arange(WAVES) + 0.5) * SIDE / WAVES, len(along)).reshape(WAVES, -1) + 2 * np.sin(along)
waves = np.stack([np.tile(along, (WAVES, 1)), wave], axis=2)
walls = np.concatenate([np.concatenate([p[:-1], p[1:]], axis=1) for p in (square * SIDE, square * (SIDE - 0.8) + 0.4)])
infill = np.concatenate([waves[:, :-1], waves[:, 1:]], axis=2).reshape(-1, 4)
one = np.concatenate([walls, infill])
other = np.concatenate([walls, infill[:, [1, 0, 3, 2]]])
ends = np.concatenate([one, other] * (COUNT // 2)) + 13
kinds = np.where(np.arange(len(one)) < 800, layers.WALL, layers.INSIDE)
lines = layers.Lines(
    ends.astype(np.float32), np.repeat(np.arange(COUNT, dtype=np.int32), len(one)), np.full(len(ends), 0.42, np.float32),
    np.full(len(ends), 0.2, np.float32), np.tile(kinds, COUNT).astype(np.int8), np.ones(len(ends), np.int8),
)  # fmt: skip
layers.write(layers.Print([layers.Layer(0.2 * (n + 1)) for n in range(COUNT)], lines), Path(sys.argv[1]))
PY

VIEWPORT_BENCHMARK_MODEL="$work/dense.pkvm" VIEWPORT_BENCHMARK_LAYERS="$work/large.pklr" swift test -c release -Xswiftc -enable-testing \
    --package-path app/Packages/ThreeDPOKit --scratch-path "$work/build" --filter ViewportTests.Benchmark \
    > "$work/log" 2>&1 || { cat "$work/log"; exit 1; }
grep '^benchmark:' "$work/log"
# A runner that quits early still reports success, so look for its last word.
grep -q 'Test run with 4 tests.* passed' "$work/log" || { cat "$work/log"; echo "The benchmark did not finish."; exit 1; }
