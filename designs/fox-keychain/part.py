"""fox-keychain: a fox's face traced from a drawing, raised in orange on a cream plate with a ring hole.

`fox.outline.json` is what `3dpo trace fox-keychain designs/fox-keychain/fox.png --width 45` made of
the drawing. The model reads only that.
"""

from build123d import *

from threedpo import outlines

# --- parameters (mm) ---
WIDTH = 45  # 35..90, of the fox
MARGIN = 2.4  # 1.6..5, of plate round the fox
PLATE = 2.4  # 1.6..5, how thick the plate is
RAISED = 1.2  # 0.6..3, how far the fox stands up from it
RING_HOLE = 5  # 4..8, across
RING_WALL = 2.6  # 2..5, of plate round the hole

ORANGE, CREAM = "#F07818", "#FFF3D6"

fox = outlines.load("fox.outline.json").scaled(width=WIDTH)
tab_radius = RING_HOLE / 2 + RING_WALL
ear_top = fox.height / 2
hole_y = ear_top - 0.4  # between the ears, where the plate dips

# What the finished part must measure, written before modelling. The tab stands above the ears.
# The plate is the fox's own area, its six openings (about 270 mm2 at 45 wide), a margin round an
# edge about 3.9 widths long, and most of the tab.
plate_area = fox.area + 0.133 * WIDTH**2 + 3.9 * WIDTH * MARGIN + 60
volume = plate_area * PLATE + fox.area * RAISED
EXPECT = {
    "size": (WIDTH + 2 * MARGIN, fox.height + MARGIN + max(MARGIN, hole_y + tab_radius - ear_top), PLATE + RAISED),
    "volume": (0.9 * volume, 1.1 * volume),
}

# --- model: Z is up on the printer. One colour on the other, so the printer changes once ---
silhouette = [Face(face.outer_wire()) for face in fox.faces()]

with BuildPart() as base:
    with BuildSketch():
        insert(silhouette)
        offset(amount=MARGIN, kind=Kind.ARC)
        with Locations((0, hole_y)):
            Circle(tab_radius)
        # The tab grows out of the head, not only out of the ears beside it.
        with Locations((0, hole_y / 2)):
            Rectangle(2 * tab_radius, hole_y)
        with Locations((0, hole_y)):
            Circle(RING_HOLE / 2, mode=Mode.SUBTRACT)
    extrude(amount=PLATE)

with BuildPart() as raised:
    with BuildSketch(Plane.XY.offset(PLATE)):
        insert(fox.faces())
    extrude(amount=RAISED)

plate, face = base.part, raised.part
plate.label, plate.color = "plate", Color(CREAM)
face.label, face.color = "fox", Color(ORANGE)
part = Compound(children=[plate, face])
