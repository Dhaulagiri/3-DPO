"""Ready-made designs that a new window of the app offers, so that there is something to change and
print before an agent has been asked for anything.

Each is a folder here with its `part.py`, an ordinary design, and `picture.png`, which is drawn from
it: after changing one, run `uv run python -m threedpo.starters.draw`. `tests/test_starters.py`
builds each at the ends of its parameters' ranges and checks that its picture is current.
"""

import base64
from pathlib import Path

FOLDER = Path(__file__).parent
# In the order they are offered, by folder, with the name the user sees.
NAMES = {
    "tray": "Small-parts tray",
    "hook": "Wall hook",
    "clip": "Cable clip",
    "tag": "Name tag",
    "box": "Box with a lid",
}


def script(starter: str) -> Path:
    return FOLDER / starter / "part.py"


def picture(starter: str) -> Path:
    return FOLDER / starter / "picture.png"


def as_json() -> list[dict]:
    """The starters as the app gets them with its templates. A picture is a PNG file in base64."""
    return [
        {"id": starter, "name": name, "code": script(starter).read_text(), "picture": base64.b64encode(picture(starter).read_bytes()).decode()}
        for starter, name in NAMES.items()
    ]
