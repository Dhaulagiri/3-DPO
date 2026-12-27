"""cable-clip: screws to a desk edge and holds one 7 mm cable, which snaps in from above."""

import math

from build123d import *

# --- parameters (mm) ---
BASE_LENGTH = 30  # 20..80
WIDTH = 16  # 8..40
BASE_THICKNESS = 3  # 2..6
CORNER_RADIUS = 3  # 0.5..6

CABLE_DIAMETER = 7  # 3..15
HOLDER_WALL = 2.5  # 1.6..5
CABLE_FLOOR = 1  # 0.6..5, material between the cable and the base
SLOT_WIDTH = 5  # 2..6, narrower than the cable, so it snaps in
HOLDER_X = 7  # -20..20

SCREW_X = -9  # -30..30
SCREW_CLEARANCE_RADIUS = 2.1  # 1.5..3.5, M4
SCREW_HEAD_RADIUS = 4.2  # 2.5..7

holder_radius = CABLE_DIAMETER / 2 + HOLDER_WALL
cable_z = BASE_THICKNESS + CABLE_FLOOR + CABLE_DIAMETER / 2

# What the finished part must measure, worked out from the requirements and not from the model.
# Length: the base, or further if the holder is moved out past its end.
# Height: the entry slot removes the holder's crown, so the top is where the slot meets the
# holder's outside: 7.5 + sqrt(6^2 - 2.5^2) = 12.95 mm as drawn.
# Volume: the base less its rounded corners, the screw hole and its countersink (about 1370 mm3),
# plus the holder's profile along the width (about 57 mm2 x 16). The profile is straight sides
# with a round top, less the cable and the part of the slot between the cable and the outside.
slot_top = math.sqrt(max(holder_radius**2 - (SLOT_WIDTH / 2) ** 2, 0))
slot_bottom = math.sqrt(max((CABLE_DIAMETER / 2) ** 2 - (SLOT_WIDTH / 2) ** 2, 0))
countersink = SCREW_HEAD_RADIUS - SCREW_CLEARANCE_RADIUS
base_volume = (
    (BASE_LENGTH * WIDTH - (4 - math.pi) * CORNER_RADIUS**2) * BASE_THICKNESS
    - math.pi * SCREW_CLEARANCE_RADIUS**2 * BASE_THICKNESS
    - math.pi / 3 * countersink**3
)
holder_profile = (
    2 * holder_radius * (cable_z - BASE_THICKNESS)
    + math.pi * holder_radius**2 / 2
    - math.pi * CABLE_DIAMETER**2 / 4
    - SLOT_WIDTH * (slot_top - slot_bottom)
)
volume = base_volume + holder_profile * WIDTH
EXPECT = {
    "size": (
        max(BASE_LENGTH / 2, HOLDER_X + holder_radius) - min(-BASE_LENGTH / 2, HOLDER_X - holder_radius),
        WIDTH,
        cable_z + slot_top,
    ),
    "volume": (0.93 * volume, 1.07 * volume),
}

# --- model: Z is up on the printer, and the underside is the flat base ---
with BuildPart() as model:
    with Locations((0, 0, BASE_THICKNESS / 2)):
        Box(BASE_LENGTH, WIDTH, BASE_THICKNESS)
    fillet(model.edges().filter_by(Axis.Z), CORNER_RADIUS)

    # Holder profile: a round top on straight sides, so nothing overhangs the base.
    with BuildSketch(Plane.XZ):
        with Locations((HOLDER_X, cable_z)):
            Circle(holder_radius)
        with Locations((HOLDER_X, (BASE_THICKNESS + cable_z) / 2)):
            Rectangle(2 * holder_radius, cable_z - BASE_THICKNESS)
        with Locations((HOLDER_X, cable_z)):
            Circle(CABLE_DIAMETER / 2, mode=Mode.SUBTRACT)
        with Locations((HOLDER_X, cable_z + holder_radius)):
            Rectangle(SLOT_WIDTH, 2 * holder_radius, mode=Mode.SUBTRACT)
    extrude(amount=WIDTH / 2, both=True)

    with Locations((SCREW_X, 0, BASE_THICKNESS)):
        CounterSinkHole(SCREW_CLEARANCE_RADIUS, SCREW_HEAD_RADIUS, depth=BASE_THICKNESS)

part = model.part
