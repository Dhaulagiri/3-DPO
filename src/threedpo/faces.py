"""What the kernel can say about a face of a built part.

A face is named by its position in `part.faces()`, which is also its id in the viewport mesh. That
position means nothing after the next build, so a selection is kept as a geometric signature and
found again by nearest match. A trial during prototyping chose this over the alternatives.

The app shows this text to people who may read inches, so lengths follow the forms in
docs/worker-protocol.md, "Sizes in text".

  describe(part, i)                 the text sent to the agent for a clicked face (format A)
  label(part, i)                    a few words for the same face
  listing(part)                     every face in those words, for choosing one from a list
  signature(face), nearest(...)     finding a face again after a rebuild
  parameter_faces(script, part)     which faces each parameter moves (format B)
"""

import math
from collections import Counter
from dataclasses import dataclass
from pathlib import Path

import numpy as np
from build123d import GeomType

from .params import extract

AXES = {"X": (1, 0, 0), "Y": (0, 1, 0), "Z": (0, 0, 1)}
ROUND = (GeomType.CYLINDER, GeomType.CONE, GeomType.TORUS, GeomType.SPHERE)
NUDGE_SHARE = 0.02  # how far a parameter is moved to see what it does: 2% of its value,
NUDGE_LEAST = 0.1  # and at least this much


@dataclass
class FaceInfo:
    index: int
    kind: str
    area: float
    center: tuple
    bbox: tuple  # (min, max)
    normal: tuple | None = None
    axis_point: tuple | None = None
    axis_dir: tuple | None = None
    radius: float | None = None
    convexity: str | None = None
    sweep_deg: float | None = None
    semi_angle: float | None = None
    neighbours: list | None = None


def face_info(part, i: int, faces=None, neighbours=True) -> FaceInfo:
    """What is known about one face. Finding its neighbours compares it with every other face."""
    faces = faces if faces is not None else part.faces()
    face = faces[i]
    box = face.bounding_box()
    info = FaceInfo(i, kind_of(face), face.area, _vec(face.center()), (_vec(box.min), _vec(box.max)))
    if face.geom_type == GeomType.PLANE:
        info.normal = _vec(face.normal_at(face.center()), 3)
    elif face.geom_type in ROUND:
        try:
            axis = face.axis_of_rotation
            # The kernel's origin for an axis is arbitrary, so report the point level with the face.
            center = face.center()
            foot = axis.position + axis.direction * (center - axis.position).dot(axis.direction)
            info.axis_point, info.axis_dir = _vec(foot), _vec(axis.direction, 3)
        except Exception:
            pass
        if face.geom_type in (GeomType.CYLINDER, GeomType.SPHERE):
            info.radius = face.radius
        if face.geom_type == GeomType.CONE:
            info.semi_angle = face.semi_angle
        try:
            info.convexity = face.convexity.name.lower()
        except Exception:
            pass
        if face.geom_type == GeomType.CYLINDER and info.radius and info.axis_dir:
            # the angle it sweeps, from its area and its length along the axis
            length = abs(float(np.dot(np.subtract(info.bbox[1], info.bbox[0]), info.axis_dir)))
            if length > 1e-6:
                info.sweep_deg = min(360.0, math.degrees(face.area / (info.radius * length)))
    if neighbours:
        edges = face.edges()
        info.neighbours = [
            j for j, other in enumerate(faces) if j != i and any(edge.is_same(theirs) for edge in edges for theirs in other.edges())
        ]
    return info


def describe(part, i: int) -> str:
    """Format A: the face's type, size, place and neighbours, and the whole part's box."""
    faces = part.faces()
    lines = [f"Selected face #{i} of {len(faces)} (index in part.faces()).", *description_lines(face_info(part, i, faces), faces)]
    box = part.bounding_box()
    lines.append(
        f"Whole part: x {_r(box.min.X)}..{_r(box.max.X)} mm, y {_r(box.min.Y)}..{_r(box.max.Y)} mm, "
        f"z {_r(box.min.Z)}..{_r(box.max.Z)} mm ({_r(box.size.X)} x {_r(box.size.Y)} x {_r(box.size.Z)} mm). "
        "Z is up; the part prints on its z-min face."
    )
    return "\n".join(lines)


def description_lines(info: FaceInfo, faces) -> list[str]:
    """The lines of `describe` about the face itself."""
    lines = []
    if info.kind == "plane":
        lines.append(f"- type: flat face, outward normal {_direction(info.normal)}")
    elif info.kind == "cylinder":
        role = {
            "concave": "concave, curving into the material (a hole, slot end or inside fillet)",
            "convex": "convex (the outside of a boss, pin or rounded edge)",
        }.get(info.convexity, info.convexity)
        lines.append(f"- type: cylindrical face, {role}")
        sweep = f", sweeps {info.sweep_deg:.0f} degrees" if info.sweep_deg else ""
        lines.append(f"- radius {_r(info.radius, 3)} mm (diameter {_r(2 * info.radius, 3)} mm){sweep}")
        if info.axis_point:
            lines.append(f"- axis: through {info.axis_point} mm along {_direction(info.axis_dir)}")
    elif info.kind == "cone" and info.axis_point:
        lines.append(
            f"- type: conical face (a countersink or chamfer), half-angle {abs(info.semi_angle):.1f} degrees, "
            f"axis through {info.axis_point} mm along {_direction(info.axis_dir)}"
        )
    else:
        lines.append(f"- type: {info.kind}" + (f", axis through {info.axis_point} mm" if info.axis_point else ""))
    lines.append(f"- {_place(info)}")
    (x0, y0, z0), (x1, y1, z1) = info.bbox
    lines.append(f"- bounding box x {x0}..{x1} mm, y {y0}..{y1} mm, z {z0}..{z1} mm")
    if info.neighbours:
        more = "; ..." if len(info.neighbours) > 8 else ""
        lines.append("- borders: " + "; ".join(_short(j, faces[j]) for j in info.neighbours[:8]) + more)
    return lines


def label(part, i: int) -> str:
    """A few words for a chip: "Cylindrical face, ⌀4.20 mm hole"."""
    return _label(face_info(part, i, neighbours=False))


def listing(part) -> list[dict]:
    """Every face in the words of `label` and `describe`, in the order of `part.faces()`.

    Many faces of a part have the same label, so each comes with its place and its area.
    """
    faces = part.faces()
    infos = (face_info(part, i, faces, neighbours=False) for i in range(len(faces)))
    return [{"label": _label(info), "place": _place(info)} for info in infos]


def _place(info: FaceInfo) -> str:
    return f"center of area {info.center} mm; area {_r(info.area, 1)} mm2"


def _label(info: FaceInfo) -> str:
    text = {"plane": "Flat face", "cylinder": "Cylindrical face", "cone": "Conical face"}.get(info.kind, f"{info.kind.title()} face")
    if info.kind == "plane":
        text += f" facing {_direction(info.normal)}"
    if info.radius:
        hole = " hole" if info.convexity == "concave" and (info.sweep_deg or 0) > 300 else ""
        text += f", ⌀{2 * info.radius:.2f} mm{hole}"
    return text


def describe_point(mesh, point, normal) -> tuple[str, str]:
    """(text, label) for a click on a mesh design, which has no CAD faces to name."""
    low, high = mesh.bounds
    lines = ["Selected point on the imported mesh (it has no CAD faces, so the selection is a surface point)."]
    if point:
        facing = f", outward surface normal {_triple(normal)}" if normal else ""
        lines.append(f"- point {_triple(point)} mm{facing}")
        lines.append(f"- height above the bed: {point[2] - low[2]:.2f} mm of {high[2] - low[2]:.2f} mm")
    lines.append(
        f"Whole mesh: x {low[0]:.2f}..{high[0]:.2f} mm, y {low[1]:.2f}..{high[1]:.2f} mm, z {low[2]:.2f}..{high[2]:.2f} mm. "
        "Z is up; the part prints on its z-min face."
    )
    return "\n".join(lines), f"Point at {_triple(point)} mm" if point else "The mesh"


# ---------------------------------------------------------------- finding a face again


def kind_of(face) -> str:
    return face.geom_type.name.lower() if isinstance(face.geom_type, GeomType) else str(face.geom_type)


def signature(face) -> np.ndarray:
    """Centre, size and direction or radius: enough to tell a face from its neighbours of the same type."""
    center = face.center()
    values = [center.X, center.Y, center.Z, math.sqrt(max(face.area, 0))]
    if face.geom_type == GeomType.PLANE:
        normal = face.normal_at(center)
        values += [normal.X, normal.Y, normal.Z, 0]
    elif face.geom_type in (GeomType.CYLINDER, GeomType.SPHERE):
        values += [0, 0, 0, face.radius or 0]
    else:
        values += [0, 0, 0, 0]
    return np.array(values)


def nearest(kind: str, wanted, faces, signatures=None) -> tuple[int | None, float]:
    """The face of this type whose signature is closest, and how far off it is. (None, inf) if there is none."""
    wanted = np.asarray(wanted, dtype=float)
    best, distance = None, float("inf")
    for j, face in enumerate(faces):
        if kind_of(face) != kind:
            continue
        theirs = signatures[j] if signatures is not None else signature(face)
        if theirs.shape != wanted.shape:
            continue
        off = float(np.linalg.norm(wanted - theirs))
        if off < distance:
            best, distance = j, off
    return best, distance


# ---------------------------------------------------------------- which parameter moves which face


def parameter_faces(script: Path, part) -> list[dict]:
    """Format B: nudge each parameter, rebuild, and see which faces moved.

    Returns [{"parameter", "faces", "note"}] for the parameters that move at least one face. Counts
    are skipped because they change which faces exist, and so is a parameter that does not build
    when nudged either way. The one that resizes the whole part is skipped too, because it moves
    every face and says nothing about any. This costs one rebuild per parameter.
    """
    from .design import run_design
    from .resize import PERCENT

    base = part.faces()
    found = []
    for param in extract(script.read_text()):
        if param.derived or param.internal or param.type not in ("int", "float") or param.kind == "count" or param.name.startswith(PERCENT):
            continue
        for delta in _nudges(param):
            try:
                nudged, _ = run_design(script, {param.name: param.value + delta})
            except Exception:
                continue
            if nudged.is_valid:
                break
        else:
            continue
        faces = nudged.faces()
        signatures = [signature(face) for face in faces]
        moved, effects = [], Counter()
        for i, face in enumerate(base):
            j, _ = nearest(kind_of(face), signature(face), faces, signatures)
            effect = "disappears" if j is None else _effect(face, faces[j])
            if effect and effect != "outline":
                moved.append(i)
                effects[effect] += 1
        if moved:
            measured = [effect for effect, _ in effects.most_common() if effect.endswith("mm")]
            note = f"{measured[0]} per {delta:+.2g}{' mm' if param.unit == 'mm' else ''}" if measured else None
            found.append({"parameter": param.name, "faces": moved, "note": note})
    return found


def _nudges(param) -> list[float]:
    """Up first, then down; the other way round if up would leave the parameter's range."""
    step = max(NUDGE_LEAST, abs(param.value) * NUDGE_SHARE)
    if param.range and param.value + step > param.range[1]:
        return [-step, step]
    return [step, -step]


def _effect(before, after) -> str | None:
    """How a face changed, in a few words. A plane that only changed outline is "outline"."""
    was, now = before.center(), after.center()
    if before.geom_type == GeomType.PLANE:
        normal = before.normal_at(was)
        shift = (now - was).dot(normal)
        if abs(shift) > 1e-4:
            return f"moves along its normal {_direction(_vec(normal, 6))} by {shift:+.3g} mm"
        return "outline" if abs(after.area - before.area) > 1e-3 or (now - was).length > 1e-4 else None
    if before.geom_type == GeomType.CYLINDER:
        if abs((after.radius or 0) - (before.radius or 0)) > 1e-5:
            return f"radius {after.radius - before.radius:+.3g} mm"
        try:
            direction = before.axis_of_rotation.direction
            delta = after.axis_of_rotation.position - before.axis_of_rotation.position
            delta = delta - direction * delta.dot(direction)  # only movement across the axis counts
            if delta.length > 1e-4:
                return f"axis moves by ({delta.X:+.3g}, {delta.Y:+.3g}, {delta.Z:+.3g}) mm"
        except Exception:
            pass
        return "changes length" if abs(after.area - before.area) > 1e-3 or (now - was).length > 1e-4 else None
    return "changes" if (now - was).length > 1e-4 or abs(after.area - before.area) > 1e-3 else None


# ---------------------------------------------------------------- formatting


def _r(value, places=2):
    value = round(float(value), places)
    return 0.0 if value == 0 else value


def _vec(vector, places=2) -> tuple:
    return tuple(_r(c, places) for c in (vector.X, vector.Y, vector.Z))


def _triple(values) -> str:
    return "(" + ", ".join(f"{c:.2f}" for c in values) + ")"


def _direction(direction) -> str:
    """'+Z', '-X', or the vector when it is not along an axis."""
    for name, axis in AXES.items():
        dot = float(np.dot(direction, axis))
        if abs(abs(dot) - 1) < 1e-6:
            return ("+" if dot > 0 else "-") + name
    return "(" + ", ".join(f"{c:.3f}" for c in direction) + ")"


def _short(j: int, face) -> str:
    if face.geom_type == GeomType.PLANE:
        center = face.center()
        facing = _direction(_vec(face.normal_at(center), 6))
        where = {"X": center.X, "Y": center.Y, "Z": center.Z}.get(facing[-1]) if len(facing) == 2 else None
        return f"#{j} plane facing {facing}" + (f" at {facing[-1].lower()}={_r(where)} mm" if where is not None else "")
    if face.geom_type == GeomType.CYLINDER:
        return f"#{j} cylinder r={_r(face.radius)} mm {face.convexity.name.lower()}"
    return f"#{j} {kind_of(face)}"
