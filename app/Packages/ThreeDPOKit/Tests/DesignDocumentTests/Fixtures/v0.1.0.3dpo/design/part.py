"""cable-clip, rewritten as a single extruded profile."""
from build123d import *
EXPECT = {"size": (34, 18, 14), "volume": (2200, 3000)}
LENGTH = 34
WIDTH = 18
CABLE_DIAMETER = 7.5
with BuildPart() as model:
    with BuildSketch(Plane.XZ):
        Rectangle(LENGTH, 3)
    extrude(amount=WIDTH)
part = model.part