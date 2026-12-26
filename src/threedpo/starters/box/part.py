"""box: a box and its lid, printed side by side. The lid lies upside down, and its rim fits inside the box."""

import math

from build123d import *

# --- parameters (mm) ---
LENGTH = 101.6  # 50.8..203.2
WIDTH = 63.5  # 38.1..114.3
HEIGHT = 38.1  # 19.05..101.6, without the lid

WALL = 2.032  # 1.27..3.81, and the floor and the lid
CORNER_RADIUS = 6.35  # 2.54..12.7
LID_CLEARANCE = 0.254  # 0.127..0.381, around the lid's rim, so more is looser

apart = 6  # between the box and its lid on the printer
inner_radius = max(CORNER_RADIUS - WALL, 1)
rim_height = 6
rim_wall = 1.6
rim_length = LENGTH - 2 * WALL - 2 * LID_CLEARANCE
rim_width = WIDTH - 2 * WALL - 2 * LID_CLEARANCE
rim_radius = inner_radius - LID_CLEARANCE
rim_inner_radius = max(rim_radius - rim_wall, 0.4)
groove = 0.4 * WALL  # off both edges where the box and its lid meet, for a fingernail

# What the finished box must measure, worked out from the requirements and not from the model.
# Volume: the box less its inside, the lid's plate, and the rim as a ring. The groove is taken off
# the outside of the box and of the lid, all the way round.
corner_loss = 4 - math.pi
outline = LENGTH * WIDTH - corner_loss * CORNER_RADIUS**2
inside = (LENGTH - 2 * WALL) * (WIDTH - 2 * WALL) - corner_loss * inner_radius**2
rim = (
    rim_length * rim_width - corner_loss * rim_radius**2
    - (rim_length - 2 * rim_wall) * (rim_width - 2 * rim_wall) + corner_loss * rim_inner_radius**2
)
around = 2 * (LENGTH + WIDTH) - 2 * corner_loss * CORNER_RADIUS
volume = outline * HEIGHT - inside * (HEIGHT - WALL) + outline * WALL + rim * rim_height - around * groove**2
EXPECT = {
    "solids": 2,
    "size": (LENGTH, 2 * WIDTH + apart, HEIGHT),
    "volume": (0.96 * volume, 1.04 * volume),
}

# --- model: Z is up on the printer, and both pieces lie flat ---
with BuildPart() as box:
    with BuildSketch():
        RectangleRounded(LENGTH, WIDTH, CORNER_RADIUS)
    extrude(amount=HEIGHT)
    chamfer(box.faces().sort_by(Axis.Z)[-1].edges(), groove)
    with BuildSketch(Plane.XY.offset(WALL)):
        RectangleRounded(LENGTH - 2 * WALL, WIDTH - 2 * WALL, inner_radius)
    extrude(amount=HEIGHT - WALL, mode=Mode.SUBTRACT)

with BuildPart() as lid:
    with BuildSketch():
        RectangleRounded(LENGTH, WIDTH, CORNER_RADIUS)
    extrude(amount=WALL)
    chamfer(lid.faces().sort_by(Axis.Z)[-1].edges(), groove)
    with BuildSketch(Plane.XY.offset(WALL)):
        RectangleRounded(rim_length, rim_width, rim_radius)
    extrude(amount=rim_height)
    # So that the rim finds its way into the box.
    chamfer(lid.faces().sort_by(Axis.Z)[-1].edges(), 0.5)
    with BuildSketch(Plane.XY.offset(WALL)):
        RectangleRounded(rim_length - 2 * rim_wall, rim_width - 2 * rim_wall, rim_inner_radius)
    extrude(amount=rim_height, mode=Mode.SUBTRACT)

shift = (WIDTH + apart) / 2
with BuildPart() as model:
    insert(Pos(0, shift, 0) * box.part)
    insert(Pos(0, -shift, 0) * lid.part)

part = model.part
