"""Write the toys as the site's 3D view takes them, one file for each build the page offers.

    uv run python site/scripts/export_toys.py

Run it from the repository's root after changing designs/horned-dinosaur or designs/bumblebee. The
page must not stretch a mesh and call it a rebuild, so every choice it offers is a real build.

A file is gzip, and inside it:

    u32           length of the JSON that follows
    JSON          box, volume, corners, triangles, bodies, faces, edges, parameters and front; see `header` below
    corners       x, y and z of every corner, in hundredths of a millimetre
    triangles     three corner numbers each
    edge points   x, y and z, in hundredths of a millimetre; `edges` says how many make up each edge
    normals       x, y and z of every corner, in 127ths

All but the normals are 16-bit. Each column is stored as the step from one number to the next, all
the low bytes before all the high ones, which gzip packs to less than half the size.
"""

import gzip
import json
import re
import struct
import tempfile
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path

import numpy as np
from build123d import GeomType, Plane, Rot, Vector, mirror

from threedpo import faces as kernel
from threedpo import params, pkvm, viewport
from threedpo.design import run_design
from threedpo.front import front_of

ROOT = Path(__file__).resolve().parents[2]
# The page shows the outside, so it takes the bodies joined into one, with each face's colour beside it.
JOINED = """
from threedpo.bodies import bodies_of, joined

in_colour, part = part, joined(bodies_of(part))
"""
STEPS_PER_MM = 100

KINDS = {"plane": "plane", "cylinder": "cylinder", "cone": "cone", "sphere": "sphere"}
FACING = {(0, -1, 0): "the front", (0, 1, 0): "the back", (1, 0, 0): "the right", (-1, 0, 0): "the left", (0, 0, 1): "up", (0, 0, -1): "down"}


def columns(values, kind=np.int16) -> bytes:
    """Rows of whole numbers, as columns of steps; 16-bit ones with their low bytes first."""
    values = np.asarray(values, dtype=np.int64)
    steps = np.diff(values, axis=0, prepend=np.zeros((1, values.shape[1]), dtype=np.int64))
    raw = steps.T.astype(kind)  # wraps round, and wraps back when the page adds the steps up
    return raw.tobytes() if kind == np.int8 else raw.reshape(-1).view(np.uint8).reshape(-1, 2).T.tobytes()


def side(center) -> str:
    return "left" if center.X < -1 else "right" if center.X > 1 else "middle"


def on_the_dinosaur(namespace: dict, inside: Vector, center: Vector) -> str:
    for shape, name in (("eyes", "eye"), ("horns", "horn")):
        if any(solid.is_inside(inside) for solid in namespace[shape].solids()):
            return f"on the {side(center)} {name}"
    for shape, name in (("nose_horn", "nose horn"), ("head", "head"), ("frill", "frill"), ("tail", "tail"), ("torso", "body")):
        if any(solid.is_inside(inside) for solid in namespace[shape].solids()):
            return f"on the {name}"
    return f"on a paw on the {side(center)}"


def on_the_bee(namespace: dict, inside: Vector, center: Vector) -> str:
    """The bodies' own names say most of it."""
    label = namespace["in_colour"].children[body_of(inside, namespace)].label
    if label == "collar and wings":
        # A wing's faces are flat but for its round end; the collar's are balls and its top and bottom.
        at_wing = any(solid.is_inside(inside) for solid in both(namespace["wing"], namespace["wing_back"]))
        return f"on the {side(center)} wing" if at_wing and abs(center.X) > 8 else "on the collar"
    if label == "face":
        return "on the smile" if side(center) == "middle" else f"on the {side(center)} eye"
    if label == "feeler tips":
        return f"on the {side(center)} feeler"
    return "on the head" if label == "head" else f"on a {label.removesuffix('s')}"


def both(wing, back: float) -> list:
    turned = Rot(0, 0, back) * wing
    return [*turned.solids(), *mirror(turned, Plane.YZ).solids()]


def body_of(point: Vector, namespace: dict) -> int:
    inside = [i for i, body in enumerate(namespace["in_colour"].children) if any(solid.is_inside(point) for solid in body.solids())]
    if len(inside) != 1:
        raise SystemExit(f"The point {point} is in {len(inside)} bodies and should be in one.")
    return inside[0]


@dataclass
class Toy:
    design: str
    file: str
    parameter: str  # the one the page offers builds of
    values: tuple[int, ...]  # the middle one is the design as it stands
    place: Callable[[dict, Vector, Vector], str]
    in_colour: bool = False


TOYS = [
    Toy("horned-dinosaur", "horns", "HORN_LENGTH", (8, 12, 16), on_the_dinosaur),
    Toy("bumblebee", "stripes", "STRIPES", (2, 3, 4), on_the_bee, in_colour=True),
]


def export(toy: Toy, source: str, value: int) -> bytes:
    with tempfile.TemporaryDirectory() as folder:
        # Written with its value, so that what moves each face is found for this build and not another.
        script = Path(folder) / "part.py"
        text, count = re.subn(rf"^{toy.parameter} = \d+", f"{toy.parameter} = {value}", source, flags=re.M)
        if count != 1:
            raise SystemExit(f"{toy.design} has no {toy.parameter}.")
        script.write_text(text + (JOINED if toy.in_colour else ""))
        part, namespace = run_design(script)
        front = front_of(namespace)
        if front not in (None, "-Y"):
            raise SystemExit(f"{toy.design} faces {front}, and the page's words for the sides take the front to be -Y.")
        moves: dict[int, list[str]] = {}
        for found in kernel.parameter_faces(script, part):
            for i in found["faces"]:
                moves.setdefault(i, []).append(found["parameter"])
        viewport.write_cad(part, Path(folder) / "part.pkvm", script.name)
        mesh, arrays = pkvm.read(str(Path(folder) / "part.pkvm"))
    points, normals, triangles = arrays["positions"], arrays["normals"], arrays["indices"]
    if len(points) > 65535:
        raise SystemExit("Too many corners for 16-bit numbers.")

    listed = []
    for i, face in enumerate(part.faces()):
        record = mesh["faces"][i]
        own = triangles[record["triStart"] : record["triStart"] + record["triCount"]]
        corners = points[own].astype(float)
        sizes = np.linalg.norm(np.cross(corners[:, 1] - corners[:, 0], corners[:, 2] - corners[:, 0]), axis=1)
        largest = int(sizes.argmax())
        inside = Vector(*(corners[largest].mean(axis=0) - 0.1 * normals[own[largest]].astype(float).mean(axis=0)))
        kind = KINDS.get(kernel.kind_of(face), "curved")
        words = {"kind": kind, "place": toy.place(namespace, inside, face.center()), "area": round(face.area, 1), "triangles": len(own)}
        if toy.in_colour:
            words["body"] = body_of(inside, namespace)
        if kind == "plane":
            normal = tuple(round(c, 3) + 0.0 for c in face.normal_at(face.center()))
            if normal in FACING:
                words["facing"] = FACING[normal]
        elif face.geom_type in (GeomType.CYLINDER, GeomType.SPHERE):
            words["diameter"] = round(2 * face.radius, 2)
        words["changedBy"] = moves.get(i, [])
        listed.append(words)

    edges = [edge for edge in mesh["edges"] if not edge["seam"]]
    edge_points = np.concatenate([arrays["edgePoints"][e["pointStart"] : e["pointStart"] + e["pointCount"]] for e in edges])
    box = part.bounding_box()  # exact; the triangles cut corners by a few hundredths
    header = {
        "low": [round(c, 2) + 0.0 for c in box.min],
        "high": [round(c, 2) + 0.0 for c in box.max],
        "volume": round(part.volume, 1),
        "corners": len(points),
        "triangles": len(triangles),
        "bodies": [
            {"label": body.label, "color": [round(c, 4) for c in tuple(body.color)[:3]]}
            for body in (namespace["in_colour"].children if toy.in_colour else [])
        ],
        "parameters": [
            {"name": p.name, "label": p.name.replace("_", " ").capitalize(), "value": p.value}
            for p in params.extract(text)
            if not p.derived and not p.internal
        ],
        "faces": listed,
        "edges": [edge["pointCount"] for edge in edges],
    } | ({"front": front} if front else {})
    raw = json.dumps(header, separators=(",", ":")).encode()
    data = struct.pack("<I", len(raw)) + raw
    data += columns(np.round(points * STEPS_PER_MM)) + columns(triangles) + columns(np.round(edge_points * STEPS_PER_MM))
    data += columns(np.round(normals * 127), np.int8)
    return gzip.compress(data, 9, mtime=0)


def main():
    for toy in TOYS:
        source = (ROOT / "designs" / toy.design / "part.py").read_text()
        folder = ROOT / "site/src/assets" / toy.design
        folder.mkdir(parents=True, exist_ok=True)
        for value in toy.values:
            data = export(toy, source, value)
            file = folder / f"{toy.file}-{value}.bin"
            file.write_bytes(data)
            print(f"{file.relative_to(ROOT)}: {len(data):,} bytes")


if __name__ == "__main__":
    main()
