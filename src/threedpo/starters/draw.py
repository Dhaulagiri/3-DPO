"""Draws the starters' pictures from their designs: `uv run python -m threedpo.starters.draw`.

A picture has nothing behind the object, so that it can stand on a light window and on a dark one.
"""

import tempfile
from pathlib import Path

import numpy as np
import trimesh
from build123d import export_stl
from PIL import Image

from ..design import run_design
from ..mesh_render import draw_view
from . import NAMES, picture, script

SIDE = 240  # pixels: twice what the app shows
MARGIN = 6
# Which way is up in the picture and where it is looked at from, for the design as it is modelled.
# The hook and the clip are printed on their sides and shown the way they are used.
VIEWS = {
    "tray": ((0, 0, 1), (0.6, -1, 1.1)),
    "hook": ((0, 1, 0), (0.9, 0.5, 1)),
    "clip": ((0, 1, 0), (0.5, 0.75, 1)),
    "tag": ((0, 1, 0), (0.25, -0.55, 1)),
    "box": ((0, 0, 1), (0.9, -0.8, 0.9)),
}


def draw(starter: str) -> Image.Image:
    part, _ = run_design(script(starter))
    with tempfile.TemporaryDirectory() as folder:
        stl = Path(folder) / "part.stl"
        export_stl(part, stl, tolerance=0.01, angular_tolerance=0.1)
        corners = trimesh.load_mesh(stl).triangles
    upward, toward = VIEWS[starter]
    right = np.cross(upward, toward)
    seen, _ = draw_view(np.asarray(corners), right, np.cross(toward, right))
    # Colors are weighted by how much of a pixel is covered, or the empty ones would darken the edge.
    whole = Image.fromarray(np.round(seen[::-1] * 255).astype(np.uint8), "RGBA").convert("RGBa")
    whole.thumbnail((SIDE - 2 * MARGIN,) * 2, Image.Resampling.BOX)
    sheet = Image.new("RGBa", (SIDE, SIDE))
    sheet.paste(whole, ((SIDE - whole.width) // 2, (SIDE - whole.height) // 2))
    return sheet.convert("RGBA")


if __name__ == "__main__":
    for starter in NAMES:
        draw(starter).save(picture(starter), optimize=True)
        print(picture(starter))
