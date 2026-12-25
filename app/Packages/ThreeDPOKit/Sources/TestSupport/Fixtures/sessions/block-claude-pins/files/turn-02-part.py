"""block: a 40 x 20 x 10 mm block with a hole and a thicker spot at the front."""

from math import pi

from build123d import *

# --- parameters (mm) ---
LENGTH = 40  # 10..200
WIDTH = 20  # 10..200
HEIGHT = 10  # 2..100
# pin 1: the hole in the top
HOLE_DIAMETER = 5.08  # 2..10
HOLE_X = -8  # -15..15
HOLE_Y = -1.5  # -5..5
# pin 2: the thicker spot at the front
PAD_THICKNESS = 2  # 1..6
PAD_WIDTH = 8  # 4..12
PAD_X = 15  # -15..15

volume = LENGTH * WIDTH * HEIGHT - pi * (HOLE_DIAMETER / 2) ** 2 * HEIGHT + PAD_THICKNESS * PAD_WIDTH * HEIGHT
EXPECT = {
    "size": (LENGTH, WIDTH + PAD_THICKNESS, HEIGHT),
    "volume": (0.95 * volume, 1.05 * volume),
}

# --- model: Z is up on the printer, and the underside should be flat ---
on_bed = (Align.CENTER, Align.CENTER, Align.MIN)
with BuildPart() as model:
    Box(LENGTH, WIDTH, HEIGHT, align=on_bed)
    with Locations((PAD_X, -WIDTH / 2, 0)):
        Box(PAD_WIDTH, PAD_THICKNESS, HEIGHT, align=(Align.CENTER, Align.MAX, Align.MIN))
    with Locations((HOLE_X, HOLE_Y, 0)):
        Cylinder(HOLE_DIAMETER / 2, HEIGHT, align=on_bed, mode=Mode.SUBTRACT)

part = model.part
