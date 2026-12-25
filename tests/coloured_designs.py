"""Designs in several colours for the tests, written the way an agent is told to write them."""

DOT = '''"""dot: a block with a dot let into its top."""

from build123d import *

# --- parameters (mm) ---
LENGTH = 40  # 20..80
WIDTH = 20  # 10..60
HEIGHT = 5  # 2..20
DOT_DIAMETER = 10  # 2..15
DOT_DEPTH = 0.8  # 0.4..2

EXPECT = {
    "size": (LENGTH, WIDTH, HEIGHT),
    "volume": (0.98 * LENGTH * WIDTH * HEIGHT, 1.02 * LENGTH * WIDTH * HEIGHT),
}

dot = Pos(0, 0, HEIGHT - DOT_DEPTH / 2) * Cylinder(DOT_DIAMETER / 2, DOT_DEPTH)
block = Pos(0, 0, HEIGHT / 2) * Box(LENGTH, WIDTH, HEIGHT) - dot
block.label, block.color = "block", Color("white")
dot.label, dot.color = "dot", Color("#E4572E")

part = Compound(label="dot block", children=[block, dot])
'''

NAME_TAG = '''"""name-tag: a tag with a name and a rim let into its top."""

from build123d import *

# --- parameters (mm) ---
LENGTH = 60  # 40..120
WIDTH = 24  # 16..60
THICKNESS = 3  # 2..6
INLAY_DEPTH = 0.6  # 0.4..1.2
RIM = 2  # 1.2..4
TEXT_SIZE = 12  # 8..20

EXPECT = {
    "size": (LENGTH, WIDTH, THICKNESS),
    "volume": (0.95 * LENGTH * WIDTH * THICKNESS, 1.02 * LENGTH * WIDTH * THICKNESS),
}

top = Plane.XY.offset(THICKNESS)
name = extrude(top * Text("ADA", TEXT_SIZE, font="Arial", font_style=FontStyle.BOLD), -INLAY_DEPTH)
rim = extrude(top * (Rectangle(LENGTH - 2, WIDTH - 2) - Rectangle(LENGTH - 2 - 2 * RIM, WIDTH - 2 - 2 * RIM)), -INLAY_DEPTH)
tag = Pos(0, 0, THICKNESS / 2) * Box(LENGTH, WIDTH, THICKNESS) - name - rim
tag.label, tag.color = "tag", Color("#F7F3E8")
name.label, name.color = "name", Color("#1A1A1A")
rim.label, rim.color = "rim", Color("orange")

part = Compound(children=[tag, name, rim])
'''
