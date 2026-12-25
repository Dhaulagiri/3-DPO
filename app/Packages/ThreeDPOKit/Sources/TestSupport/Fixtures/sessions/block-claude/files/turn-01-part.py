"""block: 40 x 20 x 10 mm block with a vertical through hole in the middle."""

import math

from build123d import *

# --- parameters (mm) ---
LENGTH = 40
WIDTH = 20
HEIGHT = 10
HOLE_DIAMETER = 6  # nominal size the hole should print at
HOLE_COMPENSATION = 0.2  # printed holes come out small, so cut this much larger

hole_cut = HOLE_DIAMETER + HOLE_COMPENSATION

# What the finished part must measure, written from the requirements before modelling, as
# expressions over the parameters. volume is a hand estimate with a margin.
v = LENGTH * WIDTH * HEIGHT - math.pi * (hole_cut / 2) ** 2 * HEIGHT
EXPECT = {
    "size": (LENGTH, WIDTH, HEIGHT),
    "volume": (0.95 * v, 1.05 * v),
}

# --- model: Z is up on the printer, and the underside should be flat ---
with BuildPart() as model:
    Box(LENGTH, WIDTH, HEIGHT)
    Cylinder(hole_cut / 2, HEIGHT, mode=Mode.SUBTRACT)

part = model.part
