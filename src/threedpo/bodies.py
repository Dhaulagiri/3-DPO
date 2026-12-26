"""A design in several colours: its bodies, the filament each is printed in, and what they leave
for the slicer.

A design says so in build123d's own way. Each solid has a `label` and a `color`, and one compound
gathers them:

    part = Compound(children=[block, dot])

A design made from an imported mesh says so with `meshdoc.bodies`, and its bodies are meshes:
manifold3d `Manifold`s where a CAD design's are build123d shapes.

A design of fewer than two bodies is one solid in one filament, and nothing here applies to it.
What the replies and files say about bodies is in docs/worker-protocol.md, "Bodies and filaments".
"""

import json
import shutil
from dataclasses import dataclass, field
from pathlib import Path

import numpy as np
import trimesh
from build123d import Color, Compound, Pos, SkipClean, export_stl
from nanocct.BRepTools import BRepTools
from nanocct.TopoDS import TopoDS_Iterator

from .checks import Check, DesignError, passed
from .config import AMS_SLOTS, BodyChoice, Config, too_many_filaments
from .modelfile import stl_triangles, weld

FOLDER = "bodies"
LIST_NAME = "bodies.json"
SAME_MM3 = 0.01  # bodies that share less than this only touch
LEAST_LAYERS = 2  # how deep a colour has to be not to show what is under it
SECTIONS = 12  # how many heights a body is measured at to see how wide it is


@dataclass
class Body:
    label: str
    colour: str | None  # "#RRGGBB", what the design says
    shape: object  # a build123d shape, or a manifold3d `Manifold` for a mesh design

    @property
    def is_mesh(self) -> bool:
        return _is_manifold(self.shape)

    @property
    def solids(self) -> list:
        return self.shape.decompose() if self.is_mesh else list(self.shape.solids())

    @property
    def is_valid(self) -> bool:
        return not self.shape.is_empty() if self.is_mesh else self.shape.is_valid


def _is_manifold(shape) -> bool:
    return type(shape).__module__.startswith("manifold3d")


def mesh_bodies(part) -> list[Body]:
    """The bodies of a mesh design's `meshdoc.Bodies`, or [] if it has fewer than two."""
    found = [Body(piece.label or f"Body {number}", _hex(Color(piece.colour)) if piece.colour else None, piece.mesh) for number, piece in enumerate(part.bodies, 1)]
    if len(found) < 2:
        return []
    for body in found:
        if body.shape.is_empty():
            raise DesignError(f"The body “{body.label}” is empty: its cut left nothing of it.")
    return found


@dataclass(frozen=True)
class Printing:
    """What the printer's settings say about colours, for a design to be checked against."""

    filament: str = ""
    choices: dict[str, BodyChoice] = field(default_factory=dict)
    slots: int = AMS_SLOTS
    nozzle: float = 0.4  # mm
    layer: float = 0.2  # mm
    colour: str | None = None  # "#RRGGBB", of a design in one filament

    @classmethod
    def of(cls, config: Config, layer: float = 0.2, filament: str | None = None) -> "Printing":
        return cls(filament or config.filament, config.bodies, config.ams_slots, float(config.nozzle), layer, config.colour)


def bodies_of(part) -> list[Body]:
    """The bodies of a built design, or [] if it is one solid in one filament. A mesh design has its
    bodies on its mesh, where `design.run_design` puts them."""
    if type(part).__module__.startswith(("trimesh", "manifold3d")):
        return getattr(part, "colour_bodies", [])
    found: list[Body] = []

    def look(shape, wrapped, label: str, colour) -> None:
        label, colour = shape.label or label, shape._color or colour  # `color` would look above `part` too
        if any(_marked(inner) for inner in shape.descendants):
            for inner, where in zip(shape.children, inside(wrapped), strict=True):
                look(inner, where, label, colour)
        else:
            found.append(Body(label or f"Body {len(found) + 1}", _hex(colour), Compound.cast(wrapped)))

    if getattr(part, "children", None) and any(_marked(shape) for shape in part.descendants):
        for child, where in zip(part.children, inside(part.wrapped), strict=True):
            look(child, where, "", part._color)
    if len(found) < 2:
        return []
    for body in found:
        if not body.solids:
            raise DesignError(f"The body “{body.label}” is not a solid.")
    return found


def inside(wrapped) -> list:
    """The kernel's own shapes in a compound, in the order of its children. A compound that was moved
    has them where they are now, and its children where they were before."""
    shapes, inside = TopoDS_Iterator(wrapped), []
    while shapes.More():
        inside.append(shapes.Value())
        shapes.Next()
    return inside


def _marked(shape) -> bool:
    return bool(shape.label) or shape._color is not None


def _hex(colour) -> str | None:
    return None if colour is None else "#" + "".join(f"{round(c * 255):02X}" for c in tuple(colour)[:3])


def assign(bodies, printing: Printing, slots: dict[tuple[str, str | None], int] | None = None) -> tuple[list[dict], list[dict]]:
    """Which filament each body is printed in: the bodies and the filaments, as the worker replies
    with them. `bodies` is anything with a label and a colour. Bodies in the same filament and
    colour share a slot. A design in one filament has no bodies, and its filament has the colour
    `[defaults]` gives it, if any. Given the `slots` that other objects on the bed are printed in,
    it shares those and adds its own to them."""
    slots = {} if slots is None else slots
    listed = []
    for body in bodies:
        choice = printing.choices.get(body.label, BodyChoice())
        colour = choice.colour or body.colour
        slot = slots.setdefault((choice.filament or printing.filament, colour), len(slots) + 1)
        listed.append({"label": body.label, "colour": colour, "design_colour": body.colour, "slot": slot})
    if not listed:
        slots.setdefault((printing.filament, printing.colour), len(slots) + 1)
    return listed, [{"slot": slot, "name": name, "colour": colour} for (name, colour), slot in slots.items()]


# ---------------------------------------------------------------- the part as a whole


def joined(bodies: list[Body]):
    """All the bodies as one shape without colours, which is what the checks of the whole part
    measure. Bodies that touch become one solid, and those that do not stay apart. Of a mesh
    design's bodies it is one `Manifold`."""
    if bodies[0].is_mesh:
        from manifold3d import Manifold, OpType

        return Manifold.batch_boolean([body.shape for body in bodies], OpType.Add)
    first, *others = [solid for body in bodies for solid in body.solids]
    try:
        with SkipClean():  # which would join faces that only lie flush, and can leave the mesh open
            whole = first.fuse(*others)
    except Exception as problem:
        raise DesignError(f"The bodies could not be joined into one part: {problem}") from None
    whole = Compound(whole.solids())
    # Faces the join left alone still have the meshes that were made of the bodies, some coarser than
    # others, and their edges would not meet those of the faces it made.
    BRepTools.Clean_s(whole.wrapped)
    return whole


def check_bodies(bodies: list[Body], whole, printing: Printing) -> list[Check]:
    """What a design in several colours is checked for besides what every part is."""
    return [_apart(bodies, whole), _held(bodies, whole), _colours(bodies, printing), _detail(bodies, printing)]


def _volume(shape) -> float:
    return shape.volume() if _is_manifold(shape) else shape.volume


def _low_z(shape) -> float:
    return shape.bounding_box()[2] if _is_manifold(shape) else shape.bounding_box().min.Z


def _pieces(whole) -> list:
    return whole.decompose() if _is_manifold(whole) else list(whole.solids())


def _apart(bodies: list[Body], whole) -> Check:
    shared = []
    if sum(_volume(body.shape) for body in bodies) - _volume(whole) > SAME_MM3:
        solids = [(body.label, solid) for body in bodies for solid in body.solids]
        for i, (label, solid) in enumerate(solids):
            for other, another in solids[i + 1 :]:
                if (volume := _shared(solid, another)) > SAME_MM3:
                    shared.append(f"“{label}” and “{other}” share {volume:.2f} mm3")
    return passed(not shared, "bodies apart", "no two bodies overlap", f"{_some(shared)}; cut one out of the other")


def _shared(one, other) -> float:
    if _is_manifold(one):
        return (one ^ other).volume()
    a, b = one.bounding_box(), other.bounding_box()
    if any(getattr(a.max, k) <= getattr(b.min, k) or getattr(b.max, k) <= getattr(a.min, k) for k in "XYZ"):
        return 0.0
    both = one.intersect(other)
    return sum(solid.volume for shape in both or [] for solid in shape.solids())


def _held(bodies: list[Body], whole) -> Check:
    name = "bodies held"
    pieces, bed = _pieces(whole), _low_z(whole)
    loose = [piece for piece in pieces if _low_z(piece) > bed + 0.01]
    if loose:
        labels = [body.label for body in bodies if any(_shared(solid, piece) > 0 for solid in body.solids for piece in loose)]
        names = " and ".join(f"“{label}”" for label in dict.fromkeys(labels))
        return Check(name, "fail", f"{names} neither rests on the bed nor touches what does; join it to the rest over a face")
    if len(pieces) > 1:
        return Check(name, "warn", f"the bodies come off the bed as {len(pieces)} separate pieces")
    return Check(name, "ok", "every body is joined to the rest")


def _colours(bodies: list[Body], printing: Printing) -> Check:
    name = "colours"
    listed, filaments = assign(bodies, printing)
    if problem := too_many_filaments(len(filaments), printing.slots):
        return Check(name, "fail", problem)
    if plain := [body["label"] for body in listed if body["colour"] is None]:
        return Check(name, "warn", f"{_some([f'“{label}” has no color' for label in dict.fromkeys(plain)])}; give it one")
    by_label: dict[str, set] = {}
    for body in bodies:
        by_label.setdefault(body.label, set()).add(body.colour)
    if mixed := [label for label, colours in by_label.items() if len(colours) > 1]:
        return Check(name, "warn", f"{_some([f'several bodies are called “{label}” and differ in color' for label in mixed])}; give each its own name")
    return Check(name, "ok", f"{len(bodies)} bodies in {len(filaments)} filament(s), and the printer can change between {max(printing.slots, 1)}")


def _detail(bodies: list[Body], printing: Printing) -> Check:
    from . import meshdoc  # here, so that a design in one colour does not load the mesh kernel

    deep = LEAST_LAYERS * printing.layer
    found = []
    for body in bodies:
        meshes = body.solids if body.is_mesh else [meshdoc.solid(solid) for solid in body.solids]
        if any(_shallow(mesh, deep) for mesh in meshes):
            found.append(f"“{body.label}” is less than {LEAST_LAYERS} layers deep, so what is under it may show; make it at least {deep:.2g} mm deep")
        elif any(_narrow(mesh, printing.nozzle) for mesh in meshes):
            found.append(f"“{body.label}” is narrower than the {printing.nozzle:g} mm nozzle in places, so it may not print; make it wider")
    if found:
        return Check("colour detail", "warn", "; ".join(found))
    return Check("colour detail", "ok", "every body is deep and wide enough to print in its color")


def _shallow(mesh, deep: float) -> bool:
    """Whether most of a body, seen from above, is less than `deep` from its top to its underside."""
    enough = mesh ^ mesh.translate((0, 0, deep - 0.01))
    return enough.project().area() < 0.5 * mesh.project().area()


def _narrow(mesh, nozzle: float) -> bool:
    """Whether much of a body is lost where a line as wide as the nozzle does not fit into it."""
    from manifold3d import JoinType

    low, high = mesh.bounding_box()[2::3]
    half = (nozzle - 0.02) / 2
    area = kept = 0.0
    for height in low + (np.arange(SECTIONS) + 0.5) / SECTIONS * (high - low):
        section = mesh.slice(height)
        area += section.area()
        kept += section.offset(-half, JoinType.Round).offset(half, JoinType.Round).area()
    return kept < 0.75 * area


def _some(problems: list[str], most: int = 3) -> str:
    return "; ".join(problems[:most]) + (f"; and {len(problems) - most} more" if len(problems) > most else "")


# ---------------------------------------------------------------- what is left for the slicer


@dataclass
class SavedBody:
    label: str
    colour: str | None
    stl: Path

    def mesh(self) -> tuple[np.ndarray, np.ndarray]:
        """Its vertices and faces, without the triangles that are only a point or a line. The kernel
        writes those where a ball's pole lies on the surface, and they would pass for holes."""
        vertices, faces = weld(stl_triangles(self.stl))
        a, b, c = faces.T
        return vertices, faces[(a != b) & (b != c) & (c != a)]


def save(out_dir: Path, bodies: list[Body], bed: float, tolerance: float, angular_tolerance: float) -> None:
    """Write each body as an STL, standing where it does in a part that stands on the bed. What an
    earlier build left is removed, so a design in one filament has no such folder."""
    folder = out_dir / FOLDER
    shutil.rmtree(folder, ignore_errors=True)
    if not bodies:
        return
    folder.mkdir()
    for number, body in enumerate(bodies, 1):
        if body.is_mesh:
            as_trimesh(body.shape.translate((0, 0, -bed))).export(folder / f"{number}.stl")
        else:
            export_stl(Pos(0, 0, -bed) * body.shape, folder / f"{number}.stl", tolerance=tolerance, angular_tolerance=angular_tolerance)
    (folder / LIST_NAME).write_text(json.dumps([{"label": body.label, "colour": body.colour} for body in bodies], indent=1))


def saved(out_dir: Path) -> list[SavedBody]:
    """What `save` wrote. The files are found by number, since a design's code could have changed the list."""
    folder = out_dir / FOLDER
    if not (folder / LIST_NAME).is_file():
        return []
    listed = json.loads((folder / LIST_NAME).read_text())
    return [SavedBody(str(body["label"]), body["colour"], folder / f"{number}.stl") for number, body in enumerate(listed, 1)]


def as_trimesh(mesh) -> trimesh.Trimesh:
    """A manifold3d mesh as a trimesh one."""
    found = mesh.to_mesh()
    return trimesh.Trimesh(vertices=np.asarray(found.vert_properties)[:, :3], faces=np.asarray(found.tri_verts), process=True)
