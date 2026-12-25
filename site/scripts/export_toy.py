"""Write the horned dinosaur as the site's 3D view takes it, one file for each length of horn.

    uv run python site/scripts/export_toy.py

Run it from the repository's root after changing designs/horned-dinosaur/part.py. The page must not
stretch a mesh and call it a rebuild, so every horn length it offers is a real build of the design.

A file is gzip, and inside it:

    u32           length of the JSON that follows
    JSON          box, volume, triangles, points, bodies, faces, edges and parameters; see `header` below
    corners       x, y and z of every corner, in hundredths of a millimetre
    triangles     three corner numbers each
    edge points   x, y and z, in hundredths of a millimetre; `edges` says how many make up each edge
    normals       x, y and z of every corner, in 127ths

All but the normals are 16-bit. Each column is stored as the step from one number to the next, all
the low bytes before all the high ones, which gzip packs to less than half the size.
"""

import gzip
import json
import struct
import tempfile
from pathlib import Path

import numpy as np
from build123d import GeomType, Vector

from threedpo import faces as kernel
from threedpo import params, pkvm, viewport
from threedpo.design import run_design

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "designs/horned-dinosaur/part.py"
OUT = ROOT / "site/src/assets/horned-dinosaur"
# The page shows the outside, so it takes the bodies joined into one, with each face's colour beside it.
JOINED = """
with SkipClean():  # which would melt a colour into the one it is flush with
    part = body.fuse(*(shape for shape in bodies if shape is not body))
"""
HORN_LENGTHS = (8, 12, 16)  # mm; the middle one is the design as it stands
STEPS_PER_MM = 100

KINDS = {"plane": "plane", "cylinder": "cylinder", "cone": "cone", "sphere": "sphere"}
FACING = {(0, -1, 0): "the front", (0, 1, 0): "the back", (1, 0, 0): "the right", (-1, 0, 0): "the left", (0, 0, 1): "up", (0, 0, -1): "down"}
ONE_OF = {"horns": "horn", "pupils": "pupil"}


def columns(values, kind=np.int16) -> bytes:
    """Rows of whole numbers, as columns of steps; 16-bit ones with their low bytes first."""
    values = np.asarray(values, dtype=np.int64)
    steps = np.diff(values, axis=0, prepend=np.zeros((1, values.shape[1]), dtype=np.int64))
    raw = steps.T.astype(kind)  # wraps round, and wraps back when the page adds the steps up
    return raw.tobytes() if kind == np.int8 else raw.reshape(-1).view(np.uint8).reshape(-1, 2).T.tobytes()


def body_of(point, bodies) -> int:
    inside = [i for i, body in enumerate(bodies) if any(solid.is_inside(Vector(*point)) for solid in body.solids())]
    if len(inside) != 1:
        raise SystemExit(f"The point {point} is in {len(inside)} bodies and should be in one.")
    return inside[0]


def place(label: str, center) -> str:
    side = "left" if center.X < -1 else "right" if center.X > 1 else "middle"
    if label in ONE_OF:
        return f"on the {side} {ONE_OF[label]}"
    if label == "spots":
        return "on the spot"
    return f"on the {label}" if side == "middle" else f"on the {side} side of the {label}"


def export(script: Path, length: float, moves: dict[int, list[str]], alike: list) -> tuple[bytes, list]:
    part, namespace = run_design(script, {"HORN_LENGTH": length})
    bodies = list(namespace["in_colour"].children)
    with tempfile.NamedTemporaryFile(suffix=".pkvm") as file:
        viewport.write_cad(part, Path(file.name), SCRIPT.name)
        mesh, arrays = pkvm.read(file.name)
    points, normals, triangles = arrays["positions"], arrays["normals"], arrays["indices"]
    if len(points) > 65535:
        raise SystemExit("Too many corners for 16-bit numbers.")

    listed, shape = [], []
    for i, face in enumerate(part.faces()):
        record = mesh["faces"][i]
        own = triangles[record["triStart"] : record["triStart"] + record["triCount"]]
        corners = points[own].astype(float)
        sizes = np.linalg.norm(np.cross(corners[:, 1] - corners[:, 0], corners[:, 2] - corners[:, 0]), axis=1)
        largest = int(sizes.argmax())
        inside = corners[largest].mean(axis=0) - 0.1 * normals[own[largest]].astype(float).mean(axis=0)
        body = body_of(inside, bodies)
        kind = KINDS.get(kernel.kind_of(face), "curved")
        words = {"kind": kind, "body": body, "place": place(bodies[body].label, face.center()), "area": round(face.area, 1), "triangles": len(own)}
        if kind == "plane":
            normal = tuple(round(c, 3) + 0.0 for c in face.normal_at(face.center()))
            if normal in FACING:
                words["facing"] = FACING[normal]
        elif face.geom_type in (GeomType.CYLINDER, GeomType.SPHERE):
            words["diameter"] = round(2 * face.radius, 2)
        words["changedBy"] = moves.get(i, [])
        listed.append(words)
        shape.append((kind, body))
    if alike and shape != alike:
        raise SystemExit("The horn lengths do not have the same faces, so what moves them has to be found for each.")

    edges = [edge for edge in mesh["edges"] if not edge["seam"]]
    edge_points = np.concatenate([arrays["edgePoints"][e["pointStart"] : e["pointStart"] + e["pointCount"]] for e in edges])
    box = part.bounding_box()  # exact; the triangles cut corners by a few hundredths
    header = {
        "low": [round(c, 2) + 0.0 for c in box.min],
        "high": [round(c, 2) + 0.0 for c in box.max],
        "volume": round(part.volume, 1),
        "corners": len(points),
        "triangles": len(triangles),
        "bodies": [{"label": body.label, "color": [round(c, 4) for c in tuple(body.color)[:3]]} for body in bodies],
        "parameters": [
            {"name": p.name, "label": p.name.replace("_", " ").capitalize(), "value": length if p.name == "HORN_LENGTH" else p.value}
            for p in params.extract(SCRIPT.read_text())
            if not p.derived and not p.internal
        ],
        "faces": listed,
        "edges": [edge["pointCount"] for edge in edges],
    }
    raw = json.dumps(header, separators=(",", ":")).encode()
    data = struct.pack("<I", len(raw)) + raw
    data += columns(np.round(points * STEPS_PER_MM)) + columns(triangles) + columns(np.round(edge_points * STEPS_PER_MM))
    data += columns(np.round(normals * 127), np.int8)
    return gzip.compress(data, 9, mtime=0), shape


def main():
    with tempfile.TemporaryDirectory() as folder:
        script = Path(folder) / SCRIPT.name
        script.write_text(SCRIPT.read_text() + JOINED)
        write_all(script)


def write_all(script: Path):
    part, _ = run_design(script)
    moves: dict[int, list[str]] = {}
    for found in kernel.parameter_faces(script, part):
        for i in found["faces"]:
            moves.setdefault(i, []).append(found["parameter"])
    OUT.mkdir(parents=True, exist_ok=True)
    alike = []
    for length in HORN_LENGTHS:
        data, alike = export(script, length, moves, alike)
        file = OUT / f"horns-{length}.bin"
        file.write_bytes(data)
        print(f"{file.relative_to(ROOT)}: {len(data):,} bytes")


if __name__ == "__main__":
    main()
