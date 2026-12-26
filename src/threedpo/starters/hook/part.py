"""hook: a wall hook held by two countersunk No. 8 screws, one above the arm and one below it.

It is printed on its side. The layers then follow the hook round from the wall to the tip, and a
load bends them instead of pulling them apart.
"""

import math

from build123d import *

# --- parameters (mm) ---
REACH = 38.1  # 19.05..63.5, from the wall plate to the tip
TIP_HEIGHT = 19.05  # 10.16..38.1, how far the tip stands up
WIDTH = 19.05  # 15.24..38.1
THICKNESS = 6.35  # 3.81..10.16

SCREW_HOLE = 4.572  # 3.81..6.35, a little wider than the screw

# In the drawing x is out from the wall and y is up it.
screw_head = 2 * SCREW_HOLE
edge = 2.5  # around a screw's head
under_radius = 5  # where the arm meets the plate from below
bend_radius = min(0.45 * REACH, 0.6 * TIP_HEIGHT)
end_radius = min(0.45 * THICKNESS, 0.35 * TIP_HEIGHT)
low_screw = edge + screw_head / 2
arm = low_screw + screw_head / 2 + edge + under_radius  # the underside of the arm
tip = arm + THICKNESS + TIP_HEIGHT
high_screw = tip + edge + screw_head / 2  # clear of the tip, for the screwdriver
plate_height = high_screw + screw_head / 2 + edge
depth = THICKNESS + REACH + THICKNESS

# What the finished hook must measure, worked out from the requirements and not from the model.
# Volume: the plate, the arm and the tip, what the round corners add or take away, less two screw
# holes with their countersinks.
corner = 1 - math.pi / 4
profile = (
    THICKNESS * (plate_height + REACH + THICKNESS + TIP_HEIGHT)
    + corner * (2 * bend_radius**2 + under_radius**2)
    - corner * ((bend_radius + THICKNESS) ** 2 + 4 * end_radius**2)
)
sink = (screw_head - SCREW_HOLE) / 2
screw = math.pi / 4 * SCREW_HOLE**2 * THICKNESS + math.pi * sink**2 * (SCREW_HOLE / 2 + sink / 3)
volume = profile * WIDTH - 2 * screw
EXPECT = {
    "size": (depth, plate_height, WIDTH),
    "volume": (0.94 * volume, 1.05 * volume),
}

# --- model: Z is up on the printer, and the hook lies on its side ---
x_tip = THICKNESS + REACH
with BuildPart() as model:
    with BuildSketch():
        with BuildLine():
            FilletPolyline(
                (THICKNESS, 0), (THICKNESS, arm), (depth, arm), (depth, tip), (x_tip, tip),
                (x_tip, arm + THICKNESS), (THICKNESS, arm + THICKNESS), (THICKNESS, plate_height),
                radius=(under_radius, bend_radius + THICKNESS, end_radius, end_radius, bend_radius, bend_radius),
            )
            Polyline((THICKNESS, plate_height), (0, plate_height), (0, 0), (THICKNESS, 0))
        make_face()
        ends = [v for v in vertices() if abs(v.X - THICKNESS) < 0.01 and (v.Y < 0.01 or v.Y > plate_height - 0.01)]
        fillet(ends, end_radius)
    extrude(amount=WIDTH)

    # The holes lie on their sides too. A pointed top needs no support where a round one would.
    roof = math.radians(50)
    for y in (low_screw, high_screw):
        with BuildSketch(Plane((0, y, WIDTH / 2), x_dir=(0, 1, 0), z_dir=(1, 0, 0))):
            radius = SCREW_HOLE / 2
            Circle(radius)
            side = (radius * math.sin(roof), radius * math.cos(roof))
            Polygon((-side[0], side[1]), side, (0, radius / math.cos(roof)), align=None)
        extrude(amount=THICKNESS, mode=Mode.SUBTRACT)
        with Locations(Plane((THICKNESS - sink / 2, y, WIDTH / 2), z_dir=(1, 0, 0))):
            Cone(SCREW_HOLE / 2, screw_head / 2, sink, mode=Mode.SUBTRACT)

part = Pos(-depth / 2, -plate_height / 2, 0) * model.part
