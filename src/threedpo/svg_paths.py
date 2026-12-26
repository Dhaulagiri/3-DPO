"""The geometry of an SVG drawing: path data, curves as points, and strokes as filled pieces.

Nothing here knows about colours or the document; `svg.py` reads those. A curve becomes points
that stray from it by no more than FINE of the path's own size, which at 100 mm is 0.01 mm.
"""

import math
import re
from dataclasses import dataclass

import numpy as np

from .outlines import TraceError

FINE = 1e-4
TURN = 0.07  # radians: a curve turns by no more than this between two points
SMOOTH = 0.35  # a bend in a curve sharper than this is a cusp
FARTHEST = 1e9  # no drawing has a coordinate beyond this
MOST_DASHES = 20_000

NUMBER = re.compile(r"[+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?")
GAP = re.compile(r"[\s,]*")
TAKES = {"M": 2, "L": 2, "H": 1, "V": 1, "C": 6, "S": 4, "Q": 4, "T": 2, "A": 7, "Z": 0}


@dataclass
class Line:
    """One subpath as points. `smooth` marks the points that are inside a curve, not corners."""

    points: np.ndarray
    smooth: np.ndarray
    closed: bool


@dataclass
class Arc:
    centre: np.ndarray
    along: np.ndarray  # the ellipse's two half axes
    across: np.ndarray
    start: float
    sweep: float
    end: np.ndarray


class Path:
    """Subpaths of lines, cubic curves (three points) and arcs, in the order they are drawn."""

    def __init__(self):
        self.subpaths: list[tuple[np.ndarray, list, bool]] = []

    def move(self, point):
        self.subpaths.append((_point(point), [], False))

    def line(self, point):
        self.subpaths[-1][1].append(_point(point))

    def cubic(self, one, two, end):
        self.subpaths[-1][1].append((_point(one), _point(two), _point(end)))

    def arc(self, arc: Arc):
        self.subpaths[-1][1].append(arc)

    def close(self):
        start, parts, _ = self.subpaths[-1]
        self.subpaths[-1] = (start, parts, True)

    def size(self) -> float:
        corners = []
        for start, parts, _ in self.subpaths:
            corners.append(start)
            for part in parts:
                if isinstance(part, Arc):
                    reach = np.abs(part.along) + np.abs(part.across)
                    corners += [part.centre - reach, part.centre + reach]
                elif isinstance(part, tuple):
                    corners += part
                else:
                    corners.append(part)
        return float(np.ptp(np.array(corners), axis=0).max()) if corners else 0.0

    def lines(self, tolerance: float) -> list[Line]:
        found = []
        for start, parts, closed in self.subpaths:
            points, smooth, at = [start[None]], [False], start
            for part in parts:
                if isinstance(part, np.ndarray):
                    new = part[None]
                elif isinstance(part, tuple):
                    new = _cubic_points(at, *part, tolerance)
                else:
                    new = _arc_points(part, tolerance)
                points.append(new)
                smooth += [True] * (len(new) - 1) + [False]
                at = new[-1]
            found.append(Line(np.concatenate(points), np.array(smooth), closed))
        return found


def _point(point) -> np.ndarray:
    point = np.asarray(point, dtype=float)
    if not (np.abs(point) < FARTHEST).all():  # also when it is not a number
        raise TraceError("The drawing has a coordinate that is too large to be real.")
    return point


def _cubic_points(p0, p1, p2, p3, tolerance: float) -> np.ndarray:
    bend = max(np.linalg.norm(p0 - 2 * p1 + p2), np.linalg.norm(p1 - 2 * p2 + p3))
    legs = [leg for leg in (p1 - p0, p2 - p1, p3 - p2) if np.linalg.norm(leg) > 0]
    turn = sum(_angle(a, b) for a, b in zip(legs, legs[1:]))
    count = min(500, max(1, math.ceil(math.sqrt(0.75 * bend / tolerance)), math.ceil(turn / TURN)))
    t = np.arange(1, count + 1)[:, None] / count
    u = 1 - t
    points = u**3 * p0 + 3 * u**2 * t * p1 + 3 * u * t**2 * p2 + t**3 * p3
    points[-1] = p3
    return points


def _arc_points(arc: Arc, tolerance: float) -> np.ndarray:
    radius = max(np.linalg.norm(arc.along), np.linalg.norm(arc.across))
    step = min(TURN, 2 * math.sqrt(2 * tolerance / radius)) if radius > 0 else TURN
    # In fours, so that a whole circle has a point at each side and is as wide as it says.
    count = min(2000, 4 * max(1, math.ceil(abs(arc.sweep) / step / 4)))
    t = arc.start + arc.sweep * np.arange(1, count + 1)[:, None] / count
    points = arc.centre + np.cos(t) * arc.along + np.sin(t) * arc.across
    points[-1] = arc.end
    return points


def _angle(a, b) -> float:
    return abs(math.atan2(a[0] * b[1] - a[1] * b[0], a[0] * b[0] + a[1] * b[1]))


# ---------------------------------------------------------------- what makes a path


def read_path(data: str) -> Path:
    """The `d` of a path. One that breaks off or has something else in it is refused: a browser
    would draw the part before the mistake, and the rest of the logo would be missing."""
    path = Path()
    at = GAP.match(data).end()
    here = start = np.zeros(2)
    command = previous = ""
    control = here
    while at < len(data):
        if data[at].upper() in TAKES:
            command = data[at]
            at = GAP.match(data, at + 1).end()
        elif not command or command in "Zz":
            raise TraceError(f"The drawing has path data that cannot be read: “{data[at : at + 20]}”.")
        kind = command.upper()
        values, at = _values(data, at, kind)
        if not path.subpaths and kind != "M":
            raise TraceError("The drawing has a path that does not start with a move.")
        if previous == "Z" and kind not in "MZ":
            path.move(start)  # drawing goes on from where the closed subpath began
        base = here if command.islower() else np.zeros(2)
        if kind == "Z":
            path.close()
            here = start
        elif kind == "M":
            here = start = base + values
            path.move(here)
            command = "l" if command == "m" else "L"  # what further pairs of numbers mean
        elif kind in "LHV":
            if kind == "L":
                here = base + values
            else:
                here = here.copy()
                axis = "HV".index(kind)
                here[axis] = base[axis] + values[0]
            path.line(here)
        elif kind == "A":
            end = base + values[5:]
            _add_arc(path, here, *values[:5], end)
            here = end
        else:
            points = [base + pair for pair in np.reshape(values, (-1, 2))]
            smooth = 2 * here - control
            if kind in "CS":
                one = points[0] if kind == "C" else (smooth if previous in ("C", "S") else here)
                control, end = points[-2], points[-1]
                path.cubic(one, control, end)
            else:
                control, end = points[0] if kind == "Q" else (smooth if previous in ("Q", "T") else here), points[-1]
                path.cubic(here + (control - here) * 2 / 3, end + (control - end) * 2 / 3, end)
            here = end
        previous = kind
    return path


def _values(data: str, at: int, kind: str) -> tuple[np.ndarray, int]:
    values = []
    for index in range(TAKES[kind]):
        if kind == "A" and index in (3, 4):  # flags may be written without a gap after them
            found = data[at : at + 1]
            if found not in ("0", "1"):
                raise TraceError("The drawing has an arc that cannot be read.")
            end = at + 1
        else:
            match = NUMBER.match(data, at)
            if not match:
                raise TraceError(f"The drawing has path data that cannot be read: “{data[at : at + 20]}”.")
            found, end = match.group(), match.end()
        values.append(float(found))
        at = GAP.match(data, end).end()
    return np.array(values), at


def _add_arc(path: Path, start, rx, ry, degrees, large, sweep, end):
    """From the end points of an arc to its centre, as the SVG standard gives it (F.6)."""
    _point(end), _point((rx, ry))
    rx, ry = abs(rx), abs(ry)
    if np.array_equal(start, end):
        return
    if rx == 0 or ry == 0:
        path.line(end)
        return
    cos, sin = math.cos(math.radians(degrees)), math.sin(math.radians(degrees))
    half = (start - end) / 2
    x, y = cos * half[0] + sin * half[1], -sin * half[0] + cos * half[1]
    needed = (x / rx) ** 2 + (y / ry) ** 2
    if needed > 1:
        rx, ry = rx * math.sqrt(needed), ry * math.sqrt(needed)
    below = (rx * y) ** 2 + (ry * x) ** 2
    root = math.sqrt(max(0.0, ((rx * ry) ** 2 - below) / below)) if below > 0 else 0.0
    if bool(large) == bool(sweep):
        root = -root
    cx, cy = root * rx * y / ry, -root * ry * x / rx
    first = math.atan2((y - cy) / ry, (x - cx) / rx)
    turn = math.atan2((-y - cy) / ry, (-x - cx) / rx) - first
    if sweep and turn < 0:
        turn += 2 * math.pi
    elif not sweep and turn > 0:
        turn -= 2 * math.pi
    centre = np.array([cos * cx - sin * cy, sin * cx + cos * cy]) + (start + end) / 2
    path.arc(Arc(centre, np.array([cos, sin]) * rx, np.array([-sin, cos]) * ry, first, turn, _point(end)))


def rectangle(x, y, width, height, rx, ry) -> Path:
    path = Path()
    rx, ry = min(rx, width / 2), min(ry, height / 2)
    if rx <= 0 or ry <= 0:
        path.move((x, y))
        for corner in ((x + width, y), (x + width, y + height), (x, y + height)):
            path.line(corner)
        path.close()
        return path
    right, bottom = x + width, y + height
    path.move((x + rx, y))
    for before, centre, start, after in (
        ((right - rx, y), (right - rx, y + ry), -math.pi / 2, (right, y + ry)),
        ((right, bottom - ry), (right - rx, bottom - ry), 0, (right - rx, bottom)),
        ((x + rx, bottom), (x + rx, bottom - ry), math.pi / 2, (x, bottom - ry)),
        ((x, y + ry), (x + rx, y + ry), math.pi, (x + rx, y)),
    ):
        path.line(before)
        path.arc(Arc(_point(centre), np.array([rx, 0.0]), np.array([0.0, ry]), start, math.pi / 2, _point(after)))
    path.close()
    return path


def ellipse(cx, cy, rx, ry) -> Path:
    path = Path()
    path.move((cx + rx, cy))
    path.arc(Arc(_point((cx, cy)), np.array([rx, 0.0]), np.array([0.0, ry]), 0, 2 * math.pi, _point((cx + rx, cy))))
    path.close()
    return path


def polyline(points: list[float], closed: bool) -> Path:
    path = Path()
    pairs = list(zip(points[::2], points[1::2]))
    if pairs:
        path.move(pairs[0])
        for pair in pairs[1:]:
            path.line(pair)
        if closed:
            path.close()
    return path


# ---------------------------------------------------------------- strokes


def stroke(line: Line, width: float, cap: str, join: str, miter_limit: float, tolerance: float) -> list[np.ndarray]:
    """What a line of this width covers, as overlapping pieces that turn counter-clockwise."""
    half = width / 2
    drawn = len(line.points) > 1 or line.closed  # a lone move draws nothing, not even its caps
    points, smooth = _without_repeats(line)
    if len(points) == 1:
        if not drawn or cap == "butt":
            return []
        if cap == "round":
            return [_disc(points[0], half, tolerance)]
        return [points[0] + half * np.array([[-1, -1], [1, -1], [1, 1], [-1, 1]])]

    ends = np.roll(points, -1, axis=0) if line.closed else points[1:]
    starts = points if line.closed else points[:-1]
    ways = (ends - starts) / np.linalg.norm(ends - starts, axis=1)[:, None]
    sides = half * np.stack([-ways[:, 1], ways[:, 0]], axis=1)
    if not line.closed and cap == "square":
        starts, ends = starts.copy(), ends.copy()
        starts[0] -= half * ways[0]
        ends[-1] += half * ways[-1]
    pieces = list(np.stack([starts - sides, ends - sides, ends + sides, starts + sides], axis=1))
    if not line.closed and cap == "round":
        pieces += [_disc(points[0], half, tolerance), _disc(points[-1], half, tolerance)]

    for index in range(0 if line.closed else 1, len(points) if line.closed else len(points) - 1):
        way, next_way, side, next_side, at = ways[index - 1], ways[index], sides[index - 1], sides[index], points[index]
        turn = math.atan2(way[0] * next_way[1] - way[1] * next_way[0], way @ next_way)
        if abs(turn) < 1e-9:
            continue
        style = join
        if smooth[index]:
            style = "always" if abs(turn) < SMOOTH else "round"
        if style == "round":
            pieces.append(_disc(at, half, tolerance))
            continue
        out = -1 if turn > 0 else 1  # the side the corner opens on
        corner = [at, at + out * side, at + out * next_side]
        lean = math.cos(turn / 2)
        if style == "always" or (style == "miter" and lean * miter_limit >= 1):
            corner.insert(2, at + out * (side + next_side) / (2 * lean**2))
        pieces.append(np.array(corner if out < 0 else corner[::-1]))
    return pieces


def dashes(line: Line, pattern: list[float], offset: float) -> list[Line]:
    """The dashes of a line, each an open line of its own."""
    points, smooth = _without_repeats(line)
    if len(points) < 2:
        return [line]
    if line.closed:
        points, smooth = np.vstack([points, points[:1]]), np.append(smooth, False)
    along = np.concatenate([[0], np.cumsum(np.linalg.norm(np.diff(points, axis=0), axis=1))])
    if len(pattern) % 2:
        pattern = pattern * 2
    period, total = sum(pattern), along[-1]
    if total / period * len(pattern) > MOST_DASHES:
        raise TraceError(f"The drawing has a line of more than {MOST_DASHES:,} dashes, which is too many to trace.")

    def between(low, high) -> Line:
        inside = (along > low) & (along < high)
        edges = [[np.interp(at, along, points[:, axis]) for axis in (0, 1)] for at in (low, high)]
        return Line(np.vstack([edges[0], points[inside], edges[1]]), np.concatenate([[False], smooth[inside], [False]]), False)

    found = []
    at = -(offset % period)
    while at < total:
        for index, length in enumerate(pattern):
            if index % 2 == 0 and at + length >= 0 and at < total:
                found.append((max(at, 0.0), min(at + length, total)))
            at += length
    lines = [between(low, high) for low, high in found]
    if line.closed and len(found) > 1 and found[0][0] == 0 and found[-1][1] == total:
        first, last = lines[0], lines.pop()  # one dash that goes round past the start
        lines[0] = Line(np.vstack([last.points, first.points[1:]]), np.concatenate([last.smooth, first.smooth[1:]]), False)
    return lines


def _without_repeats(line: Line) -> tuple[np.ndarray, np.ndarray]:
    points = line.points
    near = 1e-9 * np.abs(points).max()  # rounding, where a curve ends on the point after it
    keep = np.append(True, np.linalg.norm(np.diff(points, axis=0), axis=1) > near)
    points, smooth = points[keep], line.smooth[keep]
    if line.closed and len(points) > 1 and np.linalg.norm(points[0] - points[-1]) <= near:
        points, smooth = points[:-1], smooth[:-1]
    return points, smooth


def _disc(centre, radius: float, tolerance: float) -> np.ndarray:
    count = math.ceil(2 * math.pi / min(TURN, 2 * math.sqrt(2 * tolerance / radius)))
    t = 2 * math.pi * np.arange(count) / count
    return centre + radius * np.stack([np.cos(t), np.sin(t)], axis=1)
