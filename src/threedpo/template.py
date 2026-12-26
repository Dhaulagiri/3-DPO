import json
import sys
from pathlib import Path

from . import starters

PART_TEMPLATE = '''"""{name}: describe what the part is for and how it is used."""

from build123d import *

# --- parameters (mm) ---
LENGTH = 40  # 10..200
WIDTH = 20  # 10..200
HEIGHT = 10  # 2..100

# What the finished part must measure, written from the requirements before modelling, as
# expressions over the parameters. volume is a hand estimate in mm3, with a margin.
volume = LENGTH * WIDTH * HEIGHT
EXPECT = {{
    "size": (LENGTH, WIDTH, HEIGHT),
    "volume": (0.95 * volume, 1.05 * volume),
}}

# --- model: Z is up on the printer, and the underside should be flat ---
with BuildPart() as model:
    Box(LENGTH, WIDTH, HEIGHT)

part = model.part
'''

# How the agent talks to the user about sizes. The app shows imperial units unless the user
# chooses metric; the code, EXPECT and the tools stay in millimetres either way.
UNITS = {
    "imperial": {"units": "inches", "example": 'write "3.94 in", not "100 mm"', "other_units": "millimetres", "both": '"3.94 in (100 mm)"'},
    "metric": {"units": "millimetres", "example": 'write "100 mm", not "3.94 in"', "other_units": "inches", "both": '"100 mm (3.94 in)"'},
}


def app_instructions(name: str, units: str = "imperial") -> str:
    """The AGENTS.md the app puts in a design's working folder, where the agent builds through the app's tools.

    `units` is what the user reads sizes in: "imperial" or "metric".
    """
    text = (Path(__file__).parent / "templates" / "AGENTS.md").read_text()
    for key, value in {"name": name, **UNITS[units]}.items():
        text = text.replace("{" + key + "}", value)
    return text


def color_guide() -> str:
    """The COLOR-GUIDE.md the app puts beside it. The instructions say when to read it."""
    return (Path(__file__).parent / "templates" / "COLOR-GUIDE.md").read_text()


def picture_guide() -> str:
    """The PICTURE-GUIDE.md the app puts beside it, for a message that attaches a picture."""
    return (Path(__file__).parent / "templates" / "PICTURE-GUIDE.md").read_text()


def sculpt_guide() -> str:
    """The SCULPT-GUIDE.md the app puts beside it, for animals, figures and other organic shapes."""
    return (Path(__file__).parent / "templates" / "SCULPT-GUIDE.md").read_text()


def fit_guide() -> str:
    """The FIT-GUIDE.md the app puts beside it, for a small print that tries a fit before the design is printed."""
    return (Path(__file__).parent / "templates" / "FIT-GUIDE.md").read_text()


def guides() -> dict[str, str]:
    """Each guide the app puts in the working folder, by its file name."""
    return {"COLOR-GUIDE.md": color_guide(), "FIT-GUIDE.md": fit_guide(), "PICTURE-GUIDE.md": picture_guide(), "SCULPT-GUIDE.md": sculpt_guide()}


def app_templates(name: str) -> dict:
    """What the app needs to set up a design's working folder, and the ready-made designs it offers.

    `printer` is this repository's printer.toml, which describes the user's printer until the app
    has settings of its own. It is None when the toolkit is not running from its repository.
    """
    printer = Path(__file__).resolve().parents[2] / "printer.toml"
    return {
        "part": PART_TEMPLATE.format(name=name),
        "instructions": {units: app_instructions(name, units) for units in UNITS},
        "guides": guides(),
        "starters": starters.as_json(),
        "printer": printer.read_text() if printer.is_file() else None,
    }


if __name__ == "__main__":
    # The app runs `python -I -m threedpo.template <name>` once and reads one JSON object.
    json.dump(app_templates(sys.argv[1] if len(sys.argv) > 1 else "part"), sys.stdout)
