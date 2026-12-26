"""A box with a lid that has to fit it, and its fit test piece, as an agent writes them."""

from pathlib import Path

BOX = '''"""box: a small box with a lid that presses in."""

from build123d import *

# --- parameters (mm) ---
LENGTH = 70  # 15..200
WIDTH = 50  # 15..200
HEIGHT = 30  # 6..100
WALL = 2  # 1.2..4
LID_THICKNESS = 2  # 1.2..4
LID_DEPTH = 4  # 2..10
LID_CLEARANCE = 0.2  # 0..0.6

EXPECT = {"size": (2 * LENGTH + 10, WIDTH, HEIGHT), "solids": 2}

with BuildPart() as box:
    Box(LENGTH, WIDTH, HEIGHT, align=(Align.CENTER, Align.CENTER, Align.MIN))
    with Locations((0, 0, WALL)):
        Box(LENGTH - 2 * WALL, WIDTH - 2 * WALL, HEIGHT, align=(Align.CENTER, Align.CENTER, Align.MIN), mode=Mode.SUBTRACT)

plug = 2 * (WALL + LID_CLEARANCE)
with BuildPart() as lid:
    Box(LENGTH, WIDTH, LID_THICKNESS, align=(Align.CENTER, Align.CENTER, Align.MIN))
    Box(LENGTH - plug, WIDTH - plug, LID_THICKNESS + LID_DEPTH, align=(Align.CENTER, Align.CENTER, Align.MIN))

part = Compound([box.part.solid(), Pos(LENGTH + 10, 0, 0) * lid.part.solid()])
'''

FIT_TEST = '''"""The fit of the lid in the box, on a box small enough to print quickly."""

from build123d import *
from threedpo import fittest

CLEARANCE = "LID_CLEARANCE"
HOW = "Press the loose box onto each lid."

SMALL = {"LENGTH": 16, "WIDTH": 16, "HEIGHT": 6}


def piece(clearance):
    return fittest.design(**SMALL, LID_CLEARANCE=clearance).lid.part


def mate():
    return fittest.design(**SMALL).box.part
'''


def write(project: Path, name: str = "box") -> Path:
    """The two of them in a project's `designs`. Returns the design's script."""
    folder = project / "designs" / name
    folder.mkdir()
    (folder / "part.py").write_text(BOX)
    (folder / "fit_test.py").write_text(FIT_TEST)
    return folder / "part.py"
