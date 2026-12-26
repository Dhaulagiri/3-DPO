"""Draw a mesh as the same four-view sheet that `render` makes for a CAD part: top, front and right
with millimetre axes, and an isometric view.

A mesh has no edges to draw as lines, so this shades it, and marks a line wherever the surface
turns sharply or one part of it passes in front of another. The drawing is done with numpy, which
takes three seconds for half a million triangles.
"""

from pathlib import Path

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np

from .front import first_seen_from, sheet_views
from .mesh_import import triangles
from .meshdoc import Manifold

PIXELS = 640  # along the longer side of a view
SAMPLES_AT_ONCE = 2_000_000
CREASE_COSINE = 0.82  # about 35 degrees
PLAIN = (0.93, 0.97, 1.0)  # the colour of a part that has none, a little blue


def render_mesh(part: Manifold, title: str, path: Path) -> Path:
    return render_triangles(triangles(part), title, path)


def render_triangles(corners: np.ndarray, title: str, path: Path, colours: np.ndarray | None = None, front: str | None = None) -> Path:
    """Draw the sheet for a mesh given as an (n, 3, 3) array of triangle corners, and if it is in
    several colours an (n, 3) array of what each triangle has, from 0 to 1.
    `front` is the side the design marks as its front."""
    corners = np.asarray(corners, dtype=np.float64)
    fig, axes = plt.subplots(2, 2, figsize=(11, 9), dpi=130)
    slots = {"Top": axes[0][0], "Iso": axes[0][1], "Front": axes[1][0], "Right": axes[1][1]}
    for view in sheet_views(front):
        image, extent = draw_view(corners, view.right, view.up, colours)
        if view.is_mirrored:
            extent = (-extent[0], -extent[1], *extent[2:])
        ax = slots[view.name]
        _show(ax, image, extent)
        ax.set_title(f"{view.title} - mm", fontsize=10)
        ax.set_xlabel(view.across)
        ax.set_ylabel(view.upward)
        ax.grid(True, color="#e3e3e3", linewidth=0.5)
    draw_corner(slots["Iso"], corners, front, colours)
    fig.suptitle(title, fontsize=12)
    fig.tight_layout()
    fig.savefig(path)
    plt.close(fig)
    return path


def draw_corner(ax, corners: np.ndarray, front: str | None, colours: np.ndarray | None = None) -> None:
    """The shaded view that shows most of the part at once."""
    _show(ax, *draw_view(corners, *_corner(front), colours))
    ax.set_title("From the front" if front else "Isometric", fontsize=10)
    ax.set_xticks([])
    ax.set_yticks([])


def _show(ax, image: np.ndarray, extent: tuple) -> None:
    ax.set_axisbelow(True)
    ax.imshow(image, extent=extent, origin="lower", interpolation="antialiased")
    ax.set_aspect("equal")
    ax.use_sticky_edges = False
    ax.margins(0.08)
    ax.autoscale()


def _corner(front: str | None) -> tuple:
    """The ways right and up in the view that shows most of the part at once."""
    if front is None:
        return (1, 1, 0), (-0.8, 0.8, 2)
    toward = first_seen_from(front)
    right = np.cross((0, 0, 1), toward)
    return right, np.cross(toward, right)


def draw_view(corners: np.ndarray, right, up, colours: np.ndarray | None = None) -> tuple[np.ndarray, tuple[float, float, float, float]]:
    """An RGBA picture, bottom row first, and the millimetres it covers: left, right, bottom, top."""
    axes = np.array([right, up, np.cross(right, up)], dtype=np.float64)
    seen = corners @ (axes / np.linalg.norm(axes, axis=1, keepdims=True)).T
    normals = np.cross(seen[:, 1] - seen[:, 0], seen[:, 2] - seen[:, 0])
    normals /= np.maximum(np.linalg.norm(normals, axis=1, keepdims=True), 1e-12)

    low, high = seen[:, :, :2].min(axis=(0, 1)), seen[:, :, :2].max(axis=(0, 1))
    pixel = max(high - low) / PIXELS
    shape = tuple(int(n) for n in np.ceil((high - low) / pixel)[::-1] + 1)
    facing = normals[:, 2] > 1e-6
    face, depth = _nearest(seen[facing], low, pixel, shape)
    normal = normals[facing][face]
    covered = np.isfinite(depth)

    light = np.array([-0.35, 0.45, 0.82])
    shade = 0.45 + 0.5 * np.clip(normal @ (light / np.linalg.norm(light)), 0, 1)
    surface = np.full((*shape, 3), PLAIN) if colours is None else colours[facing][face]
    image = np.dstack([shade[:, :, None] * surface, covered])
    lines = _lines(normal, depth, covered, pixel)
    image[lines, :3] = np.where(surface[lines].max(axis=1, keepdims=True) < 0.3, 0.5, 0.1 * np.array(PLAIN))  # lighter on black
    return np.clip(image, 0, 1), (low[0], low[0] + shape[1] * pixel, low[1], low[1] + shape[0] * pixel)


def _nearest(seen: np.ndarray, low: np.ndarray, pixel: float, shape: tuple[int, int]) -> tuple[np.ndarray, np.ndarray]:
    """For each pixel the triangle nearest the viewer, and its depth, which is -inf where there is
    none. Each triangle is covered with a grid of points closer together than the pixels."""
    # Start each triangle from its longest side, so that a long thin one needs few rows.
    sides = np.linalg.norm(np.roll(seen, -1, axis=1)[:, :, :2] - seen[:, :, :2], axis=2)
    turn = (np.argmax(sides, axis=1)[:, None] + np.arange(3)) % 3
    a, b, c = np.moveaxis(np.take_along_axis(seen, turn[:, :, None], axis=1), 1, 0)
    longest = sides.max(axis=1)
    ab, ac = b - a, c - a
    height = np.abs(ab[:, 0] * ac[:, 1] - ab[:, 1] * ac[:, 0]) / np.maximum(longest, 1e-12)

    def points_for(length):  # powers of two, so that triangles fall into few groups
        return 2 ** np.ceil(np.log2(np.maximum(1.5 * length / pixel, 1))).astype(int) + 1

    along, across = points_for(longest), points_for(height)
    best, face = np.full(shape[0] * shape[1], -np.inf), np.zeros(shape[0] * shape[1], dtype=np.int64)
    for columns, rows in np.unique(np.stack([along, across], axis=1), axis=0):
        members = np.flatnonzero((along == columns) & (across == rows))
        v, u = (g.ravel() for g in np.meshgrid(np.linspace(0, 1, rows), np.linspace(0, 1, columns), indexing="ij"))
        u = u * (1 - v)
        step = max(1, SAMPLES_AT_ONCE // len(u))
        for start in range(0, len(members), step):
            some = members[start : start + step]
            points = a[some, None] + u[:, None] * ab[some, None] + v[:, None] * ac[some, None]
            cell = ((points[:, :, :2] - low) / pixel).astype(int)
            index = (np.clip(cell[:, :, 1], 0, shape[0] - 1) * shape[1] + np.clip(cell[:, :, 0], 0, shape[1] - 1)).ravel()
            depth = points[:, :, 2].ravel()
            order = np.argsort(depth, kind="stable")  # the nearest is written last, and stays
            order = order[depth[order] > best[index[order]]]
            best[index[order]] = depth[order]
            face[index[order]] = np.repeat(some, len(u))[order]
    return face.reshape(shape), best.reshape(shape)


def _lines(normal: np.ndarray, depth: np.ndarray, covered: np.ndarray, pixel: float) -> np.ndarray:
    """Pixels on an outline, a crease, or the edge of something nearer than what is behind it."""
    lines = np.zeros(covered.shape, dtype=bool)
    for axis in (0, 1):
        here = [slice(None)] * 2
        there = [slice(None)] * 2
        here[axis], there[axis] = slice(None, -1), slice(1, None)
        here, there = tuple(here), tuple(there)
        both = covered[here] & covered[there]
        crease = (normal[here] * normal[there]).sum(axis=2) < CREASE_COSINE
        # On a steep surface neighbouring pixels differ in depth anyway, by this much:
        slope = pixel / np.maximum(np.minimum(normal[here][..., 2], normal[there][..., 2]), 0.05)
        with np.errstate(invalid="ignore"):
            jump = np.abs(depth[here] - depth[there]) > 3 * slope + 2 * pixel
        lines[here] |= both & (crease | jump) | (covered[here] & ~covered[there])
        lines[there] |= covered[there] & ~covered[here]
    edge = np.zeros_like(lines)
    edge[[0, -1]] = edge[:, [0, -1]] = True
    return (lines | edge) & covered
