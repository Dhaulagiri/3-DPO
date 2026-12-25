"""Which side of a part is its front. A design says so with `FRONT = "-Y"`, and most do not.

docs/worker-protocol.md, "The front", says what follows from it.
"""

import math
from dataclasses import dataclass

from .checks import DesignError

# The upright sides in turn: each is on the right of someone who faces the one before.
ROUND = ("-Y", "+X", "+Y", "-X")
USUAL = "-Y"  # the front of a part whose design does not say
# Where a part with a front is first seen from: to the right of it, and above the bed.
ASIDE_DEG = 20
ABOVE_DEG = 20


def front_of(namespace: dict) -> str | None:
    """The front a design marks, from the names its code leaves, or None if it marks none."""
    if "FRONT" not in namespace:
        return None
    front = namespace["FRONT"]
    if not isinstance(front, str) or front not in ROUND:
        raise DesignError(f'FRONT is {front!r}. It must be the side the front of the part faces: "+X", "-X", "+Y" or "-Y". Leave the line out if the part has no front.')
    return front


def side_names(front: str | None) -> dict[str, str]:
    """What each side is called when this one is the front."""
    first = ROUND.index(front or USUAL)
    return {ROUND[(first + turns) % 4]: name for turns, name in enumerate(("front", "right", "back", "left"))} | {"+Z": "top", "-Z": "bottom"}


def side_named(name: str, front: str | None) -> str:
    return next(side for side, called in side_names(front).items() if called == name)


def along(side: str) -> tuple[int, int, int]:
    """The way a side faces, as a direction."""
    return tuple((1 if side[0] == "+" else -1) * (axis == side[1]) for axis in "XYZ")


@dataclass
class SheetView:
    """One of the views of a part with millimetre axes in its picture."""

    name: str
    toward: tuple[int, int, int]  # from the part to the viewer
    right: tuple[int, int, int]
    up: tuple[int, int, int]
    across: str  # the axis along the bottom,
    upward: str  # and the one up the side
    is_mirrored: bool = False  # the axis along the bottom counts down

    @property
    def title(self) -> str:
        return f"{self.name} ({'-' if self.is_mirrored else ''}{self.across} right, {self.upward} up)"


def sheet_views(front: str | None) -> list[SheetView]:
    """From the top, which goes by the axes alone, and from the front and the right."""
    views = [SheetView("Top", (0, 0, 1), (1, 0, 0), (0, 1, 0), "X", "Y")]
    for name in ("front", "right"):
        toward = side_named(name, front)
        right = side_named("right", toward)
        views.append(SheetView(name.capitalize(), along(toward), along(right), (0, 0, 1), right[1], "Z", right[0] == "-"))
    return views


def first_seen_from(front: str) -> tuple[float, float, float]:
    """The direction from a part with this front to where it is first seen from."""
    ahead, right = along(front), along(side_named("right", front))
    aside, above = math.radians(ASIDE_DEG), math.radians(ABOVE_DEG)
    x, y = (math.cos(above) * (math.cos(aside) * a + math.sin(aside) * r) for a, r in zip(ahead[:2], right[:2]))
    return x, y, math.sin(above)
