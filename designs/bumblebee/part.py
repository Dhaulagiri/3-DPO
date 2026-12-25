"""bumblebee: a chubby little bumblebee sitting upright, in yellow, black and cream."""

import math

from build123d import *

# --- parameters (mm) ---
HEIGHT = 60  # 54..64, to the top of the feelers
BODY_WIDTH = 39  # 36..42
STRIPES = 3  # count, 2..5, below the collar; the top one is always black
WING_HEIGHT = 13.6  # 12..15, of the wings and of the fluffy collar they grow from
EYE_WIDTH = 3.6  # 3.2..4.8, each 0.4 mm more is two more filament changes

YELLOW, BLACK, CREAM = "#F6B820", "#1C1C1E", "#FFF3D6"

# --- where things are ---
# The printer changes filament for every colour a layer has beyond the first, so the colours lie in
# bands right across the bee, one change each, and the wings are as tall as the cream band. Only the
# face shares its layers with another colour, and the eyes and the smile share the same few.
layer = 0.2


def at_layer(z):
    """The nearest height at which a layer starts, for a colour to start or end there."""
    return round(z / layer) * layer


collar_low = at_layer(HEIGHT / 3)
collar_top = at_layer(collar_low + WING_HEIGHT)
head_top = at_layer(HEIGHT - 4.6)
stripes = [at_layer(collar_low * i / STRIPES) for i in range(STRIPES + 1)]

belly = BODY_WIDTH / 2
belly_z = 0.48 * collar_low


def body_radius(z):
    """The body is an egg, cut off by the bed and by the collar."""
    return belly * math.sqrt(1 - ((z - belly_z) / (1.1 * collar_low if z < belly_z else 1.25 * collar_low)) ** 2)


shoulder = body_radius(collar_low)
tuft = 0.56 * WING_HEIGHT
tuft_ring = shoulder - 0.8 * tuft
head_radius = 0.45 * BODY_WIDTH
head_low = collar_top - 6  # where the head would end if the collar did not cut it off
head_z = (head_low + head_top) / 2
head_half = (head_top - head_low) / 2

neck = head_radius * math.sqrt(1 - ((collar_top - head_z) / head_half) ** 2)

wing_lean = math.radians(47)  # from the bed, steep enough to print without supports
wing_radius = 4.8  # of its round end
wing_back = 22  # degrees
wing_up, wing_side = Vector(math.cos(wing_lean), math.sin(wing_lean)), Vector(-math.sin(wing_lean), math.cos(wing_lean))
wing_end = Vector(shoulder, 0) + wing_side * wing_radius
wing_end += wing_up * ((WING_HEIGHT - wing_radius - wing_end.Y) / wing_up.Y)

# An even number of layers: the printer starts a layer in the colour it ended the last one in, and
# comes out of the face in yellow.
eye_height = round(EYE_WIDTH / (2 * layer)) * 2 * layer
eye_low = at_layer(head_z - 0.8 * EYE_WIDTH)
eye_turn = 28  # degrees round the head from the front
eye_out = 1  # how far an eye stands out of the head

foot_radius = 5.2
foot_y = 2.6 - belly
feeler_tip = 2.9


def puff(low, high):
    """How far a stripe stands out from the egg in its middle, less where it meets the bed."""
    return (0.05 if low == 0 else 0.09) * (high - low)


def stripe_radius(low, high):
    """The widest a stripe gets: its middle, or a little to the side of that if it slopes."""
    middle = body_radius((low + high) / 2) + puff(low, high)
    slope, bend = (body_radius(high) - body_radius(low)) / 2, middle - (body_radius(low) + body_radius(high)) / 2
    return middle + slope**2 / (4 * bend)


# What the finished part must measure, worked out from the requirements and not from the model.
# Width: from wing to wing. Depth: from the toes to the back of the widest stripe, or of the wings.
wing_reach, back = wing_end.X + wing_radius, math.radians(wing_back)
widest = max(stripe_radius(low, high) for low, high in zip(stripes, stripes[1:]))
width = 2 * (wing_reach * math.cos(back) + 2.5 * math.sin(back))
depth = max(widest, wing_reach * math.sin(back) + 2.5 * math.cos(back)) + foot_radius - foot_y


# Volume: the egg and the head are ellipsoids cut off flat; the tufts, being round, reach on
# average four fifths of their radius out from the ring they stand on, and a twentieth is lost in
# the gaps between them; then the wings, the feet and the feelers.
def cut_ellipsoid(radius, half, low, high):
    """Between two heights measured from its middle."""
    return math.pi * radius**2 * ((high - low) - (high**3 - low**3) / (3 * half**2))


volume = (
    cut_ellipsoid(belly + 0.3, 1.1 * collar_low, -belly_z, 0)
    + cut_ellipsoid(belly + 0.3, 1.25 * collar_low, 0, collar_low - belly_z)
    + 0.95 * math.pi * (tuft_ring + 0.8 * tuft) ** 2 * WING_HEIGHT
    + cut_ellipsoid(head_radius, head_half, collar_top - head_z, head_half)
    + 2 * 5 * 7 * WING_HEIGHT / 2
    + 2 * 0.4 * math.pi * foot_radius**2 * 5
    + 2 * 4 / 3 * math.pi * feeler_tip**3
)
EXPECT = {"size": (width, depth, HEIGHT), "volume": (0.92 * volume, 1.08 * volume)}
FRONT = "-Y"  # its face


# --- model: Z is up on the printer, and the bee sits on its flat underside ---
def turned(profile):
    """A solid of revolution, of what of a sketch lies to the right of the axis."""
    return revolve(Plane.XZ * (profile & Pos(100, 0) * Rectangle(200, 400)), Axis.Z)


def between(low, high):
    """All that lies from one height to another."""
    return Pos(0, 0, low) * Box(200, 200, high - low, align=(Align.CENTER, Align.CENTER, Align.MIN))


def standing(radius, height):
    return Cylinder(radius, height, align=(Align.CENTER, Align.CENTER, Align.MIN))


def both_sides(shape):
    return shape + mirror(shape, Plane.YZ)


# The stripes: each is a ring that puffs out a little from the egg.
def stripe(low, high):
    middle = (low + high) / 2
    with BuildSketch() as profile:
        with BuildLine():
            ThreePointArc((body_radius(low), low), (body_radius(middle) + puff(low, high), middle), (body_radius(high), high))
            Polyline((body_radius(high), high), (0, high), (0, low), (body_radius(low), low))
        make_face()
    return turned(profile.sketch)


body = [stripe(low, high) for low, high in zip(stripes, stripes[1:])]

# Two round feet, all in the lowest stripe.
foot_height = min(5.4, stripes[1])
foot = standing(foot_radius, foot_height)
foot = fillet(foot.edges().group_by(Axis.Z)[-1], 0.55 * foot_height)
body[0] += both_sides(Pos(8.2, foot_y, 0) * foot)

# The collar: a ring of tufts, with the wings standing on the shoulder behind them.
collar = Pos(0, 0, collar_low) * standing(neck, collar_top - collar_low)
for turn in range(15, 360, 30):
    collar += Rot(0, 0, turn) * Pos(tuft_ring, 0, collar_low + 0.72 * tuft) * Sphere(tuft)
wing_profile = Pos(*wing_end) * Circle(wing_radius) + Polygon(
    (6, 0), (shoulder, 0), wing_end - wing_side * wing_radius, wing_end + wing_side * wing_radius, (6, WING_HEIGHT / 2), align=None
)
wing = Pos(0, 0, collar_low) * extrude(Plane.XZ * wing_profile, 2.5, both=True)
collar = (collar + both_sides(Rot(0, 0, wing_back) * wing)) & between(collar_low, collar_top)

def head_shape(inwards=0):
    """An ellipsoid. Its outline starts at the top, so that no line runs round the widest part."""
    return turned(Pos(0, head_z) * Rot(0, 0, 90) * Ellipse(head_half - inwards, head_radius - inwards))


head = head_shape() & between(collar_top, HEIGHT)

# The eyes are buttons set into the head. The smile between them lies flush with it.
eye_middle = Rot(0, 0, eye_turn) * Pos(0, -head_radius, eye_low + eye_height / 2) * Rot(90, 0, 0)
eye = eye_middle * extrude(Pos(0, 0, -1.8) * Ellipse(EYE_WIDTH / 2, eye_height / 2), 1.8 + eye_out)
eye = fillet(eye.faces().sort_by(Axis((0, 0, 0), (math.sin(math.radians(eye_turn)), -math.cos(math.radians(eye_turn)), 0)))[-1].edges(), 0.8)
eyes = both_sides(eye)
smile_line = Pos(0, eye_low + 3.6) * SlotArc(CenterArc((0, 0), 2.9, 205, 130), 1.2)
smile = (extrude(Plane.XZ * smile_line, 2 * head_radius) & head) - head_shape(1)

# The feelers are yellow as far up as the head goes, and black above it.
tip = Vector(0.42 * head_radius + 1.2, -1.5, HEIGHT - feeler_tip)
lean = Vector(0.22, -0.12, 1).normalized()
feelers = both_sides(Plane(tip - lean * 9, z_dir=lean) * standing(2.3, 9) + Pos(*tip) * Sphere(feeler_tip))
head = head + (feelers & between(collar_top, head_top)) - eyes - smile
tips = feelers & between(head_top, HEIGHT + 1)


# --- the pieces of colour ---
def piece(label, colour, *shapes):
    whole = Compound([solid for shape in shapes for solid in shape.solids()])
    whole.label, whole.color = label, Color(colour)
    return whole


part = Compound(
    children=[
        piece("head", YELLOW, head),
        piece("yellow stripes", YELLOW, *body[-2::-2]),
        piece("black stripes", BLACK, *body[-1::-2]),
        piece("collar and wings", CREAM, collar),
        piece("face", BLACK, eyes, smile),
        piece("feeler tips", BLACK, tips),
    ]
)
