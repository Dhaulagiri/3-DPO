"""Slice what the page's demo shows, in each print quality, and write the figures and the layers.

    uv run python site/scripts/export_slices.py

Run it from the repository's root after changing designs/horned-dinosaur, designs/bumblebee or the
page's starting tray (`startingTray` in site/src/lib/tray.ts). It needs Bambu Studio, slices for
the printer in printer.toml, and sends nothing anywhere. The page cannot slice, so every figure and
every layer it shows comes from here.

It writes site/src/data/slices.json, and a file of layers for each design and quality. That one is
gzip, and inside it:

    u32           length of the JSON that follows
    JSON          `tops`, the height of each layer's top in hundredths of a millimetre; `counts`, how
                  many lines each layer has; `changes`, the filaments changed to in each layer that has a
                  change; `colours`, by filament; and `reach`, the lowest and highest x and y
    x, y, dx, dy  of every line, in fiftieths of a millimetre from the middle of the object, turned as the
                  design has it: how far it starts from where the last one ended, and how far it goes
    height, width of every line, in hundredths of a millimetre
    kind          of every line, as in docs/worker-protocol.md under "The layers of a print"
    filament      of every line, from 1

The first four columns are 16-bit, all the low bytes of a column before all its high ones.
"""

import gzip
import json
import struct
import subprocess
import sys
from pathlib import Path

import numpy as np

from threedpo import layers
from threedpo.config import load_config
from threedpo.presets import PresetLibrary
from threedpo.quality import offers

ROOT = Path(__file__).resolve().parents[2]
DESIGNS = {"tray": ROOT / "site/scripts/tray", "dinosaur": ROOT / "designs/horned-dinosaur", "bee": ROOT / "designs/bumblebee"}
STEPS_PER_MM = 50
# Corners closer than this to a straight line are left out. On the page a millimetre is a few pixels.
STRAIGHT_MM = 0.04


def turned(points: np.ndarray, eighths: int) -> np.ndarray:
    """Points turned about zero, by eighths of a full turn."""
    angle = eighths * np.pi / 4
    x, y = points[:, 0], points[:, 1]
    return np.stack([x * np.cos(angle) - y * np.sin(angle), x * np.sin(angle) + y * np.cos(angle)], axis=1)


def seen_from_above(points: np.ndarray) -> set[tuple[int, int]]:
    """The square millimetres that points are in, from the middle of all of them."""
    middle = (points.min(axis=0) + points.max(axis=0)) / 2
    return set(map(tuple, np.floor(points - middle).astype(int).tolist()))


def turned_back(ends: np.ndarray, walls: np.ndarray, model: Path) -> np.ndarray:
    """The lines as the design has them: Bambu Studio may turn an object by eighths to place it on the
    bed. Which it was is told by laying the walls over the model, both seen from above."""
    triangles = np.frombuffer(model.read_bytes()[84:], dtype=[("normal", "<f4", 3), ("corners", "<f4", (3, 3)), ("rest", "<u2")])["corners"].astype(float)
    weights = np.random.default_rng(0).dirichlet((1, 1, 1), 60)
    surface = seen_from_above(np.einsum("sk,tkc->tsc", weights, triangles).reshape(-1, 3)[:, :2])
    shares = np.linspace(0, 1, 12)[:, None, None]
    outline = (ends[walls][:, :2] * (1 - shares) + ends[walls][:, 2:] * shares).reshape(-1, 2)

    def alike(eighths: int) -> float:
        place = seen_from_above(turned(outline, eighths))
        return len(place & surface) / len(place | surface)

    best = max(range(8), key=alike)
    if best == 0 or alike(best) < alike(0) + 0.05:  # a tray is as good either way round
        return ends
    print(f"  turned back by {best * 45} degrees")
    return np.hstack([turned(ends[:, :2], best), turned(ends[:, 2:], best)])


def pack(sliced: Path, model: Path, colours: dict[int, str]) -> bytes:
    found = layers.read(layers.blocks_of(sliced))
    if found.inside_every > 1 or found.layers_every > 1:
        raise SystemExit(f"{sliced.name} is too large to be shown whole.")
    lines = layers._straightened(found.lines, STRAIGHT_MM)
    walls = lines.kind == layers.WALL
    lines.ends = turned_back(lines.ends, walls, model)
    half = lines.width[walls] / 2
    middle = [((lines.ends[walls][:, [k, k + 2]].min(axis=1) - half).min() + (lines.ends[walls][:, [k, k + 2]].max(axis=1) + half).max()) / 2 for k in (0, 1)]
    ends = np.round((lines.ends - np.tile(middle, 2)) * STEPS_PER_MM).astype(np.int64)
    # One that is shorter than a step has no direction to be drawn in.
    kept = (ends[:, :2] != ends[:, 2:]).any(axis=1)
    lines, ends = lines[kept], ends[kept]
    before = np.vstack([np.zeros((1, 2), dtype=np.int64), ends[:-1, 2:]])
    moves = np.hstack([ends[:, :2] - before, ends[:, 2:] - ends[:, :2]])
    if np.abs(moves).max() > 32767 or np.abs(ends).max() > 32767:
        raise SystemExit(f"{sliced.name} reaches too far for 16-bit numbers.")
    header = {
        "tops": [round(layer.z * 100) for layer in found.layers],
        "counts": np.bincount(lines.layer, minlength=len(found.layers)).tolist(),
        "changes": {number: layer.changes for number, layer in enumerate(found.layers) if layer.changes},
        "colours": colours,
        "reach": [[round(float(edge(ends[:, [k, k + 2]])) / STEPS_PER_MM, 2) for k in (0, 1)] for edge in (np.min, np.max)],
    }
    raw = json.dumps(header, separators=(",", ":")).encode()
    data = struct.pack("<I", len(raw)) + raw
    for column in moves.T:
        data += column.astype("<i2").view(np.uint8).reshape(-1, 2).T.tobytes()
    for column in (np.round(lines.height * 100), np.round(lines.width * 100), lines.kind, lines.filament):
        data += column.astype(np.uint8).tobytes()
    return gzip.compress(data, 9, mtime=0)


def main() -> None:
    config = load_config(ROOT)
    given = {offer.name: offer for offer in offers(PresetLibrary(config.profiles_dir), config)}
    if missing := [offer.problem for offer in given.values() if offer.problem]:
        raise SystemExit("\n".join(missing))
    figures = {
        "printer": config.machine_preset,
        "qualities": {name: {"layer": offer.layer, "walls": offer.walls, "infill": offer.infill} for name, offer in given.items()},
        "prints": {},
    }
    for name, design in DESIGNS.items():
        out = design / "out"
        for quality in given:
            subprocess.run([Path(sys.executable).with_name("3dpo"), "slice", str(design), "--quality", quality], cwd=ROOT, check=True, stdout=subprocess.DEVNULL)
            told = json.loads((out / "slice.json").read_text())
            if told["warning"] or told["supports"] != "none":
                raise SystemExit(f"{name}, {quality}: {told['warning'] or 'it has supports, which the page says it does not'}")
            of_each = [{"colour": used["colour"], "grams": round(used["grams"], 1)} for used in told["filaments"]]
            in_colours = len(of_each) > 1
            figures["prints"].setdefault(name, {})[quality] = {
                "seconds": round(told["seconds"]), "grams": round(told["grams"], 1), "metres": round(told["metres"], 2), "layers": told["layers"],
            } | ({"filaments": of_each, "changes": told["filament_changes"], "wasted": round(told["wasted_grams"], 1)} if in_colours else {})  # fmt: skip
            data = pack(Path(told["file"]), out / "part.stl", {used["slot"]: used["colour"] for used in told["filaments"]} if in_colours else {})
            file = ROOT / "site/src/assets/layers" / f"{name}-{quality}.bin"
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_bytes(data)
            print(f"{file.relative_to(ROOT)}: {len(data):,} bytes, {figures['prints'][name][quality]}", flush=True)
    (ROOT / "site/src/data/slices.json").write_text(json.dumps(figures, indent=2) + "\n")


if __name__ == "__main__":
    main()
