"""Where several copies of one object stand on the bed, and where different objects stand together.

The app shows them where this puts them, and the slicer is told to print them there, so the
two cannot disagree. Copies of one object stand in rows, all turned the way the object was modeled. How
many fit is how many of the object's bounding box there is room for that way.

Different objects are `Footprint`s, each with a size and a count, and `lay_out_pieces` finds room for all of
them. A piece is anything that is printed as one object: another design, or one of the parts an object
too big for the bed is cut into. Nothing here knows which.
"""

import math
from dataclasses import dataclass
from itertools import product
from typing import NamedTuple

import numpy as np

MOST = 200  # copies that can be asked for
GAP_MM = 6.0  # between two copies, or a copy and the prime tower
TREE_GAP_MM = 10.0  # the same with tree supports, whose trunks can stand beside the object
EDGE_MM = 3.0  # kept clear along the bed's edges
OFF_LIMITS_MM = 2.0  # and around where the printer does not let an object stand
# Bambu Studio's prime tower is about square. How wide it is hangs on the changes of filament a layer can have,
# and it is no narrower than its height needs. Both as measured, with its brim and something to spare.
TOWER_PER_CHANGE_MM = 20.0
TOWER_BY_HEIGHT = ((0, 100, 250, 350), (5, 20, 40, 60))
TOWER_BRIM_MM = 14.0
TOWER_CORNER_MM = 5.0  # from the outside of its brim to the corner by which it is placed

Rect = tuple[float, float, float, float]  # left, front, right, back


@dataclass(frozen=True)
class Room:
    """Where on a printer's bed an object can stand."""

    usable: Rect
    off_limits: tuple[Rect, ...] = ()

    @classmethod
    def of(cls, machine: dict, edge: float = EDGE_MM, around: float = OFF_LIMITS_MM) -> "Room":
        left, front, right, back = _around(machine["printable_area"])
        for area in machine.get("extruder_printable_area") or []:  # only where every nozzle reaches
            l, f, r, b = _around(area.split(","))
            left, front, right, back = max(left, l), max(front, f), min(right, r), min(back, b)
        area = machine.get("bed_exclude_area")
        off_limits = (_grown(_around(area), around),) if area else ()
        return cls((left + edge, front + edge, right - edge, back - edge), off_limits)

    def holds(self, size, middle) -> bool:
        """Whether an object of this size can stand with its middle here."""
        left, front, right, back = self.usable
        rect = (middle[0] - size[0] / 2, middle[1] - size[1] / 2, middle[0] + size[0] / 2, middle[1] + size[1] / 2)
        inside = rect[0] >= left - 1e-3 and rect[1] >= front - 1e-3 and rect[2] <= right + 1e-3 and rect[3] <= back + 1e-3
        return inside and not any(_overlap(rect, area) for area in self.off_limits)


@dataclass(frozen=True)
class Layout:
    places: np.ndarray  # (n, 2): the middle of each copy on the bed, the object itself first; as many as were asked for, or as fit
    fits: int  # how many there is room for; if that is fewer than were asked for, they cannot be printed at once
    tower: tuple[float, float] | None = None  # the corner of the prime tower, as Bambu Studio's settings have it

    @property
    def offsets(self) -> list[list[float]]:
        """How far each copy is from the object itself."""
        return np.round(self.places - self.places[0], 4).tolist()


def lay_out(room: Room, size, count: int, filaments: int = 1, supports: str = "none") -> Layout:
    """Find room for `count` copies of an object of this `size`, and with several filaments for the
    prime tower. They stand as close together as they can near the middle of the bed. The object itself
    is at the front right, where the view opens from, so that no copy hides it."""
    gap = TREE_GAP_MM if supports == "tree" else GAP_MM
    grids = _grids(room.usable, size, gap, count)
    towers = [(tower, [*room.off_limits, *([_grown(tower, gap)] if tower else [])]) for tower in _towers(room, float(size[2]), filaments)]

    def cells(grid: Grid, blocked: list[Rect]) -> np.ndarray:
        return _free(_cells(room.usable, size, gap, grid), size, blocked)

    largest = max((grid.columns * grid.rows for grid in grids), default=0)
    full = [(cells(grid, blocked), tower) for grid in grids if grid.columns * grid.rows == largest for tower, blocked in towers]
    places, tower = max(full, key=lambda found: len(found[0]), default=(np.empty((0, 2)), None))
    fits = len(places)
    if fits >= count:
        places, tower = next((free, tower) for grid in grids for tower, blocked in towers if len(free := cells(grid, blocked)) >= count)
    if not fits:  # it is the only thing on the bed, if it fits at all
        left, front, right, back = room.usable
        places, fits, tower = np.array([[(left + right) / 2, (front + back) / 2]]), 1, None
    corner = (round(tower[0] + TOWER_CORNER_MM, 3), round(tower[1] + TOWER_CORNER_MM, 3)) if tower else None
    return Layout(np.round(places[:count], 4), fits, corner)


@dataclass(frozen=True)
class Footprint:
    """One kind of thing on the bed: how big it is, and how many of it are printed."""

    size: tuple[float, float, float]  # mm, as it is modeled
    count: int = 1


@dataclass(frozen=True)
class Standing:
    """Where the pieces stand."""

    places: list[np.ndarray]  # for each piece, (n, 2): the middle of each of it on the bed; as many as were asked for, or as found room
    tower: tuple[float, float] | None = None  # as in `Layout`
    fits: int | None = None  # of one piece by itself, how many there is room for
    left_out: tuple[int, ...] = ()  # of each piece, how many found no room; if any did not, nothing is to be sliced

    @property
    def offsets(self) -> list[list[list[float]]]:
        """For each piece, how far the middle of each of it is from the middle of the first piece's first."""
        return [np.round(places - self.places[0][0], 4).tolist() for places in self.places]


def lay_out_pieces(room: Room, pieces: list[Footprint], filaments: int = 1, supports: str = "none") -> Standing:
    """Find room for every piece, and with several filaments for the prime tower. One piece stands as
    `lay_out` has its copies. Several stand in rows from the front right, the first piece first, so the
    design that the others were added to is where the view opens from; if they do not all fit in that
    order, the deepest go first. A piece that finds no room is left out, and the rest stand as they would
    without it."""
    if len(pieces) == 1:
        layout = lay_out(room, pieces[0].size, pieces[0].count, filaments, supports)
        return Standing([layout.places], layout.tower, layout.fits, (max(pieces[0].count - layout.fits, 0),))
    gap = TREE_GAP_MM if supports == "tree" else GAP_MM
    boxes = [(index, piece.size) for index, piece in enumerate(pieces) for _ in range(piece.count)]
    left, front, right, back = room.usable
    widest = max(size[0] for _, size in boxes)
    widths = sorted({max(share * (right - left), widest) for share in (0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 1.0)})
    orders = [boxes, sorted(boxes, key=lambda box: -box[1][1])]
    best, found = None, ([], None)
    for tower in _towers(room, max(float(size[2]) for _, size in boxes), filaments):
        blocked = [*room.off_limits, *([_grown(tower, gap)] if tower else [])]
        for turn, order in enumerate(orders):
            for width in widths:
                rects = _rows((right - width, front, right, back), [size for _, size in order], gap, blocked)
                rects = _middled(room.usable, rects, blocked)
                standing = [rect for rect in rects if rect]
                if not standing:
                    continue
                around = np.array(standing)
                across, deep = around[:, 2].max() - around[:, 0].min(), around[:, 3].max() - around[:, 1].min()
                off = abs(around[:, 0].min() + around[:, 2].max() - left - right) + abs(around[:, 1].min() + around[:, 3].max() - front - back)
                score = (-len(standing), turn, max(across, deep), across + deep, off)
                if best is None or score < best:
                    best, found = score, ([(index, rect) for (index, _), rect in zip(order, rects) if rect], tower)
    placed, tower = found
    places = [
        np.round(np.array([[(l + r) / 2, (f + b) / 2] for index, (l, f, r, b) in placed if index == piece]).reshape(-1, 2), 4)
        for piece in range(len(pieces))
    ]
    left_out = tuple(piece.count - len(found) for piece, found in zip(pieces, places))
    if not len(places[0]):  # the first is shown where it is modeled, whatever else is wrong
        places[0] = np.array([[(left + right) / 2, (front + back) / 2]])
    corner = (round(tower[0] + TOWER_CORNER_MM, 3), round(tower[1] + TOWER_CORNER_MM, 3)) if tower else None
    return Standing(places, corner, left_out=left_out)


def _rows(within: Rect, sizes: list, gap: float, blocked: list[Rect]) -> list[Rect | None]:
    """Stand boxes of these sizes in rows, each row from the right and the rows from the front, clear of
    what is `blocked`. Where each stands, or None for one that finds no room."""
    left, front, right, back = within
    edge, row, deep, past = right, front, 0.0, None  # where the next goes, how deep its row is so far, and where what blocks the row ends
    found: list[Rect | None] = []
    for size in sizes:
        across, depth = float(size[0]), float(size[1])
        before, rect = (edge, row, deep, past), None
        while rect is None and row + depth <= back + 1e-6:
            if edge - across < left - 1e-6:  # the row is full
                if not deep and past is None:
                    break
                edge, row, deep, past = right, (row + deep + gap) if deep else past, 0.0, None
                continue
            wanted = (edge - across, row, edge, row + depth)
            if hit := [area for area in blocked if _overlap(wanted, area)]:
                edge, past = min(area[0] for area in hit), min([area[3] for area in hit] + ([past] if past is not None else []))
                continue
            rect = wanted
        if rect is None:
            edge, row, deep, past = before
        else:
            edge, deep = edge - across - gap, max(deep, depth)
        found.append(rect)
    return found


def _middled(usable: Rect, rects: list[Rect | None], blocked: list[Rect]) -> list[Rect | None]:
    """The same, moved together to the middle of the bed if nothing is in the way there."""
    standing = np.array([rect for rect in rects if rect])
    if not len(standing):
        return rects
    left, front, right, back = usable
    across = (left + right - standing[:, 0].min() - standing[:, 2].max()) / 2
    along = (front + back - standing[:, 1].min() - standing[:, 3].max()) / 2
    for x, y in ((across, along), (across, 0.0), (0.0, along)):
        moved = [(rect[0] + x, rect[1] + y, rect[2] + x, rect[3] + y) if rect else None for rect in rects]
        if not any(_overlap(rect, area) for rect in moved if rect for area in blocked):
            return moved
    return rects


def does_not_fit(names: list[str], pieces: list[Footprint], left_out: list[int]) -> str:
    """What to say when not everything fits, or "" if it does."""
    said = []
    for name, piece, missing in zip(names, pieces, left_out):
        if missing and missing == piece.count:
            said.append(f"“{name}” does not fit on the bed with the rest." if piece.count == 1 else f"None of the {piece.count} copies of “{name}” fit on the bed with the rest.")
        elif missing:
            said.append(f"Only {piece.count - missing} of the {piece.count} copies of “{name}” fit on the bed with the rest.")
    return " ".join(said)


def too_many(count: int, fits: int) -> str:
    """What to say when not all the copies fit."""
    return f"Only {fits} of the {count} copies fit on the bed." if fits > 1 else f"The bed has room for one, not for {count} copies."


class Grid(NamedTuple):
    columns: int
    rows: int
    x: float  # 0 against the left of the bed, 0.5 in the middle, 1 against the right
    y: float


def _grids(usable: Rect, size, gap: float, count: int) -> list[Grid]:
    """Rows and columns that could hold the copies, the most compact first: at most the whole bed's
    worth, in the middle of the bed or against its sides."""
    across, deep = size[0] + gap, size[1] + gap
    most = [max(int((room + gap + 1e-6) // pitch), 0) for room, pitch in ((usable[2] - usable[0], across), (usable[3] - usable[1], deep))]
    grids = [
        Grid(columns, rows, x, y)
        for columns, rows in product(range(1, most[0] + 1), range(1, most[1] + 1))
        if columns * rows >= count or [columns, rows] == most
        for x, y in product((0.5, 1.0, 0.0), repeat=2)
    ]

    def spread(grid: Grid) -> tuple:
        width, depth = grid.columns * across, grid.rows * deep
        return max(width, depth), width + depth, abs(grid.x - 0.5) + abs(grid.y - 0.5)

    return sorted(grids, key=spread)


def _cells(usable: Rect, size, gap: float, grid: Grid) -> np.ndarray:
    """The middle of each cell, the front row first and each row from the right."""
    left, front, right, back = usable
    across, deep = size[0] + gap, size[1] + gap
    xs = left + grid.x * (right - left - grid.columns * across + gap) + size[0] / 2 + np.arange(grid.columns)[::-1] * across
    ys = front + grid.y * (back - front - grid.rows * deep + gap) + size[1] / 2 + np.arange(grid.rows) * deep
    return np.stack([np.tile(xs, grid.rows), np.repeat(ys, grid.columns)], axis=1)


def _free(cells: np.ndarray, size, blocked: list[Rect]) -> np.ndarray:
    low, high = cells - np.array(size[:2]) / 2, cells + np.array(size[:2]) / 2
    free = np.ones(len(cells), dtype=bool)
    for left, front, right, back in blocked:
        free &= (low[:, 0] >= right) | (high[:, 0] <= left) | (low[:, 1] >= back) | (high[:, 1] <= front)
    return cells[free]


def _towers(room: Room, height: float, filaments: int) -> list[Rect | None]:
    """The corners of the bed the prime tower could stand in, or no tower for one filament."""
    if filaments < 2:
        return [None]
    side = max(TOWER_PER_CHANGE_MM * math.sqrt(filaments - 1), float(np.interp(height, *TOWER_BY_HEIGHT))) + TOWER_BRIM_MM
    left, front, right, back = room.usable
    corners = [(x, y, x + side, y + side) for y in (back - side, front) for x in (right - side, left)]
    return [corner for corner in corners if not any(_overlap(corner, area) for area in room.off_limits)]


def _overlap(a: Rect, b: Rect) -> bool:
    return a[0] < b[2] and b[0] < a[2] and a[1] < b[3] and b[1] < a[3]


def _grown(area: Rect, by: float) -> Rect:
    return area[0] - by, area[1] - by, area[2] + by, area[3] + by


def _around(corners: list[str]) -> Rect:
    """The rectangle around a preset's list of corners, such as "18x28"."""
    points = np.array([[float(v) for v in corner.split("x")] for corner in corners])
    return *points.min(axis=0).tolist(), *points.max(axis=0).tolist()
