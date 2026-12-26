"""clip: holds cables side by side on a desk. Each cable snaps in, and tape holds the clip down.

It is printed standing on one end. The layers then follow each arm round its cable, so an arm bends
when a cable goes in instead of splitting. Put double-sided tape on the long flat side.
"""

import math

from build123d import *

# --- parameters (mm) ---
CABLES = 3  # count, 1..6
CABLE_DIAMETER = 6.35  # 2.54..12.7
OPENING = 80  # %, 75..95, of the cable, so less holds it tighter

WIDTH = 12.7  # 6.35..25.4, along the cables
WALL = 2.54  # 1.524..3.81
BASE_THICKNESS = 3.048  # 2.032..6.35

# In the drawing x is across the cables and y is up from the desk.
channel = CABLE_DIAMETER + 0.3  # with a little room
radius = channel / 2
slot = channel * OPENING / 100
center = BASE_THICKNESS + radius
lip = center + math.sqrt(radius**2 - (slot / 2) ** 2)  # where the opening is narrowest
top = lip + 0.2 * channel
length = CABLES * channel + (CABLES + 1) * WALL
end_radius = 0.45 * WALL

# What the finished clip must measure, worked out from the requirements and not from the model.
# Volume: the block, less each channel. A channel is a circle up to the lip and then a funnel that
# opens to the circle's full width.
half_angle = math.asin(slot / channel)
circle_to_lip = math.pi * radius**2 - radius**2 * (half_angle - math.sin(half_angle) * math.cos(half_angle))
funnel = (slot + channel) / 2 * (top - lip)
profile = length * top - CABLES * (circle_to_lip + funnel) - 2 * (1 - math.pi / 4) * end_radius**2
volume = profile * WIDTH
EXPECT = {
    "size": (length, top, WIDTH),
    "volume": (0.95 * volume, 1.05 * volume),
}

# --- model: Z is up on the printer, and the clip stands on one end ---
with BuildPart() as model:
    with BuildSketch():
        with Locations((0, top / 2)):
            Rectangle(length, top)
        fillet(vertices().group_by(Axis.Y)[-1], end_radius)
        with GridLocations(channel + WALL, 0, CABLES, 1):
            with Locations((0, center)):
                Circle(radius, mode=Mode.SUBTRACT)
            Polygon((-slot / 2, lip), (slot / 2, lip), (radius, top), (-radius, top), align=None, mode=Mode.SUBTRACT)
    extrude(amount=WIDTH)

part = Pos(0, -top / 2, 0) * model.part
