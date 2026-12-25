"""block: a 40 x 20 x 10 mm block."""

from build123d import *

# --- parameters (mm) ---
LENGTH = 40  # 10..200
WIDTH = 20  # 10..200
HEIGHT = 10  # 2..100

volume = LENGTH * WIDTH * HEIGHT
EXPECT = {
    "size": (LENGTH, WIDTH, HEIGHT),
    "volume": (0.95 * volume, 1.05 * volume),
}

# --- model: Z is up on the printer, and the underside should be flat ---
with BuildPart() as model:
    Box(LENGTH, WIDTH, HEIGHT, align=(Align.CENTER, Align.CENTER, Align.MIN))

part = model.part
