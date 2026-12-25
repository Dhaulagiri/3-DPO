"""horned-dinosaur: a chubby little dinosaur lying on its tummy, with three blunt horns."""

import math

from build123d import *

# --- parameters (mm) ---
BODY_WIDTH = 40  # 36..46
HEAD_WIDTH = 32  # 28..36
FRILL_WIDTH = 42  # 38..48, the bony collar behind the head
FRILL_THICKNESS = 6  # 4..8
HORN_LENGTH = 12  # 8..16, the two long ones; the one on the nose is half that
HORN_WIDTH = 8  # 7..10, at the foot of the long ones
TAIL_LENGTH = 12  # 12..20, behind the body
PAW_WIDTH = 13  # 11..15
EYE_WIDTH = 10  # 9..11

# --- where things are ---
# Everything round is cut off by the bed at 0.65 of its radius below its middle, where its side
# leans out by about 40 degrees: a flat tummy to stand on, and no need for supports.
sit = 0.65
body_radius = BODY_WIDTH / 2
body_z = sit * body_radius
head_radius = HEAD_WIDTH / 2
head_y = -body_radius
head_z = sit * head_radius
frill_y = head_y + 0.7 * head_radius
frill_z = 20
frill_tilt = math.radians(12)
knob_radius = 4.5
knob_ring = FRILL_WIDTH / 2 - 2
paw_x = body_radius - 5
horn_tip = 0.3 * HORN_WIDTH
horn_sink = 4  # how deep a horn is rooted in the head
tail_tip = 4
tail_end = body_radius + TAIL_LENGTH

# What the finished part must measure, worked out from the requirements and not from the model.
# Length: from the snout to the end of the tail. Width: paw to paw, or the frill
# where that is wider, or its two lowest knobs, which stand 30 degrees up from its sides. Height: the knob on top of the frill, or the long horns once they reach
# higher.
brow = Vector(0.38, -0.32, 0.87).normalized()
horn_lean = Vector(0.22, -0.42, 0.88).normalized()
nose = Vector(0, -0.7, 0.71).normalized()
frill_top = frill_z + (knob_ring + knob_radius) * math.cos(frill_tilt) + FRILL_THICKNESS / 2 * math.sin(frill_tilt)
knobs_width = 2 * (knob_ring * math.cos(math.radians(30)) + knob_radius)
horn_top = head_z + head_radius * brow.Z + HORN_LENGTH * horn_lean.Z


# Volume: body and head are balls cut by the bed; where they meet, about 7 % of the body and 22 %
# of the head lie inside the other. The frill is what stands out round the body, with its knobs;
# half of each paw and the end of the tail show; then the horns.
def ball(r):
    return 4 / 3 * math.pi * r**3 * (2 + 3 * sit - sit**3) / 4


volume = (
    0.93 * ball(body_radius)
    + 0.78 * ball(head_radius)
    + FRILL_THICKNESS * (1.1 * math.pi * FRILL_WIDTH**2 / 4 - 0.75 * math.pi * body_radius**2)
    + 5 * 0.55 * math.pi * knob_radius**2 * FRILL_THICKNESS
    + 4 * 0.5 * math.pi * PAW_WIDTH**2 / 4 * 8
    + math.pi * 6.5**2 * TAIL_LENGTH
    + 2.5 * math.pi * (0.4 * HORN_WIDTH) ** 2 * HORN_LENGTH
)
EXPECT = {
    "size": (max(2 * paw_x + PAW_WIDTH, FRILL_WIDTH, knobs_width), tail_end - (head_y - head_radius), max(frill_top, horn_top)),
    "volume": (0.92 * volume, 1.08 * volume),
}
FRONT = "-Y"  # its face


# --- model: Z is up on the printer, and the underside is the flat tummy ---
def on_the_head(direction, out):
    """The point `out` mm outside the head's surface in a direction from its middle."""
    return Vector(0, head_y, head_z) + direction.normalized() * (head_radius + out)


def ball_at(middle, r, poles, seam=None):
    """A ball whose poles, where its mesh pinches to a point, lie in a direction that buries them."""
    return Plane(middle, x_dir=seam, z_dir=poles) * Sphere(r)


def horn(root, lean, length, width):
    """A cone with a rounded tip, sunk into the head."""
    start = root - lean * horn_sink
    cone = Plane(start, z_dir=lean) * Cone(width / 2, horn_tip, length + horn_sink, align=(Align.CENTER, Align.CENTER, Align.MIN))
    return fillet(cone.edges().sort_by(lambda edge: (edge.center() - start).dot(lean))[-1], 0.8 * horn_tip)


def both_sides(shape):
    return shape + mirror(shape, Plane.YZ)


above_bed = Pos(0, 0, 100) * Box(300, 300, 200)

# Two pieces of one ball: a zone round an upright axis, which the bed can cut without upsetting the
# kernel's box round it, and a cap with its poles out at the sides, so that none shows on the back.
torso = Pos(0, 0, body_z) * Sphere(body_radius, arc_size1=-math.degrees(math.asin(sit)), arc_size2=30, align=None)
torso += ball_at((0, 0, body_z), body_radius, (0, 1, 0)) & Pos(0, 0, body_z + body_radius / 2 + 100) * Box(300, 300, 200)
head = ball_at((0, head_y, head_z), head_radius, nose) & above_bed

# The frill: a disc with straight sides down to the bed at 45 degrees, and knobs along the top.
frill_face = Plane((0, frill_y, frill_z), x_dir=(1, 0, 0), z_dir=(0, -math.cos(frill_tilt), math.sin(frill_tilt)))
radius = FRILL_WIDTH / 2
low = radius * math.sqrt(0.5)
with BuildPart() as frill:
    with BuildSketch(frill_face):
        Circle(radius)
        Polygon((-low, -low), (low, -low), (0, -2 * low), align=None)
        with PolarLocations(knob_ring, 5, start_angle=30, angular_range=120, endpoint=True):
            Circle(knob_radius)
    extrude(amount=FRILL_THICKNESS / 2, both=True)
frill = frill.part & above_bed

paw = Cylinder(PAW_WIDTH / 2, 8, align=(Align.CENTER, Align.CENTER, Align.MIN))
paw = fillet(paw.edges().group_by(Axis.Z)[-1], 4)
paws = both_sides(Pos(paw_x, head_y + 6, 0) * paw + Pos(paw_x, 0.4 * body_radius, 0) * paw)

# The tail points a little down, from inside the body to a round end lying on the bed.
tail_start = Vector(0, body_radius - 9, sit * 13)
tail_stop = Vector(0, tail_end - tail_tip, sit * tail_tip)
tail = Plane(tail_start, z_dir=tail_stop - tail_start) * Cone(13, tail_tip, (tail_stop - tail_start).length, align=(Align.CENTER, Align.CENTER, Align.MIN))
tail += Pos(*tail_stop) * Sphere(tail_tip)

# The smile: a curved groove a little over 1 mm deep.
smile_curve = Plane.XZ.offset(-head_y) * Pos(0, head_z + 3) * SlotArc(CenterArc((0, 0), 9, 215, 110), 1.8)
smile = extrude(smile_curve, 2 * head_radius) - Pos(0, head_y, head_z) * Sphere(head_radius - 1.3)

dinosaur = torso + head + frill + paws + (tail & above_bed) - smile

horns = both_sides(horn(on_the_head(brow, 0), horn_lean, HORN_LENGTH, HORN_WIDTH))
nose_horn = horn(on_the_head(nose, 0), Vector(0, -0.35, 0.94).normalized(), HORN_LENGTH / 2, 0.85 * HORN_WIDTH)

eye_out = Vector(0.62, -0.68, 0.36)
eye_at = on_the_head(eye_out, -0.25 * EYE_WIDTH)  # so that a quarter of it stands out
eye = ball_at(eye_at, EYE_WIDTH / 2, eye_out.cross(Vector(0, 0, 1)), seam=-eye_out)
eyes = both_sides(eye)

part = dinosaur + eyes + horns + nose_horn

