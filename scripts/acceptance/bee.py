"""bee: a small part in two colours, 1.18 in tall, whose stripes are bands right across.

What the stand-in agent "designs" when one starter example in several colours is rehearsed
(scripts/acceptance.sh --rehearse --example bee). A stand-in for the bee, and no attempt at one.
"""

from build123d import *

# --- parameters (mm) ---
DIAMETER = 24  # 16..60
HEIGHT = 30  # 20..80
STRIPES = 2  # count, 1..4

bottom = (Align.CENTER, Align.CENTER, Align.MIN)
band = HEIGHT / (2 * STRIPES + 1)

EXPECT = {
    "size": (DIAMETER, DIAMETER, HEIGHT),
    "volume": (0.75 * DIAMETER**2 * HEIGHT, 0.82 * DIAMETER**2 * HEIGHT),
}

# --- model: Z is up on the printer, and the underside is flat ---
bands = [Pos(0, 0, i * band) * Cylinder(DIAMETER / 2, band, align=bottom) for i in range(2 * STRIPES + 1)]
body, stripes = Compound(bands[::2]), Compound(bands[1::2])
body.label, body.color = "body", Color("#F7C81E")
stripes.label, stripes.color = "stripes", Color("#1A1A1A")

part = Compound(children=[body, stripes])
