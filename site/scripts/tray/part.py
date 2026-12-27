"""tray: the parts tray the page starts with, for export_slices.py. Its measurements are `startingTray` in site/src/lib/tray.ts."""

from build123d import *

# --- parameters (mm) ---
LENGTH = 101.6
WIDTH = 63.5
HEIGHT = 25.4
WALL = 2.032
DIVIDER = 2.032
FLOOR = 2.032
CORNER_RADIUS = 4.064
COMPARTMENTS = 3

inside = (LENGTH - 2 * WALL - (COMPARTMENTS - 1) * DIVIDER) / COMPARTMENTS

EXPECT = {"size": (LENGTH, WIDTH, HEIGHT)}

# --- model ---
with BuildPart() as model:
    with BuildSketch():
        RectangleRounded(LENGTH, WIDTH, CORNER_RADIUS)
    extrude(amount=HEIGHT)
    with BuildSketch(Plane.XY.offset(FLOOR)):
        with GridLocations(inside + DIVIDER, 0, COMPARTMENTS, 1):
            Rectangle(inside, WIDTH - 2 * WALL)
    extrude(amount=HEIGHT - FLOOR, mode=Mode.SUBTRACT)

part = model.part
