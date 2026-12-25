"""Draw the keychain that the site shows beside the picture it was traced from.

    uv run python site/scripts/draw_keychain.py

Run it from the repository's root after changing designs/fox-keychain, and slice it again for the
figures in site/src/data/site.ts. The picture is the built part, not a drawing of one.
"""

import math
from pathlib import Path

import numpy as np
from matplotlib.colors import to_rgb
from PIL import Image

from threedpo import mesh_render
from threedpo.bodies import bodies_of
from threedpo.design import run_design

ROOT = Path(__file__).resolve().parents[2]
WIDE = 1200  # pixels, twice what the page shows
FINER = 3  # drawn this many times larger, for smooth edges
TURNED, ABOVE = math.radians(-14), math.radians(52)  # where it is seen from

part, _ = run_design(ROOT / "designs/fox-keychain/part.py")
corners, colours = [], []
for body in bodies_of(part):
    points, triangles = body.shape.tessellate(0.02, 0.1)
    corners.append(np.array([tuple(p) for p in points])[np.array(triangles)])
    colours.append(np.tile(to_rgb(body.colour), (len(triangles), 1)))

right = np.array([math.cos(TURNED), math.sin(TURNED), 0])
viewer = np.array([math.sin(TURNED) * math.cos(ABOVE), -math.cos(TURNED) * math.cos(ABOVE), math.sin(ABOVE)])
mesh_render.PIXELS = WIDE * FINER
image, _ = mesh_render.draw_view(np.concatenate(corners), right, np.cross(viewer, right), np.concatenate(colours))
image[..., :3] = np.clip(image[..., :3] * 1.08, 0, 1)
picture = Image.fromarray((image[::-1] * 255).astype(np.uint8), "RGBA")
size = (picture.width // FINER, picture.height // FINER)
picture = picture.convert("RGBa").resize(size, Image.Resampling.BOX).convert("RGBA")
file = ROOT / "site/src/assets/fox-keychain/keychain.webp"
file.parent.mkdir(parents=True, exist_ok=True)
picture.save(file, quality=88)
print(f"Wrote {file.relative_to(ROOT)}, {picture.width} x {picture.height}, {file.stat().st_size // 1024} KB")
