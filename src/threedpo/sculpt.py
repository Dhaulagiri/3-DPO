"""Sculpt an animal, a figure or another organic shape, whose forms melt into one another.

    from threedpo import sculpt as s

    body = s.blend(s.ball((0, 0, 5), (10, 6, 5)), s.limb([(8, 0, 5, 4), (20, 0, 3, 1)]), k=2)
    part = body.mesh(length=LENGTH)

A `Form` says how far any point is from its surface, less than zero inside, so forms can be joined
with a soft seam, which solids cannot. `mesh` turns the result into a meshdoc `Manifold`, cut off flat
at the bed, and what is measured to fit is then cut or joined there with `meshdoc.solid`.
"""

from collections.abc import Callable
from dataclasses import dataclass

import numpy as np

from .meshdoc import Manifold, manifold

CELLS = 280  # along the longest side, unless a finer or coarser `detail` is asked for
MOST_CELLS = 12_000_000
FAR = 1e3
STEPS = 8  # pieces of a limb between two of its points
BLOCK = 8  # points along the side of a block that is worked out or left out as one
BLOCKS_AT_ONCE = 400
SMOOTHINGS = 3
SPLIT = 0.03  # how near a corner of the grid a corner of the mesh may be, as a share of the side


@dataclass(frozen=True)
class Form:
    """`distance(points, reach)` takes an (n, 3) array. It need be right only within `reach` of the
    surface; further off any number at least as large will do, which saves most of the work."""

    distance: Callable[[np.ndarray, float], np.ndarray]
    low: tuple[float, float, float]
    high: tuple[float, float, float]

    def move(self, x: float = 0, y: float = 0, z: float = 0) -> "Form":
        by = np.array((x, y, z), float)
        return Form(lambda p, reach: self.distance(p - by, reach), tuple(self.low + by), tuple(self.high + by))

    def turn(self, axis: str, degrees: float, about=(0, 0, 0)) -> "Form":
        """Turned about a line through `about` along "X", "Y" or "Z", as a right hand's fingers curl."""
        i = _axis(axis)
        j, k = (i + 1) % 3, (i + 2) % 3
        angle, about = np.radians(degrees), np.array(about, float)
        turned = np.eye(3)
        turned[j, j] = turned[k, k] = np.cos(angle)
        turned[j, k], turned[k, j] = -np.sin(angle), np.sin(angle)
        corners = (_corners(self.low, self.high) - about) @ turned.T + about
        return Form(lambda p, reach: self.distance((p - about) @ turned + about, reach), tuple(corners.min(0)), tuple(corners.max(0)))

    def both_sides(self, axis: str = "Y", k: float = 0) -> "Form":
        """With its mirror image across the middle: `axis` is the one that runs from side to side."""
        flip = np.ones(3)
        flip[_axis(axis)] = -1
        ends = np.array((self.low, self.high)) * flip
        return blend(self, Form(lambda p, reach: self.distance(p * flip, reach), tuple(ends.min(0)), tuple(ends.max(0))), k=k)

    def cut(self, *others: "Form", k: float = 0) -> "Form":
        """Less the others, with the edge softened over `k` mm."""

        def distance(p, reach):
            d = self.distance(p, reach + k)
            near = d < reach + k
            for other in others:
                d[near] = -_soft(-d[near], other.distance(p[near], reach + k), k)
            return d

        return Form(distance, self.low, self.high)

    def engrave(self, other: "Form", depth: float) -> "Form":
        """Cut only `depth` mm deep where `other` meets the surface: a mouth, a seam, a stripe."""

        def distance(p, reach):
            d = self.distance(p, reach + depth)
            near = np.abs(d) < reach + depth
            d[near] = np.maximum(d[near], np.minimum(-other.distance(p[near], reach + depth), d[near] + depth))
            return d

        return Form(distance, self.low, self.high)

    def at(self, inside, toward) -> tuple[float, float, float]:
        """The point where a line from `inside` the form in the direction `toward` comes out of it, to
        put an eye or a scale on the surface instead of working out where that is."""
        start, way = np.array(inside, float), np.array(toward, float)
        way /= np.linalg.norm(way)
        along = np.linspace(0, np.linalg.norm(np.subtract(self.high, self.low)), 2000)
        out = np.flatnonzero(self.distance(start + along[:, None] * way, 1.0) > 0)
        if len(out) == 0 or out[0] == 0:
            raise ValueError(f"{tuple(inside)} is not inside the form")
        return tuple(float(v) for v in start + along[out[0]] * way)

    def mesh(self, length: float | None = None, detail: float | None = None, bed: float | None = 0) -> Manifold:
        """The form as a solid mesh. `length` scales it so that its longest side measures that.
        `detail` is the size in mm, before scaling, of the smallest thing kept. What is below the
        height `bed` is cut off flat, and with `bed=None` nothing is."""
        low, high = np.array(self.low, float), np.array(self.high, float)
        if bed is not None:
            low[2] = max(low[2], bed)
        if not (high > low).all():
            raise ValueError("the form is empty, or all of it is below the bed")
        cell = detail / 2 if detail else max(max(high - low) / CELLS, (np.prod(high - low + 0.02 * max(high - low)) / MOST_CELLS) ** (1 / 3))
        low, high = low - 2.5 * cell, high + 2.5 * cell  # the bed lies halfway between two layers of the grid
        counts = np.ceil((high - low) / cell).astype(int) + 1
        if detail and counts.prod() > MOST_CELLS:
            raise ValueError(f"detail={detail} is too fine for a form this large; leave it out")
        field = _sampled(self, low, cell, counts)
        if bed is not None:
            field = np.maximum(field, bed - (low[2] + cell * np.arange(counts[2])))
        vertices, faces = _surface(field, low, cell)
        if len(faces) == 0:
            raise ValueError("the form is empty")
        solid = manifold(_evened(vertices, faces, bed, cell), faces)
        solid = _finished(solid, bed, cell)
        if length:
            box = solid.bounding_box()
            solid = solid.scale((length / max(box[i + 3] - box[i] for i in range(3)),) * 3)
        return solid


# ---------------------------------------------------------------- forms


def ball(center, radius) -> Form:
    """A ball, or an egg if `radius` is three numbers, along X, Y and Z."""
    c, r = np.array(center, float), np.broadcast_to(np.array(radius, float), 3)

    def distance(p):
        q = (p - c) / r
        n, m = np.linalg.norm(q, axis=1), np.linalg.norm(q / r, axis=1)
        return np.where(m > 1e-9, n * (n - 1) / np.maximum(m, 1e-9), -r.min())

    return _form(distance, c - r, c + r)


def limb(points, wide: float = 1, tall: float = 1) -> Form:
    """A smooth line of any thickness through `points`, each (x, y, z, radius): a leg, a tail, a neck,
    a snout, a horn. `wide` and `tall` stretch its section along Y and along Z."""
    given = np.array(points, float)
    if given.ndim != 2 or given.shape[1] != 4 or len(given) < 2 or (given[:, 3] <= 0).any():
        raise ValueError("a limb takes two or more points, each (x, y, z, radius) with a radius above zero")
    line = given if len(given) == 2 else _curve(given)
    line[:, 3] = np.clip(line[:, 3], given[:, 3].min(), given[:, 3].max())
    stretch = np.array((1, wide, tall), float)
    middle, r = line[:, :3] / stretch, line[:, 3]

    def distance(p):
        q, best = p / stretch, np.full(len(p), np.inf)
        for a, b, ra, rb in zip(middle, middle[1:], r, r[1:]):
            along = b - a
            t = np.clip((q - a) @ along / max(along @ along, 1e-12), 0, 1)
            np.minimum(best, np.linalg.norm(q - a - t[:, None] * along, axis=1) - ra - t * (rb - ra), out=best)
        return best

    reach = r[:, None] * stretch
    return _form(distance, (line[:, :3] - reach).min(0), (line[:, :3] + reach).max(0))


def sheet(points, thickness: float, across: str = "Y") -> Form:
    """A smooth line through `points`, each (x, y, z), drawn out sideways along `across` without end.
    To `engrave` a mouth in a head seen from the side."""
    i = _axis(across)
    line = np.array(points, float)
    line = np.delete(line if len(line) == 2 else _curve(line), i, axis=1)

    def distance(p, reach):
        q, best = np.delete(p, i, axis=1), np.full(len(p), np.inf)
        for a, b in zip(line, line[1:]):
            t = np.clip((q - a) @ (b - a) / max((b - a) @ (b - a), 1e-12), 0, 1)
            np.minimum(best, np.linalg.norm(q - a - t[:, None] * (b - a), axis=1), out=best)
        return best - thickness / 2

    low, high = (np.insert(edge, i, end) for edge, end in ((line.min(0) - thickness, -FAR), (line.max(0) + thickness, FAR)))
    return Form(distance, tuple(low), tuple(high))


def blend(*forms: Form, k: float = 1) -> Form:
    """All of them as one. The seams are filled over about `k` mm: 0 is a sharp join, a third of the
    smaller form's radius a soft one."""
    if not forms:
        raise ValueError("there is nothing to blend")

    def distance(p, reach):
        d = forms[0].distance(p, reach + k)
        for form in forms[1:]:
            d = _soft(d, form.distance(p, reach + k), k)
        return d

    low, high = np.min([f.low for f in forms], 0) - k / 4, np.max([f.high for f in forms], 0) + k / 4
    return Form(distance, tuple(low), tuple(high))


# ---------------------------------------------------------------- how it is done


def _form(distance: Callable[[np.ndarray], np.ndarray], low, high) -> Form:
    """Worked out only for points near the box round the form. The way to the box stands for the rest."""

    def near_only(p, reach):
        d = np.linalg.norm(np.maximum(np.maximum(low - p, p - high), 0), axis=1)
        near = d <= reach
        d[near] = distance(p[near])
        d[~near] += reach
        return d

    return Form(near_only, tuple(low), tuple(high))


def _soft(a: np.ndarray, b: np.ndarray, k: float) -> np.ndarray:
    """The smaller of two distances, rounded off where they are within `k` of each other."""
    return np.minimum(a, b) if k <= 0 else np.minimum(a, b) - np.maximum(k - np.abs(a - b), 0) ** 2 / (4 * k)


def _curve(points: np.ndarray) -> np.ndarray:
    """A Catmull-Rom line through every point."""
    p = np.vstack([2 * points[0] - points[1], points, 2 * points[-1] - points[-2]])
    t = np.linspace(0, 1, STEPS, endpoint=False)[:, None]
    spans = [
        0.5 * (2 * b + (c - a) * t + (2 * a - 5 * b + 4 * c - d) * t**2 + (3 * b - a - 3 * c + d) * t**3)
        for a, b, c, d in zip(p, p[1:], p[2:], p[3:])
    ]
    return np.vstack([*spans, points[-1:]])


def _axis(name: str) -> int:
    if name not in ("X", "Y", "Z"):
        raise ValueError(f'the axis is "X", "Y" or "Z", not {name!r}')
    return "XYZ".index(name)


def _corners(low, high) -> np.ndarray:
    return np.array([[(low, high)[i][0], (low, high)[j][1], (low, high)[k][2]] for i in (0, 1) for j in (0, 1) for k in (0, 1)])


def _sampled(form: Form, low: np.ndarray, cell: float, counts: np.ndarray) -> np.ndarray:
    """The form's distance at every point of a grid. One look at the middle of each block says whether
    the surface can come near it, and only the points of those blocks are worked out."""
    blocks = np.ceil(counts / BLOCK).astype(int)
    index = np.stack(np.unravel_index(np.arange(blocks.prod()), blocks), -1)
    near = BLOCK * cell * 1.5  # its corners are 0.87 of a side from its middle; the rest allows for eggs
    middles = form.distance(low + cell * (index * BLOCK + (BLOCK - 1) / 2), near)
    whole = np.repeat(np.where(middles < 0, -near, near)[:, None], BLOCK**3, axis=1)
    inner = np.stack(np.unravel_index(np.arange(BLOCK**3), (BLOCK,) * 3), -1)
    close = np.flatnonzero(np.abs(middles) < near)
    for start in range(0, len(close), BLOCKS_AT_ONCE):
        some = close[start : start + BLOCKS_AT_ONCE]
        points = low + cell * (index[some, None] * BLOCK + inner)
        whole[some] = form.distance(points.reshape(-1, 3), 2 * cell).reshape(len(some), -1)
    grid = whole.reshape(*blocks, *(BLOCK,) * 3).transpose(0, 3, 1, 4, 2, 5).reshape(blocks * BLOCK)
    return grid[: counts[0], : counts[1], : counts[2]]


# Each cube of the grid is cut into six tetrahedra round its long diagonal. Every tetrahedron of the
# grid shares its faces with its neighbours, so the surface through them closes, whatever the field.
_CUBE = np.array([(i >> 2 & 1, i >> 1 & 1, i & 1) for i in range(8)])
_TETRAHEDRA = np.array([(0, 4, 6, 7), (0, 6, 2, 7), (0, 2, 3, 7), (0, 3, 1, 7), (0, 1, 5, 7), (0, 5, 4, 7)])


def _surface(field: np.ndarray, low: np.ndarray, cell: float) -> tuple[np.ndarray, np.ndarray]:
    """Vertices and faces of where the field crosses zero, by marching tetrahedra."""
    inside = field < 0
    ny, nz = field.shape[1:]
    step = _CUBE @ (ny * nz, nz, 1)
    cubes = np.zeros(np.array(field.shape) - 1, dtype=np.int8)
    for i, j, k in _CUBE:
        cubes += inside[i : i + cubes.shape[0], j : j + cubes.shape[1], k : k + cubes.shape[2]]
    first = np.stack(np.nonzero((cubes > 0) & (cubes < 8)), -1) @ (ny * nz, nz, 1)
    corners = (first[:, None, None] + step[_TETRAHEDRA]).reshape(-1, 4)
    values, within = field.ravel(), inside.ravel()[corners]
    many = within.sum(1)

    sides = []  # of each triangle's three corners, the two grid points it lies between
    order = np.argsort(~within, axis=1, kind="stable")  # those inside first
    sorted_corners = np.take_along_axis(corners, order, 1)
    for count, pattern in (
        (1, [((0, 1), (0, 2), (0, 3))]),
        (3, [((0, 3), (1, 3), (2, 3))]),
        (2, [((0, 2), (0, 3), (1, 3)), ((0, 2), (1, 3), (1, 2))]),
    ):
        some = sorted_corners[many == count]
        sides += [some[:, np.array(triangle)] for triangle in pattern]
    ends = np.concatenate(sides)

    keys = ends.min(2) * field.size + ends.max(2)
    unique, faces = np.unique(keys, return_inverse=True)
    a, b = np.divmod(unique, field.size)

    def place(index):
        return low + cell * np.stack(np.unravel_index(index, field.shape), -1)

    t = np.clip(values[a] / (values[a] - values[b]), SPLIT, 1 - SPLIT)[:, None]
    vertices = place(a) * (1 - t) + place(b) * t
    faces = faces.reshape(-1, 3)
    # Outwards is away from the grid point inside.
    corner = vertices[faces]
    normal = np.cross(corner[:, 1] - corner[:, 0], corner[:, 2] - corner[:, 0])
    away = (normal * (place(ends[:, 0, 1]) - place(ends[:, 0, 0]))).sum(1)
    faces[away < 0] = faces[away < 0][:, ::-1]
    return vertices, faces


def _evened(vertices: np.ndarray, faces: np.ndarray, bed: float | None, cell: float) -> np.ndarray:
    """Each vertex drawn towards the middle of its neighbours, which takes out the slivers and the
    steps of the grid. The underside stays flat."""
    a, b = faces.ravel(), np.roll(faces, -1, axis=1).ravel()  # each side once from either end
    neighbours = np.maximum(np.bincount(a, minlength=len(vertices)), 1)
    flat = np.zeros(len(vertices), bool) if bed is None else vertices[:, 2] < bed + 0.1 * cell
    for _ in range(SMOOTHINGS):
        middle = np.stack([np.bincount(a, vertices[b, i], len(vertices)) for i in range(3)], -1) / neighbours[:, None]
        middle[flat, 2] = vertices[flat, 2]
        vertices = (vertices + 2 * middle) / 3
    return vertices


def _finished(solid: Manifold, bed: float | None, cell: float) -> Manifold:
    """With fewer triangles where it is nearly flat, and a truly flat underside, if it still closes once
    corners that fall on the same place are taken for one, as they are when a file of it is read."""
    for thinner in (cell / 8, cell / 20, cell / 100):
        for shaved in (0.3, 0.2, 0.4):  # another height, if a corner lies just at the first
            done = solid.simplify(thinner)
            if bed is not None:
                done = done.trim_by_plane((0, 0, 1), bed + shaved * cell).translate((0, 0, -shaved * cell))
            if _closes(done):
                return done
    raise ValueError("the form has faces that only just touch; move them apart or into one another")


def _closes(solid: Manifold) -> bool:
    mesh = solid.to_mesh()
    _, same = np.unique(np.round(np.asarray(mesh.vert_properties)[:, :3], 4), axis=0, return_inverse=True)
    faces = same.reshape(-1)[np.asarray(mesh.tri_verts)]
    edges = np.sort(faces[:, [0, 1, 1, 2, 2, 0]].reshape(-1, 2), axis=1)
    return bool((np.unique(edges, axis=0, return_counts=True)[1] == 2).all())
