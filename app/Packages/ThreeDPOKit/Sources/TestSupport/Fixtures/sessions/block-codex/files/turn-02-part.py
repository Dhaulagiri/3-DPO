"""Rectangular block with a centered vertical through-hole."""

from math import pi
from build123d import *

# --- parameters (mm) ---
LENGTH = 40
WIDTH = 20
HEIGHT = 10
HOLE_DIAMETER = 8
HOLE_COMPENSATION = 0.2

# What the finished part must measure, written from the requirements before modelling, as
# expressions over the parameters. volume is a hand estimate with a margin.
radius = (HOLE_DIAMETER + HOLE_COMPENSATION) / 2
v = (LENGTH * WIDTH - pi * radius**2) * HEIGHT
EXPECT = {
    "size": (LENGTH, WIDTH, HEIGHT),
    "volume": (0.99 * v, 1.01 * v),
}

# --- model: Z is up on the printer, and the underside should be flat ---
with BuildPart() as model:
    bed = (Align.CENTER, Align.CENTER, Align.MIN)
    Box(LENGTH, WIDTH, HEIGHT, align=bed)
    Cylinder(radius, HEIGHT, align=bed, mode=Mode.SUBTRACT)

part = model.part
