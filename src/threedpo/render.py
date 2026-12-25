"""Draw a part as a four-view sheet: top, front and right with millimetre axes, plus an isometric view."""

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
from build123d import GeomType
from matplotlib.collections import LineCollection
from matplotlib.colors import to_rgb

from .bodies import bodies_of
from .viewport import ANGULAR_TOLERANCE_RAD, TOLERANCE_MM

FAR = 10_000
CURVE_POINTS = 33

# name, viewpoint direction, up, horizontal label, vertical label
ORTHO_VIEWS = [
    ("Top", (0, 0, 1), (0, 1, 0), "X", "Y"),
    ("Front", (0, -1, 0), (0, 0, 1), "X", "Z"),
    ("Right", (1, 0, 0), (0, 0, 1), "Y", "Z"),
]


def render(part, title: str, path: Path, bodies: list[dict] | None = None) -> Path:
    """Draw the sheet and return its path. A mesh design has no edges to draw, so it is shaded. So is
    a design in several colours, to show them: `bodies` is what `bodies.assign` says of it."""
    if not hasattr(part, "drawing_view"):
        from .mesh_render import render_triangles  # here, so a CAD build does not load the mesh kernel

        return render_triangles(part.triangles, title, path)
    if bodies:
        return _render_colours(part, title, path, bodies)
    fig, axes = plt.subplots(2, 2, figsize=(11, 9), dpi=130)
    slots = {"Top": axes[0][0], "Iso": axes[0][1], "Front": axes[1][0], "Right": axes[1][1]}

    for name, direction, up, horizontal, vertical in ORTHO_VIEWS:
        viewpoint = tuple(FAR * v for v in direction)
        view = part.drawing_view(viewpoint, up, look_at=(0, 0, 0))
        ax = slots[name]
        _draw(ax, view)
        ax.set_title(f"{name} ({horizontal} right, {vertical} up) - mm", fontsize=10)
        ax.set_xlabel(horizontal)
        ax.set_ylabel(vertical)
        ax.grid(True, color="#e3e3e3", linewidth=0.5)

    center = part.bounding_box().center()
    iso_from = (center.X + FAR, center.Y - FAR, center.Z + 0.8 * FAR)
    _draw(slots["Iso"], part.drawing_view(iso_from, (0, 0, 1)))
    slots["Iso"].set_title("Isometric (dashed = hidden)", fontsize=10)
    slots["Iso"].set_xticks([])
    slots["Iso"].set_yticks([])

    fig.suptitle(title, fontsize=12)
    fig.tight_layout()
    fig.savefig(path)
    plt.close(fig)
    return path


def _render_colours(part, title: str, path: Path, listed: list[dict]) -> Path:
    from .mesh_render import PLAIN, render_triangles

    corners, colours = [], []
    for body, said in zip(bodies_of(part), listed):
        colour = to_rgb(said["colour"]) if said["colour"] else PLAIN
        for solid in body.solids:
            points, faces = solid.tessellate(TOLERANCE_MM, ANGULAR_TOLERANCE_RAD)
            corners.append(np.array([tuple(point) for point in points])[np.array(faces)])
            colours.append(np.tile(colour, (len(faces), 1)))
    return render_triangles(np.concatenate(corners), title, path, np.concatenate(colours))


def _draw(ax, view) -> None:
    ax.add_collection(LineCollection(_polylines(view.hidden), colors="#9a9a9a", linewidths=0.6, linestyles="dashed"))
    ax.add_collection(LineCollection(_polylines(view.visible), colors="#111111", linewidths=1.2))
    ax.set_aspect("equal")
    ax.autoscale()
    ax.margins(0.08)


def _polylines(edges) -> list[np.ndarray]:
    lines = []
    for edge in edges:
        steps = (0, 1) if edge.geom_type == GeomType.LINE else np.linspace(0, 1, CURVE_POINTS)
        points = [edge.position_at(t) for t in steps]
        lines.append(np.array([(p.X, p.Y) for p in points]))
    return lines
