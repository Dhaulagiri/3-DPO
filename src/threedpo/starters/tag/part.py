"""tag: a name tag with raised letters and a hole for a key ring or a strap. It grows with the text."""

import math

from build123d import *
from threedpo import lettering

TEXT = "Alex"  # what the tag says, on one line

# --- parameters (mm) ---
LETTER_HEIGHT = 12.7  # 7.62..25.4, of a capital letter
LETTER_RAISE = 1.016  # 0.762..2.032, how far the letters stand up
MARGIN = 5.08  # 3.81..12.7, around the text
THICKNESS = 3.048  # 2.032..5.08, without the letters
CORNER_RADIUS = 5.08  # 1.27..7.62
HOLE_DIAMETER = 5.08  # 3.81..7.62

letters = lettering.line(TEXT, height=LETTER_HEIGHT)
text_size = letters.bounding_box().size
hole_edge = 3  # from the hole to the end of the tag
hole_room = hole_edge + HOLE_DIAMETER
length = hole_room + MARGIN + text_size.X + MARGIN
width = max(text_size.Y, LETTER_HEIGHT) + 2 * MARGIN
corner_radius = min(CORNER_RADIUS, 0.45 * width)

# What the finished tag must measure: the plate around the text, less its corners and the hole,
# with the letters on top.
plate = length * width - (4 - math.pi) * corner_radius**2 - math.pi / 4 * HOLE_DIAMETER**2
volume = plate * THICKNESS + letters.area * LETTER_RAISE
EXPECT = {
    "size": (length, width, THICKNESS + LETTER_RAISE),
    "volume": (0.97 * volume, 1.03 * volume),
}

# --- model: Z is up on the printer, and the tag lies on its back ---
with BuildPart() as model:
    with BuildSketch():
        RectangleRounded(length, width, corner_radius)
        with Locations((-length / 2 + hole_edge + HOLE_DIAMETER / 2, 0)):
            Circle(HOLE_DIAMETER / 2, mode=Mode.SUBTRACT)
    extrude(amount=THICKNESS)
    with BuildSketch(Plane.XY.offset(THICKNESS)):
        with Locations((hole_room / 2, 0)):
            insert(letters.faces())
    extrude(amount=LETTER_RAISE)

part = model.part
