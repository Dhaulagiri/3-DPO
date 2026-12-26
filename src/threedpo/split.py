"""Cut an object that is too big for the printer into pieces that print separately and go back together.

The design stays the whole object. This makes `out/split/` beside what a build makes: a folder for each
piece, one for each size of peg, and `split.json`, which says what they are and which bed each is on. The
cuts are flat, each right through the object at a place along X, Y or Z. A CAD design is cut as a solid,
and a mesh design as a closed mesh, whose kernel always leaves closed pieces.

Pieces line up with loose pegs in holes in both faces. A peg that was part of a piece would stick out
sideways from an upright face, or down from an underside, and need supports; one that stood up would
snap between two layers. A loose peg prints lying down, so its layers run along it, and the holes have a
pointed roof where they need one, so nothing here needs supports. A joint has two pegs of different
sizes, so it goes together one way only.

Where the pieces are cut and pegs go is worked out on a mesh of the object, which takes milliseconds
where the CAD kernel takes seconds. The pieces themselves are cut from the solid.
"""

import json
import math
import re
import shutil
from dataclasses import asdict, dataclass, field
from itertools import product
from pathlib import Path

import manifold3d as m3d
import numpy as np
import trimesh
from build123d import Box, Compound, Location, Plane, Pos, Solid, Vector, Wire, export_stl

from . import viewport
from .bodies import Body, Printing, SavedBody, as_trimesh, assign, bodies_of, joined, save, saved
from .checks import Check, DesignError, passed
from .copies import Footprint, Room, lay_out, lay_out_pieces
from .design import MOST_PIECES, STL_ANGULAR_TOLERANCE_RAD, STL_TOLERANCE_MM, _fits_check, _mesh_checks, is_mesh
from .front import side_names
from .meshdoc import manifold, solid

FOLDER = "split"  # in the design's `out`
REPORT = "split.json"
MOST_CUTS = 12
MOST_BEDS = 2 * MOST_PIECES  # each piece on one of its own, and more than any pegs take
AXES = "xyz"
TOP_MM = 2.0  # kept clear under the printer's greatest height
THINNEST_MM = 5.0  # between two cuts, or a cut and the end of the object
STEADY = 5.0  # how tall a piece is stood on a cut face, for each millimetre of the side of a square as big as that face
LEAST_MM3 = 30.0  # anything smaller that a cut leaves is a crumb, not a piece

# Pegs: across, as pairs of two sizes, so that a joint cannot go together the wrong way round.
PEGS = ((10.0, 8.0), (8.0, 6.0), (6.0, 5.0), (5.0, 4.0), (4.0, 3.0))
DEPTH = 1.25  # how deep a hole is in one piece, for each millimetre across
END_GAP_MM = 0.5  # between the end of a peg and the bottom of its hole
WALL_MM = 1.2  # left around a hole, as the least wall anywhere
SPARE_WALL_MM = (5.0, 3.0, 1.5, 0.5, 0.0)  # tried on top of that, the most first
EDGE_MM = 0.4  # taken off a peg's ends and a hole's opening, where the first layer spreads
FITS = {"tight": -0.05, "normal": 0.0, "loose": 0.1}  # on each side, on top of the usual
CLEARANCES_MM = (0.05, 0.6)
CANDIDATES = 25  # places tried for each cut
TRIES = 40  # places tried for each pair of pegs

ROOF = 1.08  # how steep the roof of a hole is: a little more than the 45 degrees that print over nothing

UP = np.array([0.0, 0.0, 1.0])


@dataclass(frozen=True)
class Cut:
    axis: str  # "x", "y" or "z"
    at: float  # mm, in the design's own coordinates


@dataclass
class SplitPiece:
    number: int
    name: str  # where it is in the object, such as "left, top"
    size: tuple[float, float, float]  # mm, as it stands on the bed
    volume_mm3: float
    turned: bool  # stands on a cut face, not the way up it is in the object
    bed: int  # from 1
    place: tuple[float, float]  # the middle of it on the bed, mm
    checks: list[Check]
    bodies: list[dict] = field(default_factory=list)  # in a design in several colours, as `bodies.assign` has them

    @property
    def failed(self) -> bool:
        return any(check.status == "fail" for check in self.checks)


@dataclass
class Peg:
    across: float  # mm
    size: tuple[float, float, float]  # as it lies on the bed
    count: int
    bed: int
    places: list[tuple[float, float]]
    bodies: list[dict] = field(default_factory=list)  # the one it is in the colour of, in a design in several


@dataclass
class Joint:
    cut: int  # from 1
    pieces: tuple[int, int]
    pegs: list[float]  # how far across each is, mm


@dataclass
class Split:
    cuts: list[Cut]
    bounds: list[list[float]]  # the least and the greatest corner of the object, in the design's own coordinates
    clearance: float  # mm on each side of a peg
    pieces: list[SplitPiece]
    pegs: list[Peg]
    joints: list[Joint]
    beds: int
    order: list[list[str]]  # what is on each bed, by its folder, in the order that stands it where it is said to be
    problem: str  # why it cannot be printed like this, or ""
    notes: list[str]  # what to know before gluing or printing it


def clearance_for(nozzle: float, fit: str = "normal") -> float:
    """The gap on each side of a peg: 0.15 mm for a 0.4 mm nozzle, between a press fit and a sliding
    one, and more for a wider nozzle, whose corners are rounder."""
    return round(min(max(0.05 + nozzle / 4 + FITS[fit], CLEARANCES_MM[0]), CLEARANCES_MM[1]), 3)


def split(
    part,
    out: Path,
    bed: tuple[float, float, float],
    room: Room,
    cuts: list[Cut] | None = None,
    printing: Printing = Printing(),
    supports: str = "none",
    clearance: float | None = None,
    front: str | None = None,
    source: str = "",
    count_filaments=None,
) -> Split:
    """Cut a built design and write its pieces to `out`/split. Without `cuts` the fewest that make every
    piece fit are chosen. `count_filaments` takes slots as `bodies.assign` fills them, and says how many
    filaments that is on one bed; by default each slot is one."""
    count_filaments = count_filaments or len
    clearance = clearance_for(printing.nozzle) if clearance is None else clearance
    if not CLEARANCES_MM[0] <= clearance <= CLEARANCES_MM[1]:
        raise DesignError(f"The gap around a peg can be {CLEARANCES_MM[0]:g} to {CLEARANCES_MM[1]:g} mm.")
    colours = bodies_of(part)
    listed, _ = assign(colours, printing)
    whole = _mesh_of(part, colours)
    slots: dict = {}
    assign(colours, printing, slots)
    filaments = count_filaments(slots)
    limits = _limits(room, bed, whole, filaments)
    chosen = choose(whole, limits) if cuts is None else _checked(cuts, whole)

    parts = _pieces(whole, chosen)
    if len(parts) > MOST_PIECES:
        raise DesignError(f"These cuts make {len(parts)} pieces. It can be up to {MOST_PIECES}. Take a cut away, or move one.")
    for piece in parts:
        piece.turn = _way_up(piece, chosen, room, bed, supports)
    joints = _joints(parts, chosen, clearance)

    folder = out / FOLDER
    shutil.rmtree(folder, ignore_errors=True)
    folder.mkdir(parents=True)
    _cut_solids(part, colours, parts)
    names = _names(parts, chosen, front)
    pieces, stand = [], []
    for number, (one, name) in enumerate(zip(parts, names), 1):
        found = _write_piece(one, folder / f"piece-{number}", printing, supports, bed, source)
        size = tuple(round(v, 3) for v in found["size"])
        pieces.append(SplitPiece(number, name, size, round(found["volume"], 1), bool(one.turn.any()), 0, (0.0, 0.0), found["checks"], found["bodies"]))
        stand.append(_Stand(f"piece {number}", size, 1, found["slots"]))
    pegs = _write_pegs(joints, folder, colours, printing, source)
    stand += [_Stand(f"{peg.across:g} mm peg", peg.size, peg.count, _slots_of(peg.bodies, printing)) for peg in pegs]
    for number, cut in enumerate(chosen, 1):
        _write_band(whole, cut, folder / f"cut-{number}.pkvm", source)

    beds = _beds(stand, room, supports, count_filaments, first_loose=len(pieces))
    order = [[f"piece-{m + 1}" if m < len(pieces) else f"peg-{m + 1 - len(pieces)}" for m in members] for members, _ in beds]
    for number, (members, standing) in enumerate(beds, 1):
        for member, places in zip(members, standing.places):
            if member < len(pieces):
                pieces[member].bed, pieces[member].place = number, tuple(places[0].tolist())
            else:
                peg = pegs[member - len(pieces)]
                peg.bed, peg.places = number, [tuple(place) for place in places.tolist()]
    corners = np.round(np.array(whole.bounding_box()).reshape(2, 3), 3).tolist()
    result = Split(chosen, corners, clearance, pieces, pegs, joints, len(beds), order, _problem(pieces, stand, room, bed, supports, count_filaments), _notes(pieces, joints))
    (folder / REPORT).write_text(json.dumps(asdict(result), indent=1))
    return result


# ---------------------------------------------------------------- where to cut


def filaments_on(library, config):
    """How many filaments some slots are on one bed, as the slicer shares them out."""
    from .slicer import SliceError, shared

    def count(slots: dict) -> int:
        try:
            return len(shared(library, config, slots)[0])
        except SliceError:  # which the slicer says when it comes to it
            return len(slots)

    return count


def _limits(room: Room, bed, whole: m3d.Manifold, filaments: int) -> list[tuple[float, float, float]]:
    """How big a piece can be. In several filaments the prime tower takes a strip of the bed, along one side or the other."""
    left, front, right, back = room.usable
    across, deep, tall = right - left, back - front, bed[2] - TOP_MM
    for l, f, r, b in room.off_limits:  # a corner the printer keeps: pieces go beside it, the way that leaves more
        if min(across, r - left, right - l) > 0 and min(r - left, b - front) > 0:
            beside, behind = max(l - left, right - r), max(f - front, back - b)
            across, deep = (beside, deep) if beside * deep >= behind * across else (across, behind)
    if filaments < 2:
        return [(across, deep, tall)]
    height = min(_size(whole)[2], tall)
    tower = lay_out(room, (1, 1, height), 1, filaments).tower
    if tower is None:
        return [(across, deep, tall)]
    from .copies import GAP_MM, TREE_GAP_MM, _towers

    strip = max(tower[2] - tower[0] for tower in _towers(room, height, filaments) if tower) + max(GAP_MM, TREE_GAP_MM)
    return [(across - strip, deep, tall), (across, deep - strip, tall)]


def choose(whole: m3d.Manifold, limits: list[tuple[float, float, float]]) -> list[Cut]:
    """The fewest cuts that make every piece fit, each where the face it leaves is best to join. An
    object that fits already is cut once, across its longest side."""
    size = _size(whole)
    counts = [[max(math.ceil(side / most - 1e-6), 1) for side, most in zip(size, limit)] for limit in limits]
    at = min(range(len(limits)), key=lambda index: (math.prod(counts[index]), sum(counts[index])))
    count, limit = counts[at], limits[at]
    if math.prod(count) > MOST_PIECES:
        raise DesignError(f"The object is too big to split: it would take more than {MOST_PIECES} pieces. Make it smaller.")
    if math.prod(count) == 1:
        longest = int(np.argmax(size))
        count = [2 if axis == longest else 1 for axis in range(3)]
    return [Cut(AXES[axis], at) for axis in range(3) for at in _places(whole, axis, count[axis], limit[axis])]


def _places(whole: m3d.Manifold, axis: int, count: int, most: float) -> list[float]:
    if count < 2:
        return []
    turned = whole.transform(_frame(axis))
    low, high = turned.bounding_box()[2], turned.bounding_box()[5]
    length = high - low
    step = length / count
    steps, scores = [], []
    for number in range(1, count):
        first = max(high - (count - number) * most, low + THINNEST_MM, low + (number - 0.5) * step)
        last = min(low + number * most, high - THINNEST_MM, low + (number + 0.5) * step)
        even = low + number * step
        places = np.unique(np.round([even, *np.linspace(first, last, CANDIDATES)], 1)) if last - first > 0.2 else np.array([even])
        places = places[(places >= first - 1e-6) & (places <= last + 1e-6)] if last - first > 0.2 else places
        steps.append(places)
        scores.append([_worth(turned, place) - 0.6 * abs(place - even) / step for place in places])
    best = [np.array(scores[0])]
    came: list[np.ndarray] = []
    for number in range(1, count - 1):
        gap = steps[number][:, None] - steps[number - 1][None, :]
        reach = np.where((gap <= most + 1e-6) & (gap >= THINNEST_MM), best[-1][None, :], -np.inf)
        came.append(reach.argmax(axis=1))
        best.append(np.array(scores[number]) + reach.max(axis=1))
    at = int(best[-1].argmax())
    found = [at]
    for back in reversed(came):
        found.append(int(back[found[-1]]))
    return [round(float(places[index]), 2) for places, index in zip(steps, reversed(found))]


def _worth(turned: m3d.Manifold, at: float) -> float:
    """How good a face a cut here leaves: room for pegs, in few separate pieces, away from a wall that lies along it."""
    behind, ahead = turned.slice(at - 0.05), turned.slice(at + 0.05)
    face = behind ^ ahead
    if face.area() < 1:
        return -2.0
    pegs = 0.0
    for rank, (large, _) in enumerate(PEGS):
        depth = large * DEPTH + WALL_MM
        solid = face ^ turned.slice(at - depth) ^ turned.slice(at + depth)
        if not solid.offset(-(0.6 * large + WALL_MM), m3d.JoinType.Miter).is_empty():
            pegs = 1.0 - 0.12 * rank
            break
    near = [turned.slice(at + by).area() for by in (-3.0, 3.0)]
    change = abs(near[0] - near[1]) / max(*near, 1.0)
    return pegs - 0.5 * change - 0.1 * min(len(face.decompose()) - 1, 5)


def _checked(cuts: list[Cut], whole: m3d.Manifold) -> list[Cut]:
    """The cuts someone chose, in order along each side, if the object can be cut there."""
    if not 1 <= len(cuts) <= MOST_CUTS:
        raise DesignError(f"An object can be split with 1 to {MOST_CUTS} cuts.")
    box = whole.bounding_box()
    ordered = sorted(cuts, key=lambda cut: (AXES.index(cut.axis), cut.at))
    for number, cut in enumerate(ordered, 1):
        axis = AXES.index(cut.axis)
        if not box[axis] + THINNEST_MM - 1e-6 <= cut.at <= box[axis + 3] - THINNEST_MM + 1e-6:
            raise DesignError(f"Cut {number} no longer goes through the object, or is within {THINNEST_MM:g} mm of its end. Move it, or choose new cuts.")
        before = ordered[number - 2] if number > 1 else None
        if before and before.axis == cut.axis and cut.at - before.at < THINNEST_MM - 1e-6:
            raise DesignError(f"Cuts {number - 1} and {number} are less than {THINNEST_MM:g} mm apart. Move one, or take it away.")
    return ordered


# ---------------------------------------------------------------- the pieces


@dataclass
class _Part:
    """A piece while it is made."""

    cell: tuple[int, int, int]  # between which cuts it is, along each axis
    box: np.ndarray  # (2, 3): the corners of that room, some beyond the object
    mesh: m3d.Manifold
    turn: np.ndarray = field(default_factory=lambda: np.zeros(3))  # the way its cut face looks that it stands on, or zeros
    tools: list["_Hole"] = field(default_factory=list)
    around: list[m3d.Manifold] = field(default_factory=list)  # the holes with the walls they need
    solids: list[tuple[int, object]] = field(default_factory=list)  # which body each belongs to, and its shape
    colours: list[Body] = field(default_factory=list)  # the design's bodies, if it is in several colours

    @property
    def up(self) -> np.ndarray:
        return -self.turn if self.turn.any() else UP

    @property
    def rotation(self) -> np.ndarray:
        """From the object's own coordinates to those of the bed."""
        if not self.turn.any() or self.up[2] > 0.5:
            return np.eye(3)
        up = self.up
        right = np.array([1.0, 0, 0]) if abs(up[0]) < 0.5 else np.array([0, 1.0, 0])
        return np.array([right, np.cross(up, right), up])


def _pieces(whole: m3d.Manifold, cuts: list[Cut]) -> list[_Part]:
    box = np.array(whole.bounding_box()).reshape(2, 3)
    edges = [[box[0][i] - 1.0, *(cut.at for cut in cuts if cut.axis == AXES[i]), box[1][i] + 1.0] for i in range(3)]
    found = []
    # From the bottom up, and in each level from the front left.
    for z, y, x in product(*(range(len(edges[i]) - 1) for i in (2, 1, 0))):
        low = np.array([edges[i][n] for i, n in enumerate((x, y, z))])
        high = np.array([edges[i][n + 1] for i, n in enumerate((x, y, z))])
        room = m3d.Manifold.cube(tuple(high - low)).translate(tuple(low))
        for mesh in (whole ^ room).decompose():
            if mesh.volume() < 1e-3:
                continue
            if mesh.volume() < LEAST_MM3:
                raise DesignError("A cut leaves a piece too small to print. Move it a little.")
            found.append(_Part((x, y, z), np.array([low, high]), mesh))
    return found


def _way_up(piece: _Part, cuts: list[Cut], room: Room, bed, supports: str) -> np.ndarray:
    """Which cut face the piece stands on, as the way that face looks, or zeros for the way up it is in the object. It is turned
    only if it cannot stand as it is, or would have a steep overhang that it does not have standing on a cut."""
    def quality(turn: np.ndarray) -> tuple[float, float, bool, bool]:
        standing = _Part(piece.cell, piece.box, piece.mesh, turn)
        mesh = as_trimesh(piece.mesh.transform(_placed(standing.rotation)))
        mesh.apply_translation((0, 0, -mesh.bounds[0][2]))
        flat = (mesh.triangles[:, :, 2].max(axis=1) < 0.01) & (mesh.face_normals[:, 2] < -0.999)
        steep = (mesh.face_normals[:, 2] < -math.cos(math.radians(45))) & (mesh.triangles[:, :, 2].max(axis=1) >= 0.01)
        fits = _stands(room, bed, mesh.extents, 1)
        contact = float(mesh.area_faces[flat].sum())
        return float(mesh.area_faces[steep].sum()), contact, fits and contact >= 1, mesh.extents[2] < STEADY * math.sqrt(contact)

    as_is = np.zeros(3)
    overhang, _, stands, _ = quality(as_is)
    if stands and (overhang <= 25 or supports != "none"):
        return as_is
    best, turned = None, as_is
    low, high = np.array(piece.mesh.bounding_box()).reshape(2, 3)
    for cut in cuts:
        axis = AXES.index(cut.axis)
        for end, way in ((low, -1.0), (high, 1.0)):
            if abs(end[axis] - cut.at) > 1e-3 or (axis == 2 and way < 0):
                continue
            look = np.zeros(3)
            look[axis] = way
            steep, flat, good, steady = quality(look)
            if good and (not stands or (steady and steep < 0.5 * overhang)) and (best is None or (steep, -flat) < best):
                best, turned = (steep, -flat), look
    return turned


# ---------------------------------------------------------------- pegs and their holes


@dataclass
class _Hole:
    """The hole in one piece: blocks that are cut out of it, each between two outlines with as many corners."""

    blocks: list[tuple[np.ndarray, np.ndarray]]

    @property
    def mesh(self) -> m3d.Manifold:
        return m3d.Manifold.batch_boolean([m3d.Manifold.hull_points(np.concatenate(block)) for block in self.blocks], m3d.OpType.Add)

    @property
    def solids(self) -> list[Solid]:
        return [_loft(*block) for block in self.blocks]


def outline(across: float, grown: float = 0.0, roof: tuple[int, int] | None = None) -> np.ndarray:
    """The outline of a peg, a square with its corners cut off at 45 degrees, made bigger by `grown` all round. With a `roof` that side
    comes to a point instead of a flat, so that it prints over nothing."""
    half, corner = across / 2 + grown, across / 4 + grown * (2 - math.sqrt(2))
    flat = half - corner
    points = [(half, -flat), (half, flat), (flat, half), (-flat, half), (-half, flat), (-half, -flat), (-flat, -half), (flat, -half)]
    if roof is None:
        return np.array(points)
    # Drawn with the roof up, and the flat's two ends brought together over the middle.
    peak = flat + ROOF * half
    points[2], points[3] = (1e-3, peak), (-1e-3, peak)
    c, s = roof[1], -roof[0]
    return np.array([(c * x - s * y, s * x + c * y) for x, y in points])


def _hole(across: float, clearance: float, at: np.ndarray, axis: int, plane: float, way: int, up: np.ndarray, wall: float = 0.0) -> _Hole:
    """The hole in the piece that lies `way` of the cut, for a peg whose middle is `at` on it. With a
    `wall`, the hole and that much around it."""
    frame = _frame(axis)[:, :3]
    along = frame @ up  # which way is up as it prints, in the cut's own coordinates
    opens_down = along[2] * way > 0.5
    roof = None if abs(along[2]) > 0.5 else (round(along[0]), round(along[1]))
    depth = across * DEPTH
    ring = outline(across, clearance + wall, roof)

    def world(points: np.ndarray, deep: float) -> np.ndarray:
        return np.column_stack([points + at, np.full(len(points), plane + way * deep)]) @ frame

    # A little outside the piece, so that the cut leaves no skin over the opening.
    blocks = [(world(ring, -0.05), world(ring, depth + wall))]
    if not wall:
        blocks.append((world(outline(across, clearance + EDGE_MM + 0.05, roof), -0.05), world(ring, EDGE_MM)))
    if opens_down:
        half = across / 2 + clearance + wall
        blocks.append((world(ring, depth + wall), world(ring * (0.1 / half), depth + wall + ROOF * (half - 0.1))))
    return _Hole(blocks)


def _joints(parts: list[_Part], cuts: list[Cut], clearance: float) -> list[Joint]:
    """Where pieces meet at each cut, with the holes cut for the pegs there is room for."""
    found = []
    for number, cut in enumerate(cuts, 1):
        axis = AXES.index(cut.axis)
        frame = _frame(axis)
        before = [(i, p) for i, p in enumerate(parts) if abs(p.box[1][axis] - cut.at) < 1e-6]
        after = [(i, p) for i, p in enumerate(parts) if abs(p.box[0][axis] - cut.at) < 1e-6]
        for (i, one), (j, other) in product(before, after):
            if any(one.cell[k] != other.cell[k] for k in range(3) if k != axis):
                continue
            pair = one.mesh.transform(frame), other.mesh.transform(frame)
            face = pair[0].slice(cut.at - 0.01) ^ pair[1].slice(cut.at + 0.01)
            if face.area() < 1:
                continue
            pegs = _pegs(face, pair, (one, other), axis, cut.at, clearance)
            for across, at in pegs:
                for piece, way in ((one, -1), (other, 1)):
                    piece.tools.append(_hole(across, clearance, at, axis, cut.at, way, piece.up))
                    piece.around.append(_hole(across, clearance, at, axis, cut.at, way, piece.up, WALL_MM).mesh)
            found.append(Joint(number, (i + 1, j + 1), [across for across, _ in pegs]))
    return found


def _pegs(face, pair, pieces, axis: int, plane: float, clearance: float) -> list[tuple[float, np.ndarray]]:
    """The largest two pegs of different sizes there is room for, as far apart as they go; or one; or none."""
    kept: dict = {}

    def fits(across: float, at: np.ndarray) -> bool:
        """Whether the holes leave a wall all round in both pieces, and keep clear of the holes of other joints."""
        key = across, *np.round(at, 3)
        if key not in kept:
            kept[key] = all(
                (tool := _hole(across, clearance, at, axis, plane, way, piece.up, WALL_MM).mesh.trim_by_plane(tuple(way * _axis(axis)), way * plane + 0.02) - piece.mesh).volume() < 0.05
                and not any((_hole(across, clearance, at, axis, plane, way, piece.up, WALL_MM).mesh ^ other).volume() > 0.01 for other in piece.around)
                for piece, way in zip(pieces, (-1, 1))
            )
        return kept[key]

    def places(across: float, spare: float) -> np.ndarray:
        depth = across * DEPTH
        solid = face
        for by in (0.5, 1.0):
            solid = solid ^ pair[0].slice(plane - by * depth) ^ pair[1].slice(plane + by * depth)
        inside = solid.offset(-(0.56 * (across + 2 * clearance) + WALL_MM + spare), m3d.JoinType.Miter)
        points = [point for ring in inside.to_polygons() for point in _along(np.asarray(ring))]
        return np.array(points).reshape(-1, 2)

    single = None
    for large, small in PEGS:
        for spare in SPARE_WALL_MM:
            ones, others = places(large, spare), places(small, spare)
            if not len(ones) or not len(others):
                continue
            apart = np.linalg.norm(ones[:, None] - others[None, :], axis=2)
            least = 0.75 * (large + small) + 2 * clearance + 2 * WALL_MM
            tried = 0
            for flat in np.argsort(-apart, axis=None):
                i, j = np.unravel_index(flat, apart.shape)
                if apart[i, j] < least or tried >= TRIES:
                    break
                tried += 1
                if fits(large, ones[i]) and fits(small, others[j]):
                    return [(large, ones[i]), (small, others[j])]
            if single is None:
                middle = (ones.min(axis=0) + ones.max(axis=0)) / 2
                nearest = ones[np.argsort(np.linalg.norm(ones - middle, axis=1))][:TRIES]
                single = next(((large, at) for at in nearest if fits(large, at)), None)
    return [single] if single else []


def _along(ring: np.ndarray, most: int = 24) -> np.ndarray:
    """Points around an outline: its corners, and between them where they are far apart."""
    following = np.roll(ring, -1, axis=0)
    lengths = np.linalg.norm(following - ring, axis=1)
    pitch = max(lengths.sum() / most, 0.5)
    points = [start + (end - start) * share for start, end, length in zip(ring, following, lengths) for share in np.arange(0, 1, 1 / max(math.ceil(length / pitch), 1))]
    return np.array(points)[:: max(len(points) // (2 * most), 1)]


def peg(across: float) -> Solid:
    """A peg lying on the bed along X, its ends a little narrower."""
    length = 2 * (across * DEPTH - END_GAP_MM)
    ring, narrow = outline(across), outline(across, -EDGE_MM)
    ends = [(narrow, -length / 2), (ring, EDGE_MM - length / 2), (ring, length / 2 - EDGE_MM), (narrow, length / 2)]
    rings = [np.column_stack([np.full(len(points), x), points[:, 0], points[:, 1] + across / 2]) for points, x in ends]
    first, *rest = [_loft(a, b) for a, b in zip(rings, rings[1:])]
    return first.fuse(*rest).clean()


def _loft(low: np.ndarray, high: np.ndarray) -> Solid:
    wires = [Wire.make_polygon([Vector(*map(float, point)) for point in ring], close=True) for ring in (low, high)]
    return Solid.loft(wires, ruled=True)


# ---------------------------------------------------------------- cutting and writing


def _cut_solids(part, colours: list[Body], parts: list[_Part]) -> None:
    """Cut the design's own shape as the mesh of it was cut, and make the holes."""
    shapes = [body.shape for body in colours] or [part]
    is_manifold = is_mesh(part)
    for piece in parts:
        piece.colours = colours
        siblings = [other for other in parts if other.cell == piece.cell]
        holes = [hole.mesh for hole in piece.tools] if is_manifold else [solid for hole in piece.tools for solid in hole.solids]
        if is_manifold:
            for number, shape in enumerate(shapes):
                shape = shape if isinstance(shape, m3d.Manifold) else piece.mesh
                inside = shape ^ piece.mesh
                if inside.volume() > 1e-3:
                    piece.solids.append((number, m3d.Manifold.batch_boolean([inside, *holes], m3d.OpType.Subtract)))
            continue
        low, high = piece.box
        room = Pos(*((low + high) / 2)) * Box(*(high - low))
        for number, shape in enumerate(shapes):
            for one in shape.solids():
                for inside in _solids(one.intersect(room)):
                    if len(siblings) > 1 and not _belongs(inside, piece, siblings):
                        continue
                    piece.solids += [(number, left) for left in (_solids(inside.cut(*holes)) if holes else [inside])]
    for piece in parts:
        if piece.tools:
            piece.mesh = m3d.Manifold.batch_boolean([piece.mesh, *(hole.mesh for hole in piece.tools)], m3d.OpType.Subtract)
        if not piece.solids:
            raise DesignError("The object could not be cut there. Move the cut a little.")


def _solids(found) -> list[Solid]:
    if found is None:
        return []
    shapes = found if isinstance(found, (list, tuple)) or not hasattr(found, "solids") else [found]
    return [one for shape in shapes for one in shape.solids() if one.volume > 1e-3]


def _belongs(shape: Solid, piece: _Part, siblings: list[_Part]) -> bool:
    mesh = solid(shape)
    return max(siblings, key=lambda other: (mesh ^ other.mesh).volume()) is piece


def _write_piece(piece: _Part, folder: Path, printing: Printing, supports: str, bed, source: str) -> dict:
    """Write a piece as it stands on the bed, its middle over the origin, and check it."""
    folder.mkdir()
    turned = piece.mesh.transform(_placed(piece.rotation))
    low, high = np.array(turned.bounding_box()).reshape(2, 3)
    shift = np.array([-(low[0] + high[0]) / 2, -(low[1] + high[1]) / 2, -low[2]])
    meshes = isinstance(piece.solids[0][1], m3d.Manifold)
    place = _placed(piece.rotation, shift)
    where = None if meshes else _location(piece.rotation, shift)
    colours = piece.colours
    by_body: dict[int, list] = {}
    for number, shape in piece.solids:
        by_body.setdefault(number, []).append(shape.transform(place) if meshes else shape.moved(where))
    bodies = [
        Body(colours[number].label, colours[number].colour, shapes[0] if meshes else Compound(shapes)) for number, shapes in sorted(by_body.items())
    ] if colours else []
    listed, _ = assign(bodies, printing)
    mesh = as_trimesh(piece.mesh.transform(place))
    drawn = folder.with_suffix(".pkvm")
    if meshes:
        volume = float(mesh.volume)
        valid = bool(mesh.is_volume)
        viewport.write_mesh(mesh, drawn, source, None, bodies, listed)
        if not bodies:
            mesh.export(folder / "part.stl")
    else:
        shape = Compound([one for shapes in by_body.values() for one in shapes])
        volume, valid = shape.volume, all(one.is_valid for one in shape.solids())
        viewport.write_cad(shape, drawn, source, bodies, listed)
        if not bodies:
            export_stl(shape, folder / "part.stl", tolerance=STL_TOLERANCE_MM, angular_tolerance=STL_ANGULAR_TOLERANCE_RAD)
            mesh = trimesh.load_mesh(folder / "part.stl")
    save(folder, bodies, 0.0, STL_TOLERANCE_MM, STL_ANGULAR_TOLERANCE_RAD)
    size = tuple(float(v) for v in high - low)
    checks = [
        passed(valid, "valid solid", "the piece is a valid shape", "the piece is not a valid shape; move the cut a little"),
        _fits_check(size, bed),
        *_mesh_checks(mesh, volume, supports, False),
    ]
    if bodies:
        open_ones = [body.label for body in saved(folder) if not trimesh.Trimesh(*body.mesh(), process=False).is_watertight]
        closed = passed(not open_ones, "watertight mesh", "the exported mesh of every body is closed", "the exported mesh of a body has open edges; move the cut a little")
        checks = [closed if check.name == "watertight mesh" else check for check in checks]
    return {"size": size, "volume": float(volume), "checks": checks, "bodies": listed, "slots": _slots_of(bodies, printing)}


def _slots_of(bodies, printing: Printing) -> list[tuple[str, str | None]]:
    """The filaments and colours a piece is printed in."""
    slots: dict = {}
    assign([body if isinstance(body, Body) else Body(body["label"], body["design_colour"], None) for body in bodies], printing, slots)
    return list(slots)


def _write_pegs(joints: list[Joint], folder: Path, colours: list[Body], printing: Printing, source: str) -> list[Peg]:
    """One folder for each size of peg. In a design in several colours they are in that of its largest body."""
    counts: dict[float, int] = {}
    for joint in joints:
        for across in joint.pegs:
            counts[across] = counts.get(across, 0) + 1
    main = max(colours, key=lambda body: body.shape.volume() if body.is_mesh else body.shape.volume, default=None)
    found = []
    for number, (across, count) in enumerate(sorted(counts.items(), reverse=True), 1):
        shape, place = peg(across), folder / f"peg-{number}"
        place.mkdir()
        bodies = [Body(main.label, main.colour, Compound([shape]))] if main else []
        listed, _ = assign(bodies, printing)
        viewport.write_cad(Compound([shape]), place.with_suffix(".pkvm"), source, bodies, listed)
        save(place, bodies, 0.0, STL_TOLERANCE_MM, STL_ANGULAR_TOLERANCE_RAD)
        if not bodies:
            export_stl(shape, place / "part.stl", tolerance=STL_TOLERANCE_MM, angular_tolerance=STL_ANGULAR_TOLERANCE_RAD)
        size = shape.bounding_box().size
        found.append(Peg(across, (round(size.X, 3), round(size.Y, 3), round(size.Z, 3)), count, 0, [], listed))
    return found


BAND_MM = (0.8, 1.2)  # how far the mark of a cut stands out of the object in the 3D view, and how wide it is


def _write_band(whole: m3d.Manifold, cut: Cut, out: Path, source: str) -> None:
    """A thin band around the object where it is cut, which the 3D view draws. It is never printed."""
    axis = AXES.index(cut.axis)
    size = max(_size(whole)) / 256
    stands_out, wide = (max(v, v * size) for v in BAND_MM)
    turned = whole.transform(_frame(axis))
    face = turned.slice(cut.at - 0.01) + turned.slice(cut.at + 0.01)
    ring = (face.offset(stands_out, m3d.JoinType.Miter) - face.offset(-0.05, m3d.JoinType.Miter)).simplify(0.01)
    band = m3d.Manifold.extrude(ring, wide).translate((0, 0, cut.at - wide / 2)).transform(_placed(_frame(axis)[:, :3].T))
    viewport.write_mesh(as_trimesh(band), out, source)


# ---------------------------------------------------------------- beds


@dataclass
class _Stand:
    name: str
    size: tuple[float, float, float]
    count: int
    slots: list[tuple[str, str | None]]


def _beds(stand: list[_Stand], room: Room, supports: str, count_filaments, first_loose: int) -> list[tuple[list[int], object]]:
    """Which pieces share a bed: the biggest first, each on the first bed it finds room on, and then the pegs. Where they stand
    is where `slicer.slice_pieces` puts them, given them in this order."""
    beds: list[list[int]] = []

    def standing(members: list[int]):
        slots: dict = {}
        for member in members:
            for slot in stand[member].slots:
                slots.setdefault(slot, len(slots) + 1)
        return lay_out_pieces(room, [Footprint(stand[m].size, stand[m].count) for m in members], count_filaments(slots), supports)

    pieces = sorted(range(first_loose), key=lambda m: -stand[m].size[0] * stand[m].size[1])
    for member in [*pieces, *range(first_loose, len(stand))]:
        colours = set(stand[member].slots)
        # A bed that has its filaments already first, so that nothing is printed in more of them than it has to be.
        shared = sorted(beds, key=lambda bed: not colours <= {slot for m in bed for slot in stand[m].slots})
        for bed in shared:
            # Pieces in turn; a peg wherever between them it finds room.
            tried = [sorted([*bed, member])] if member < first_loose else [[*bed[:at], member, *bed[at:]] for at in range(len(bed), 0, -1)]
            if fitting := next((order for order in tried if not any(standing(order).left_out)), None):
                bed[:] = fitting
                break
        else:
            beds.append([member])
    beds.sort()
    return [(bed, standing(bed)) for bed in beds]


def _stands(room: Room, bed, size, filaments: int) -> bool:
    """Whether an object finds room by itself, with the prime tower if it needs one."""
    left, front, right, back = room.usable
    if size[0] > right - left + 1e-3 or size[1] > back - front + 1e-3 or size[2] > bed[2]:
        return False
    return filaments < 2 or lay_out(room, size, 1, filaments).tower is not None


def _problem(pieces: list[SplitPiece], stand: list[_Stand], room: Room, bed, supports: str, count_filaments) -> str:
    big = []
    for piece, one in zip(pieces, stand):
        slots = {slot: number for number, slot in enumerate(one.slots, 1)}
        if not _stands(room, bed, one.size, count_filaments(slots)):
            big.append(piece.number)
    if big:
        left, front, right, back = room.usable
        towers = any(len(stand[number - 1].slots) > 1 for number in big)
        most = f"{_mm((right - left, back - front, bed[2]))} mm"
        return f"{_named(big)} {'is' if len(big) == 1 else 'are'} still too big for the bed, which holds up to {most}{' less room for the prime tower' if towers else ''}. Move a cut, or add one."
    if failed := [piece for piece in pieces if piece.failed]:
        check = next(check for check in failed[0].checks if check.status == "fail")
        return f"{_named([piece.number for piece in failed])} cannot be printed: {check.detail}. Move a cut."
    return ""


def _named(numbers: list[int]) -> str:
    return f"Piece {numbers[0]}" if len(numbers) == 1 else f"Pieces {', '.join(map(str, numbers[:-1]))} and {numbers[-1]}"


def _notes(pieces: list[SplitPiece], joints: list[Joint]) -> list[str]:
    notes = []

    def where(some: list[Joint]) -> str:
        return ", ".join(f"{a} and {b}" for a, b in (joint.pieces for joint in some[:4])) + (f", and {len(some) - 4} more" if len(some) > 4 else "")

    if bare := [joint for joint in joints if not joint.pegs]:
        notes.append(f"No pegs between pieces {where(bare)}: the walls there are too thin for a hole. Line up the edges by hand and glue them.")
    if single := [joint for joint in joints if len(joint.pegs) == 1]:
        notes.append(f"Only one peg between pieces {where(single)}, since there is no room for two. It does not stop them from turning, so check the outside edges before you glue.")
    if turned := [piece.number for piece in pieces if piece.turned]:
        notes.append(f"{_named(turned)} {'stands' if len(turned) == 1 else 'stand'} on a cut face, which needs fewer supports than the way up {'it is' if len(turned) == 1 else 'they are'} in the object.")
    return notes


# ---------------------------------------------------------------- names


def _names(parts: list[_Part], cuts: list[Cut], front: str | None) -> list[str]:
    """Where each piece is in the object, in words, as someone in front of it would say."""
    called = side_names(front)
    counts = [sum(cut.axis == axis for cut in cuts) + 1 for axis in AXES]

    def word(axis: int, index: int) -> str:
        low, high = called["-" + "XYZ"[axis]], called["+" + "XYZ"[axis]]
        if index == 0:
            return low
        if index == counts[axis] - 1:
            return high
        if counts[axis] == 3:
            return "middle"
        # Counted from the side that people start from.
        start, number = (high, counts[axis] - index) if high in ("left", "front") else (low, index + 1)
        return f"{_ordinal(number)} from the {start}"

    names = [", ".join(word(axis, piece.cell[axis]) for axis in range(3) if counts[axis] > 1) for piece in parts]
    seen: dict[str, int] = {}
    for index, name in enumerate(names):
        if names.count(name) > 1:
            seen[name] = seen.get(name, 0) + 1
            names[index] = f"{name}, part {seen[name]}"
    return names


def _ordinal(number: int) -> str:
    return {1: "first", 2: "second", 3: "third"}.get(number, f"{number}th")


# ---------------------------------------------------------------- reading it back to slice it


def beds_in(out: Path) -> int:
    return _read(out)["beds"]


def pieces_on(out: Path, bed: int, printing: Printing) -> list:
    """What is printed on one bed, as `slicer.slice_pieces` takes it, in the order that stands it where `split` said."""
    from .slicer import Piece

    found = _read(out)
    if found["problem"]:
        raise DesignError(found["problem"])
    if not 1 <= bed <= found["beds"]:
        raise DesignError(f"The split has {found['beds']} beds, not {bed}.")
    folder, listed = out / FOLDER, []
    # The slicer runs outside the sandbox that design code runs in, so nothing in the list is followed anywhere else.
    if not all(re.fullmatch(r"(piece|peg)-[1-9]\d?", str(place)) for place in found["order"][bed - 1]):
        raise DesignError("The list of pieces cannot be read. Split the object again.")
    counts = {f"peg-{number}": peg["count"] for number, peg in enumerate(found["pegs"], 1)}
    for place in found["order"][bed - 1]:
        kind, number = place.split("-")
        name, count = f"{kind.capitalize()} {int(number)}", counts.get(place, 1)
        bodies: list[SavedBody] = saved(folder / place)
        listed.append(Piece(name, None if bodies else folder / place / "part.stl", bodies, printing, count))
    return listed


def _read(out: Path) -> dict:
    report = out / FOLDER / REPORT
    if not report.is_file():
        raise DesignError("The object has not been split yet.")
    return json.loads(report.read_text())


def slice_bed(config, out: Path, name: str, bed: int, process: str | None = None, overrides: dict[str, str] | None = None, filament: str | None = None):
    """Slice what is on one bed into a print file of its own."""
    from .slicer import SliceError, slice_pieces

    try:
        pieces = pieces_on(out, bed, Printing.of(config, filament=filament))
    except (DesignError, OSError, LookupError, TypeError, ValueError) as problem:
        raise SliceError(str(problem) if isinstance(problem, DesignError) else "The list of pieces cannot be read. Split the object again.") from None
    return slice_pieces(config, pieces, bed_folder(out, bed), sliced_name(name, bed), process, overrides, placed=True)


def bed_folder(out: Path, bed: int) -> Path:
    """Where the slice of one bed goes."""
    return out / FOLDER / f"bed-{bed}"


def sliced_name(name: str, bed: int) -> str:
    return f"{name}-bed-{bed}"


# ---------------------------------------------------------------- geometry


def _mesh_of(part, colours: list[Body]) -> m3d.Manifold:
    if is_mesh(part):
        try:
            return joined(colours) if colours else manifold(part.vertices, part.faces)
        except m3d.ManifoldError:
            raise DesignError("This model’s mesh is not closed, so it cannot be cut into pieces.") from None
    try:
        return m3d.Manifold.batch_boolean([solid(one) for one in (joined(colours) if colours else part).solids()], m3d.OpType.Add)
    except m3d.ManifoldError:
        raise DesignError("The object’s surface does not close up, so it cannot be cut into pieces. Fix the design first.") from None


def _size(mesh: m3d.Manifold) -> np.ndarray:
    box = np.array(mesh.bounding_box()).reshape(2, 3)
    return box[1] - box[0]


def _axis(axis: int) -> np.ndarray:
    return np.eye(3)[axis]


def _frame(axis: int) -> np.ndarray:
    """(3, 4): turns the object so that this axis points up, and the next two are X and Y."""
    return _placed(np.eye(3)[[(axis + 1) % 3, (axis + 2) % 3, axis]])


def _placed(rotation: np.ndarray, shift=(0.0, 0.0, 0.0)) -> np.ndarray:
    return np.column_stack([rotation, shift])


def _location(rotation: np.ndarray, shift: np.ndarray) -> Location:
    return Location(Plane(origin=tuple(shift), x_dir=tuple(rotation[:, 0]), z_dir=tuple(rotation[:, 2])))


def _mm(values) -> str:
    return " x ".join(f"{round(v, 1):g}" for v in values)
