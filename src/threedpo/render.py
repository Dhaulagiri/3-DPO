"""Draw a part as a four-view sheet: top, front and right with millimetre axes, plus an isometric view.

The front is the one the design marks, and then the fourth view is from there instead, a little above
and to one side, as the app first shows the part.
"""

import os
from pathlib import Path

from .config import matplotlib_cache

if "MPLCONFIGDIR" not in os.environ and (cache := matplotlib_cache()):
    cache.mkdir(parents=True, exist_ok=True)
    os.environ["MPLCONFIGDIR"] = str(cache)

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np
from build123d import GeomType, Vector
from matplotlib.collections import LineCollection
from matplotlib.colors import to_rgb

from .bodies import bodies_of
from .front import first_seen_from, sheet_views
from .viewport import ANGULAR_TOLERANCE_RAD, TOLERANCE_MM

FAR = 10_000
CURVE_POINTS = 33


def render(part, title: str, path: Path, bodies: list[dict] | None = None, front: str | None = None) -> Path:
    """Draw the sheet and return its path. A mesh design has no edges to draw, so it is shaded. So is
    a design in several colours, to show them: `bodies` is what `bodies.assign` says of it, and `front` the side the design marks as its front."""
    if not hasattr(part, "drawing_view"):
        from .mesh_render import render_triangles  # here, so a CAD build does not load the mesh kernel

        if bodies and (pieces := bodies_of(part)):
            return _render_mesh_colours(pieces, title, path, bodies, front)
        return render_triangles(part.triangles, title, path, front=front)
    if bodies:
        return _render_colours(part, title, path, bodies, front)
    fig, axes = plt.subplots(2, 2, figsize=(11, 9), dpi=130)
    slots = {"Top": axes[0][0], "Iso": axes[0][1], "Front": axes[1][0], "Right": axes[1][1]}

    for view in sheet_views(front):
        viewpoint = tuple(FAR * v for v in view.toward)
        ax = slots[view.name]
        _draw(ax, part.drawing_view(viewpoint, view.up, look_at=(0, 0, 0)), view.is_mirrored)
        ax.set_title(f"{view.title} - mm", fontsize=10)
        ax.set_xlabel(view.across)
        ax.set_ylabel(view.upward)
        ax.grid(True, color="#e3e3e3", linewidth=0.5)

    center = part.bounding_box().center()
    toward = first_seen_from(front) if front else (1, -1, 0.8)
    _draw(slots["Iso"], part.drawing_view(center + Vector(*toward) * FAR, (0, 0, 1)))
    slots["Iso"].set_title(f"{'From the front' if front else 'Isometric'} (dashed = hidden)", fontsize=10)
    slots["Iso"].set_xticks([])
    slots["Iso"].set_yticks([])

    fig.suptitle(title, fontsize=12)
    fig.tight_layout()
    fig.savefig(path)
    plt.close(fig)
    return path


def _render_mesh_colours(pieces, title: str, path: Path, listed: list[dict], front: str | None) -> Path:
    from .bodies import as_trimesh
    from .mesh_render import PLAIN, render_triangles

    corners, colours = [], []
    for body, said in zip(pieces, listed):
        triangles = as_trimesh(body.shape).triangles
        corners.append(triangles)
        colours.append(np.tile(to_rgb(said["colour"]) if said["colour"] else PLAIN, (len(triangles), 1)))
    return render_triangles(np.concatenate(corners), title, path, np.concatenate(colours), front)


def _render_colours(part, title: str, path: Path, listed: list[dict], front: str | None) -> Path:
    from .mesh_render import PLAIN, render_triangles

    corners, colours = [], []
    for body, said in zip(bodies_of(part), listed):
        colour = to_rgb(said["colour"]) if said["colour"] else PLAIN
        for solid in body.solids:
            points, faces = solid.tessellate(TOLERANCE_MM, ANGULAR_TOLERANCE_RAD)
            corners.append(np.array([tuple(point) for point in points])[np.array(faces)])
            colours.append(np.tile(colour, (len(faces), 1)))
    return render_triangles(np.concatenate(corners), title, path, np.concatenate(colours), front)


def _draw(ax, view, is_mirrored: bool = False) -> None:
    """`is_mirrored` counts the axis along the bottom down, which leaves the picture as it is."""
    sign = -1 if is_mirrored else 1
    ax.add_collection(LineCollection(_polylines(view.hidden, sign), colors="#9a9a9a", linewidths=0.6, linestyles="dashed"))
    ax.add_collection(LineCollection(_polylines(view.visible, sign), colors="#111111", linewidths=1.2))
    ax.set_aspect("equal")
    ax.autoscale()
    ax.margins(0.08)
    if is_mirrored:
        ax.invert_xaxis()


def _polylines(edges, sign: int) -> list[np.ndarray]:
    lines = []
    for edge in edges:
        steps = (0, 1) if edge.geom_type == GeomType.LINE else np.linspace(0, 1, CURVE_POINTS)
        points = [edge.position_at(t) for t in steps]
        lines.append(np.array([(sign * p.X, p.Y) for p in points]))
    return lines
