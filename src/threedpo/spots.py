"""What the kernel can say about one spot on a part, for a pin the user has put there.

A face says what was pointed at; a spot also says where on it, by distances a person would
measure. The text goes to the agent. docs/worker-protocol.md, "A spot on the face", says what is
in it, and its sizes follow "Sizes in text" there.

  describe(part, i, point, ...)     a spot on a face of a designed part
  describe_on_mesh(mesh, point, …)  the same on an imported mesh, which has no faces of its own
"""

import math

import numpy as np
from build123d import GeomType, Vector
from nanocct.BRepAdaptor import BRepAdaptor_Surface

from .faces import AXES, _direction, _r, _short, _vec, description_lines, face_info
from .front import side_names

SAME_MM = 1e-3  # distances closer than this are the same
ON_FACE_MM = 0.5  # a click is at most the viewport mesh's tolerance off its face; more is another part
NEAR_MM = 15  # how far away a hole or a fillet is still worth a mention,
NEAR_MOST = 4  # and how many of them
WHOLE_TURN_DEG = 300  # a cylinder that sweeps more than this is a hole or a boss, and less a rounded edge

# Where the angle around an axis is counted from, and towards. Counter-clockwise, seen from the axis's + end.
AROUND = {"X": ("Y", "Z"), "Y": ("Z", "X"), "Z": ("X", "Y")}


def describe(part, i: int, point, body: str | None = None, moved_by: list[str] | None = None, front: str | None = None) -> dict | None:
    """The `spot` of a `describe` reply, or None if the point is not on that face.

    `body` is the line about the body the face is on. `moved_by` are the parameters that move the
    face, or None if that is not known. `front` is the side the design marks as its front.
    """
    faces = part.faces()
    face = faces[i]
    off, at, _ = face.distance_to_with_closest_points(Vector(*point))
    if off > ON_FACE_MM:
        return None
    normal = face.normal_at(at)
    sides = side_names(front)
    info = face_info(part, i, faces)
    lines = [f"- face #{i} of {len(faces)} (index in part.faces())", *description_lines(info, faces)]
    if body:
        lines.append(f"- {body}")
    lines.append(f"- position {_point(at)} mm, where the surface is facing {_direction(_vec(normal, 6))}")
    if face.geom_type == GeomType.CYLINDER:
        lines += _on_cylinder(face, at, sides)
    else:
        lines += _from_edges(faces, i, at, normal, sides)
    lines += _round_faces_near(part, faces, i, at)
    if moved_by is not None:
        lines.append(f"- parameters that move this face: {', '.join(moved_by) or 'none found'}")
    return {"point": list(_vec(at, 4)), "normal": list(_vec(normal, 6)), "text": "\n".join(lines)}


def describe_on_mesh(mesh, point, normal, front: str | None = None) -> dict:
    low, high = mesh.bounds
    facing = f", where the surface is facing {_direction(_unit(normal))}" if normal else ""
    away = {}
    for side, name in side_names(front).items():
        k = "XYZ".index(side[1])
        away[name] = _length(high[k] - point[k] if side[0] == "+" else point[k] - low[k])
    text = "\n".join([
        "- a point on the surface of an imported mesh, which has no faces of its own to name or measure from",
        f"- position {_point(Vector(*point))} mm{facing}",
        f"- from the sides of the model's bounding box: {away['left']} from the left and {away['right']} from the right, "
        f"{away['front']} from the front and {away['back']} from the back, {away['bottom']} above the bottom and {away['top']} below the top",
        "- the bounding box is the smallest box around the whole model, so the model's own surface may be nearer than its sides",
    ])
    return {"point": list(point), "normal": list(normal) if normal else None, "text": text}


# ---------------------------------------------------------------- where on the face


def _from_edges(faces, i: int, at: Vector, normal: Vector, sides: dict[str, str]) -> list[str]:
    """How far the spot is from the outer edges of its face: the nearest in each direction that has a
    name, and the nearest of all if that is another."""
    face = faces[i]
    named: dict[str, tuple[float, str]] = {}  # the nearest edge along each axis,
    in_line: dict[str, tuple[float, str]] = {}  # and the nearest that ends before it is level with the spot
    others = []
    for edge in face.outer_wire().edges():
        across = next((j for j, other in enumerate(faces) if j != i and any(edge.is_same(theirs) for theirs in other.edges())), None)
        if across is None:
            continue  # where a round face meets itself
        away, foot, _ = edge.distance_to_with_closest_points(at)
        name = _edge_name(edge, face, at, normal, sides) if face.geom_type == GeomType.PLANE else None
        if name is None:
            others.append((away, across, edge.geom_type == GeomType.LINE))
            continue
        axis, side = name
        beyond = abs((at - foot).dot(edge.tangent_at(0)))
        found = named
        if beyond > SAME_MM:
            others.append((away, across, True))
            away, side, found = math.sqrt(max(away**2 - beyond**2, 0)), f"line of the {side}", in_line
        if axis not in found or away < found[axis][0] - SAME_MM:
            found[axis] = (away, side)

    lines = []
    # A plate with rounded corners has no edge level with a spot near one. The line it is on still counts.
    named = in_line | named
    if named:
        lines.append("- " + " and ".join(f"{_length(away)} from the {side} edge" for _, (away, side) in sorted(named.items())) + " of this face")
    if others:
        away, across, straight = min(others)
        if not named or away < min(named.values())[0] - SAME_MM:
            kind = "edge" if straight else "curved edge"
            lines.append(f"- {_length(away)} from the nearest {kind} of this face, where it meets {_short(across, faces[across])}")
    return lines


def _edge_name(edge, face, at: Vector, normal: Vector, sides: dict[str, str]) -> tuple[str, str] | None:
    """(axis, name) of a straight edge of a flat face, by the way it lies from the middle of the face."""
    if edge.geom_type != GeomType.LINE:
        return None
    start, along = edge.position_at(0), edge.tangent_at(0)
    outward = along.cross(normal).normalized()
    # An edge has no reliable direction of its own, so ask which side of it the face is on.
    middle = edge.position_at(0.5)
    if face.is_inside(middle + outward * _probe(edge)):
        outward = -outward
    side = _direction(_vec(outward, 6))
    if side in sides:
        return side[1], sides[side]
    if abs(normal.Z) > 1e-6 and abs(outward.Z) > 1e-6 and abs(along.Z) < 1e-6:
        return "slope", "upper" if outward.Z > 0 else "lower"
    return None


def _probe(edge) -> float:
    return min(0.01, edge.length / 100)


def _on_cylinder(face, at: Vector, sides: dict[str, str]) -> list[str]:
    surface = BRepAdaptor_Surface(face.wrapped)
    axis = surface.Cylinder().Axis()
    origin, direction = Vector(axis.Location()), Vector(axis.Direction())
    ends = sorted((surface.FirstVParameter(), surface.LastVParameter()))
    along = (at - origin).dot(direction)
    name = _direction(_vec(direction, 6))
    before, after = along - ends[0], ends[1] - along
    if name not in sides:
        first = _point(origin + direction * ends[0])
        return [f"- along its axis: {_length(before)} from the end at {first} mm and {_length(after)} from the other end"]
    if name[0] == "-":
        before, after = after, before
    axis_name = name[1]
    zero, quarter = AROUND[axis_name]
    outward = at - origin - direction * along
    angle = math.degrees(math.atan2(outward.dot(Vector(*AXES[quarter])), outward.dot(Vector(*AXES[zero])))) % 360
    return [
        f"- along its axis: {_length(before)} from the {sides['-' + axis_name]} end and {_length(after)} from the {sides['+' + axis_name]} end",
        f"- around its axis: {round(angle) % 360} degrees, counted from +{zero} toward +{quarter}",
    ]


# ---------------------------------------------------------------- what is near


def _round_faces_near(part, faces, i: int, at: Vector) -> list[str]:
    near = []
    for j, face in enumerate(faces):
        if j == i or face.geom_type == GeomType.PLANE:
            continue
        away = face.distance_to(at)
        if away <= NEAR_MM:
            near.append((_r(away), j))  # rounded, so that a tie goes by the face's number
    lines = []
    for away, j in sorted(near)[:NEAR_MOST]:
        info = face_info(part, j, faces, neighbours=False)
        whole = (info.sweep_deg or 0) > WHOLE_TURN_DEG
        text = f"- {_length(away)} from {_round_name(info, whole)} (face #{j})"
        if whole:
            axis = faces[j].axis_of_rotation
            offset = at - axis.position
            direction = axis.direction
            text += f", and {_length((offset - direction * offset.dot(direction)).length)} from its axis"
        lines.append(text)
    return lines


def _round_name(info, whole: bool) -> str:
    inward = info.convexity == "concave"
    if info.kind == "cylinder":
        if whole:
            return f"{'a hole' if inward else 'the outside of a boss or pin'}, ⌀{2 * info.radius:.2f} mm"
        return f"{'an inside fillet or slot end' if inward else 'a rounded edge'}, radius {_r(info.radius)} mm"
    return {
        "cone": "a countersink, chamfer or other conical face", "torus": "a rounded edge that follows a curve", "sphere": "a rounded corner or ball",
    }.get(info.kind, f"a curved face ({info.kind})")


# ---------------------------------------------------------------- formatting


def _length(value) -> str:
    return f"{_r(value):.2f} mm"


def _point(at: Vector) -> str:
    return "(" + ", ".join(f"{_r(c):.2f}" for c in at) + ")"


def _unit(vector) -> tuple:
    array = np.asarray(vector, dtype=float)
    return tuple(array / (np.linalg.norm(array) or 1))
