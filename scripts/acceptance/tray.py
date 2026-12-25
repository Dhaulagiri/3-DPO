"""tray: small-parts tray, 100 x 60 x 25 mm, with three compartments in a row.

What the stand-in agent "designs" in a rehearsal of the acceptance run (scripts/acceptance.sh).
"""

from build123d import *

# --- parameters (mm) ---
LENGTH = 100  # 60..200
WIDTH = 60  # 40..150
HEIGHT = 25  # 10..60
WALL = 2  # 1.2..4
DIVIDER = 2  # 1.2..4
FLOOR = 2  # 1.2..4
CORNER_RADIUS = 4  # 0.5..8
COMPARTMENTS = 3  # count, 1..8

inner_length = LENGTH - 2 * WALL - (COMPARTMENTS - 1) * DIVIDER
cell_length = inner_length / COMPARTMENTS
inner_width = WIDTH - 2 * WALL
depth = HEIGHT - FLOOR

# What the finished part must measure, over the parameters. volume is a hand estimate.
v = LENGTH * WIDTH * HEIGHT - inner_length * inner_width * depth
EXPECT = {
    "size": (LENGTH, WIDTH, HEIGHT),
    "volume": (0.95 * v, 1.05 * v),
}

# --- model: Z is up on the printer, and the underside should be flat ---
with BuildPart() as model:
    Box(LENGTH, WIDTH, HEIGHT, align=(Align.CENTER, Align.CENTER, Align.MIN))
    fillet(model.edges().filter_by(Axis.Z), CORNER_RADIUS)
    first = -LENGTH / 2 + WALL + cell_length / 2
    for i in range(COMPARTMENTS):
        with Locations((first + i * (cell_length + DIVIDER), 0, FLOOR)):
            Box(cell_length, inner_width, depth, align=(Align.CENTER, Align.CENTER, Align.MIN), mode=Mode.SUBTRACT)

part = model.part
