"""Helpers for a design that starts from an imported mesh instead of CAD.

Such a design's part.py assigns a manifold3d `Manifold` to `part`:

    from threedpo import meshdoc

    part = meshdoc.load_mesh(Path(__file__).with_name("source.stl"))
    part = part - meshdoc.solid(Pos(0, 0, 10) * Cylinder(3, 40))

Build new geometry in build123d, turn it into a mesh with `solid`, and combine the two here:
`+` joins, `-` cuts and `^` keeps what both share. Do not turn the mesh into a build123d shape.
Booleans on one take minutes at 150,000 triangles, and well under a second here.

For a part in several colours, cut it into pieces that touch and do not overlap, and gather them:

    eyes = part ^ meshdoc.solid(Pos(0, 10, 30) * Box(30, 8, 10))
    part = meshdoc.bodies(meshdoc.Body("body", "#6FA36B", part - eyes), meshdoc.Body("eyes", "black", eyes))

The `*_expect` functions work out what EXPECT should say after a step from what went into the
step, never from its result, so the size and volume checks still mean something.
"""

from dataclasses import dataclass
from pathlib import Path

import manifold3d as m3d
import numpy as np

from .modelfile import read_model, weld

Manifold = m3d.Manifold

FOOT_BAND_MM = 0.5  # how much of the part's underside counts as its footprint
BASE_SINK_MM = 0.2  # how far a base reaches into the part, so that a rounded underside still joins


@dataclass(frozen=True)
class Body:
    """One piece of a mesh design in several colours. `colour` is "#RRGGBB" or a colour's name, as
    build123d's `Color` takes it."""

    label: str
    colour: str | None
    mesh: Manifold


@dataclass(frozen=True)
class Bodies:
    """A mesh design in several colours, which a part.py assigns to `part`. Make it with `bodies`."""

    bodies: tuple[Body, ...]

    @property
    def whole(self) -> Manifold:
        return Manifold.batch_boolean([body.mesh for body in self.bodies], m3d.OpType.Add)

    def each(self, change) -> "Bodies":
        return Bodies(tuple(Body(body.label, body.colour, change(body.mesh)) for body in self.bodies))


def bodies(*pieces: Body) -> Bodies:
    """The bodies of a mesh design in several colours. Each is printed in its own colour; bodies
    touch and never overlap, so cut one out of the other first."""
    for piece in pieces:
        if not isinstance(piece, Body) or not isinstance(piece.mesh, Manifold):
            raise TypeError("meshdoc.bodies takes meshdoc.Body(label, colour, mesh) for each piece, with a mesh as its mesh")
    return Bodies(tuple(pieces))


def whole(part: "Manifold | Bodies") -> Manifold:
    """The part as one mesh, whether or not it is in several colours."""
    return part.whole if isinstance(part, Bodies) else part


def manifold(vertices, faces) -> Manifold:
    """Raises `manifold3d.ManifoldError` if the triangles do not close up into a solid."""
    return Manifold(m3d.Mesh(np.asarray(vertices, dtype=np.float32), np.asarray(faces, dtype=np.uint32)))


def load_mesh(path: str | Path) -> Manifold:
    """An STL that is already a closed solid, such as the source.stl an import writes."""
    [[part]] = read_model(Path(path)).objects
    return manifold(part.vertices, part.faces)


def solid(shape, tolerance: float = 0.01, angular_tolerance: float = 0.1) -> Manifold:
    """A build123d shape as a mesh, so that it can be joined to or cut from another."""
    vertices, faces = shape.tessellate(tolerance, angular_tolerance)
    # Each face comes with corners of its own, equal to its neighbours' only up to rounding.
    points = np.round([tuple(v) for v in vertices], 5)
    return manifold(*weld(points[np.array(faces)]))


def box(x: float, y: float, z: float, center=(0.0, 0.0), z0: float = 0.0) -> Manifold:
    """A box centred on `center` in X and Y, from z0 up to z0 + z."""
    return Manifold.cube((x, y, z)).translate((center[0] - x / 2, center[1] - y / 2, z0))


def cylinder(radius: float, height: float, center=(0.0, 0.0), z0: float = 0.0, segments: int = 96) -> Manifold:
    return Manifold.cylinder(height, radius, radius, segments).translate((center[0], center[1], z0))


def bounds(part: Manifold) -> tuple[tuple[float, ...], tuple[float, ...]]:
    """((xmin, ymin, zmin), (xmax, ymax, zmax))"""
    box = part.bounding_box()
    return tuple(box[:3]), tuple(box[3:])


def size(part: Manifold) -> tuple[float, float, float]:
    low, high = bounds(part)
    return tuple(h - l for l, h in zip(low, high))


# ---------------------------------------------------------------- scaling


def scaled(part: Manifold | Bodies, factor: float) -> Manifold | Bodies:
    _need(factor > 0, "the scale must be more than zero")
    if isinstance(part, Bodies):
        return part.each(lambda mesh: mesh.scale((factor, factor, factor)))
    return part.scale((factor, factor, factor))


def scaled_expect(expect: dict, factor: float) -> dict:
    new = dict(expect)
    if "size" in new:
        new["size"] = tuple(v * factor for v in new["size"])
    if "tolerance" in new:
        new["tolerance"] *= max(factor, 1)
    if "volume" in new:
        new["volume"] = tuple(v * factor**3 for v in new["volume"])
    return new


def scaled_to(part: Manifold | Bodies, longest: float) -> Manifold | Bodies:
    """Scale so that the longest side measures `longest` mm."""
    return scaled(part, longest / max(size(whole(part))))


def scaled_to_expect(expect: dict, longest: float) -> dict:
    return scaled_expect(expect, longest / max(expect["size"])) if "size" in expect else {}


# ---------------------------------------------------------------- a base


def footprint(part: Manifold) -> m3d.CrossSection:
    """The hull of the outline of the part's lowest half millimetre."""
    low, high = bounds(part)
    band = min(FOOT_BAND_MM, (high[2] - low[2]) / 2)
    return part.trim_by_plane((0, 0, -1), -(low[2] + band)).project().hull()


def with_base(part: Manifold | Bodies, thickness: float, margin: float = 0.0) -> Manifold | Bodies:
    """Join a slab under the part's footprint, `margin` mm wider all round. The part is lifted by
    `thickness`, so the lowest point stays where it was. In a part in several colours the slab is
    joined to the first body, and cut back where it would reach into the others."""
    _need(thickness > 0, "the base needs a thickness of more than zero")
    _need(margin >= 0, "the base's margin cannot be negative")
    one = whole(part)
    slab = Manifold.extrude(_outline(one, margin), thickness + _sink(one)).translate((0, 0, bounds(one)[0][2]))
    if not isinstance(part, Bodies):
        return part.translate((0, 0, thickness)) + slab
    lifted = part.each(lambda mesh: mesh.translate((0, 0, thickness)))
    first, *others = lifted.bodies
    based = first.mesh + slab - Manifold.batch_boolean([body.mesh for body in others], m3d.OpType.Add)
    return Bodies((Body(first.label, first.colour, based), *others))


def with_base_expect(expect: dict, before: Manifold | Bodies, thickness: float, margin: float = 0.0) -> dict:
    """`before` is the part as it was without the base."""
    before = whole(before)
    new, outline = dict(expect), _outline(before, margin)
    low, high = bounds(before)
    if "size" in new:
        slab = outline.bounds()
        grown = [max(high[i], slab[i + 2]) - min(low[i], slab[i]) - (high[i] - low[i]) for i in (0, 1)]
        new["size"] = tuple(v + extra for v, extra in zip(new["size"], (*grown, thickness)))
    if "volume" in new:
        least, most = new["volume"]
        new["volume"] = (least + outline.area() * thickness, most + outline.area() * (thickness + _sink(before)))
    bodies = before.decompose()
    joined = sum(bounds(body)[0][2] < low[2] + _sink(before) for body in bodies)
    new["solids"] = len(bodies) - joined + 1
    return new


def _outline(part: Manifold, margin: float) -> m3d.CrossSection:
    return footprint(part).offset(margin, m3d.JoinType.Round, quality=64) if margin > 0 else footprint(part)


def _sink(part: Manifold) -> float:
    return min(BASE_SINK_MM, size(part)[2] / 2)


def _need(condition: bool, message: str) -> None:
    if not condition:
        raise ValueError(message)


def is_mesh(part) -> bool:
    return isinstance(part, Manifold)


def tidy(value: float) -> float:
    """A measured number as it should be written into code."""
    return float(round(value, 3)) + 0.0  # turns -0.0 into 0.0
