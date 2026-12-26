"""tray: an open tray for small parts, with rounded compartments that are easy to pick from."""

import math

from build123d import *

# --- parameters (mm) ---
LENGTH = 127  # 76.2..228.6
WIDTH = 76.2  # 50.8..203.2
HEIGHT = 25.4  # 12.7..63.5

ROWS = 2  # count, 1..4
COLUMNS = 3  # count, 1..6

WALL = 2.032  # 1.27..3.81
FLOOR = 2.032  # 1.27..3.81
CORNER_RADIUS = 6.35  # 1.27..12.7, as far as the compartments leave room for it

# Each compartment, and how round its corners and the edge of its floor are.
pocket_length = (LENGTH - (COLUMNS + 1) * WALL) / COLUMNS
pocket_width = (WIDTH - (ROWS + 1) * WALL) / ROWS
pocket_depth = HEIGHT - FLOOR
pocket_radius = min(max(CORNER_RADIUS - WALL, 3), 0.3 * pocket_length, 0.3 * pocket_width)
floor_radius = min(0.8 * pocket_radius, 0.5 * pocket_depth)
corner_radius = min(CORNER_RADIUS, pocket_radius + WALL)  # rounder, and a compartment would come through it

# What the finished tray must measure, worked out from the requirements and not from the model.
# Volume: the block with its rounded corners, less each compartment, plus what the round edge of
# a compartment's floor leaves standing.
corner_loss = 4 - math.pi
block = (LENGTH * WIDTH - corner_loss * corner_radius**2) * HEIGHT
pocket_edge = 2 * (pocket_length + pocket_width) - 2 * corner_loss * pocket_radius
pocket = (pocket_length * pocket_width - corner_loss * pocket_radius**2) * pocket_depth
pocket_left = pocket_edge * (1 - math.pi / 4) * floor_radius**2
volume = block - ROWS * COLUMNS * (pocket - pocket_left)
EXPECT = {
    "size": (LENGTH, WIDTH, HEIGHT),
    "volume": (0.95 * volume, 1.05 * volume),
}

# --- model: Z is up on the printer, and the underside is flat ---
with BuildPart() as one_pocket:
    with BuildSketch():
        RectangleRounded(pocket_length, pocket_width, pocket_radius)
    extrude(amount=pocket_depth)
    fillet(one_pocket.faces().sort_by(Axis.Z)[0].edges(), floor_radius)

with BuildPart() as model:
    with BuildSketch():
        RectangleRounded(LENGTH, WIDTH, corner_radius)
    extrude(amount=HEIGHT)
    with Locations((0, 0, FLOOR)):
        with GridLocations(pocket_length + WALL, pocket_width + WALL, COLUMNS, ROWS):
            insert(one_pocket.part, mode=Mode.SUBTRACT)

part = model.part
