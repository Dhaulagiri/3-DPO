"""A deliberately dense CAD part for stress tests: a filleted plate with a grid of
countersunk holes and filleted round bosses. Hundreds of faces, many curved."""

from build123d import *

N = 10
PITCH = 12
SIZE = N * PITCH + 8

with BuildPart() as model:
    Box(SIZE, SIZE, 6)
    fillet(model.edges().filter_by(Axis.Z), 6)
    top = model.faces().sort_by(Axis.Z)[-1]
    with BuildSketch(top):
        with GridLocations(PITCH, PITCH, N, N):
            Circle(3.2)
    extrude(amount=5)
    fillet(model.edges().group_by(Axis.Z)[-1], 1.2)
    with Locations(model.faces().sort_by(Axis.Z)[-1]):
        with GridLocations(PITCH, PITCH, N, N):
            CounterSinkHole(1.4, 2.4, depth=20)
    with Locations((0, 0, -3)):
        with GridLocations(PITCH, PITCH, N - 1, N - 1):
            Cylinder(3, 2, mode=Mode.SUBTRACT)

part = model.part
