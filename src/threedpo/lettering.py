"""Letters for a design to raise or cut, in a font that comes with the toolkit, so that a design's
words look the same on every Mac:

    from threedpo import lettering

    letters = lettering.line(TEXT, height=LETTER_HEIGHT)
    with BuildPart() as model:
        with BuildSketch():
            insert(letters.faces())
        extrude(amount=RAISE)

The text is only ever drawn. What the font has no letter for is refused with a sentence that says
so, because the kernel would draw an empty box in its place.
"""

from functools import lru_cache
from pathlib import Path

import matplotlib
from build123d import Pos, Sketch, Text
from matplotlib.ft2font import FT2Font

FONT = Path(matplotlib.get_data_path()) / "fonts" / "ttf" / "DejaVuSans-Bold.ttf"
LONGEST = 60  # letters: a longer line fits on no printer, and takes seconds to draw


def line(text: str, height: float) -> Sketch:
    """One line of text, centered on the origin, with capital letters `height` mm tall.

    The size of the whole line is `line(...).bounding_box().size`, and `.area` is in mm2.
    """
    text = " ".join(str(text).split())
    if not text:
        raise ValueError("The text is empty. Type at least one letter.")
    if len(text) > LONGEST:
        raise ValueError(f"The text has {len(text)} letters. Use {LONGEST} or fewer.")
    known = _letters()
    if missing := "".join(dict.fromkeys(letter for letter in text if ord(letter) not in known)):
        raise ValueError(f"There are no letters for “{missing}”. Use letters, digits and ordinary signs.")
    drawn = Text(text, font_size=height / _capital_height(), font_path=FONT)
    if not drawn.faces():
        raise ValueError("The text has nothing to draw. Type at least one letter.")
    return Pos(-drawn.bounding_box().center()) * drawn


@lru_cache
def _letters() -> frozenset[int]:
    return frozenset(FT2Font(str(FONT)).get_charmap())


@lru_cache
def _capital_height() -> float:
    """Of the font at size 1."""
    return Text("H", font_size=100, font_path=FONT).bounding_box().size.Y / 100
