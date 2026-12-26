"""What the colours of a design will cost to print, worked out from its bodies before it is sliced.

The printer has one nozzle. Within a layer it prints with each filament in turn, starting with the one
that is in the nozzle, so a layer in n filaments takes n - 1 changes, or n if the last layer ended with
a filament this one does not use. Each change flushes the nozzle and builds the prime tower. Bambu
Studio cuts a part halfway up each layer, and so does this.
"""

import json
import math
from dataclasses import asdict, dataclass, field
from pathlib import Path

from .checks import Check

# Fitted to six slices for the P2S, with 4 to 174 changes. Purging into the infill, which came later, took
# at most 2.5% off the filament they purge and 0.5% off the time, so these stand. Each change takes its own time and filament,
# and the prime tower beside the part has to be built up to the last of them, however few there are.
MINUTES, GRAMS = 1.5, 0.43  # for each change
TOWER_MINUTES, TOWER_GRAMS = 1.7, 1  # for the tower's first layers
TOWER_MINUTES_PER_MM, TOWER_GRAMS_PER_MM = 1 / 6, 0.1  # and for its height
MANY = 20  # changes: half an hour and 10 g, where a flat inlay or two takes fewer than ten


@dataclass
class Piece:
    """The bodies of one name."""

    label: str
    layers: int  # it is in
    low: float  # mm above the bed
    high: float
    changes: int  # that would not be needed if it were in the main colour


@dataclass
class ColourCost:
    changes: int
    minutes: float
    grams: float  # purged
    main: str  # the label of the body whose filament is in the most layers
    bodies: list[Piece] = field(default_factory=list)  # one for each label, in the design's order
    shared: dict | None = None  # {"labels", "changes"}: pieces of one filament that only cost less together

    def as_json(self) -> dict:
        return asdict(self)


def colour_cost(bodies: list, listed: list[dict], layer: float, sliced: Path | None = None) -> ColourCost | None:
    """`bodies` and `listed` are what `bodies_of` and `assign` return. `sliced` is the folder with the
    design's last slice, if it has one, whose own figures for a change are then used."""
    if not bodies:
        return None
    boxes = [[_box(solid) for solid in body.solids] for body in bodies]
    bed = min(box[0][2] for ours in boxes for box in ours)
    spans = []  # label, slot, first layer, layer after the last, volume of the box around it
    heights: dict[str, tuple[float, float]] = {}
    for body, entry, ours in zip(bodies, listed, boxes, strict=True):
        for box_low, box_high in ours:
            low, high = box_low[2] - bed, box_high[2] - bed
            volume = math.prod(h - l for l, h in zip(box_low, box_high))
            spans.append((body.label, entry["slot"], _layer(low, layer), _layer(high, layer), volume))
            known = heights.get(body.label, (low, high))
            heights[body.label] = min(known[0], low), max(known[1], high)

    # The main colour is the one in the most layers, and of two in as many the one of the bigger body.
    in_layers = {slot: _count(spans, lambda s, slot=slot: s[1] == slot) for _, slot, *_ in spans}
    biggest = max(spans, key=lambda span: (in_layers[span[1]], span[4]))
    main = biggest[1]

    def without(gone) -> int:
        less = changes_in(_layers([(label, main if gone(label, slot) else slot, *rest) for label, slot, *rest in spans]))
        return max(total - less, 0)  # with another piece above it, the main colour can also take more changes

    layers = _layers(spans)
    total = changes_in(layers)
    pieces = [
        Piece(label, _count(spans, lambda s, label=label: s[0] == label), round(low, 2), round(high, 2), without(lambda name, _, label=label: name == label))
        for label, (low, high) in heights.items()
    ]
    minutes, grams = _price(total, _last_change(layers) * layer, sliced)
    return ColourCost(total, round(minutes, 1), round(grams, 1), biggest[0], pieces, _shared(pieces, spans, main, without))


def _box(solid) -> tuple[tuple[float, ...], tuple[float, ...]]:
    """The lowest and highest corner of a build123d solid or a manifold3d mesh."""
    box = solid.bounding_box()
    if isinstance(box, tuple):
        return box[:3], box[3:]
    return tuple(box.min), tuple(box.max)


def _layer(height: float, layer: float) -> int:
    """The first layer whose middle is at or above a height."""
    return max(math.ceil(height / layer - 0.5 - 1e-4), 0)


def _layers(spans) -> list[frozenset]:
    """The slots in each layer, from the bed up."""
    found = [set() for _ in range(max(span[3] for span in spans))]
    for _, slot, first, end, _ in spans:
        for number in range(first, end):
            found[number].add(slot)
    return [frozenset(slots) for slots in found if slots]


def _last_change(layers: list[frozenset]) -> int:
    """How many layers there are up to the last that has a change in it or before it."""
    return max((number + 1 for number, slots in enumerate(layers) if len(slots) > 1 or (number and slots != layers[number - 1])), default=0)


def _count(spans, wanted) -> int:
    return len({number for span in spans if wanted(span) for number in range(span[2], span[3])})


def changes_in(layers: list[frozenset]) -> int:
    """The fewest changes of filament that print these layers, given the slots in each. Bambu Studio
    looks ahead for the order as well."""
    best: dict[int, int] = {}  # the slot in the nozzle: the changes so far
    for slots in layers:
        if not best:
            best = {slot: len(slots) - 1 for slot in slots}
            continue
        after = {}
        for last in slots:
            ways = [
                so_far + len(slots) - (loaded in slots)
                for loaded, so_far in best.items()
                if len(slots) == 1 or loaded != last  # it prints with what is loaded first
            ]
            if ways:
                after[last] = min(ways)
        best = after
    return min(best.values(), default=0)


def _shared(pieces: list[Piece], spans, main: int, without) -> dict | None:
    """The filament whose pieces cost much more together than any one of them does, because they are
    in the same layers and one of them going would leave the others there."""
    found = None
    for slot in dict.fromkeys(span[1] for span in spans if span[1] != main):
        labels = list(dict.fromkeys(span[0] for span in spans if span[1] == slot))
        together = without(lambda _, used, slot=slot: used == slot)
        if len(labels) > 1 and together > 1.5 * max(piece.changes for piece in pieces) and together > (found or {"changes": 0})["changes"]:
            found = {"labels": labels, "changes": together}
    return found


def _price(changes: int, height: float, sliced: Path | None) -> tuple[float, float]:
    """The minutes and grams of so many changes, the last of them `height` above the bed: at what one
    took in the design's last slice, if that had about as many."""
    if not changes:
        return 0, 0
    usual = changes * MINUTES + TOWER_MINUTES + height * TOWER_MINUTES_PER_MM, changes * GRAMS + TOWER_GRAMS + height * TOWER_GRAMS_PER_MM
    try:
        last = json.loads((sliced / "slice.json").read_text()) if sliced else {}
        there, seconds, grams = last["filament_changes"], last["change_seconds"], last["wasted_grams"]
    except (OSError, ValueError, KeyError):
        return usual
    if not there or not seconds or not there / 2 <= changes <= there * 2:
        return usual
    return changes * seconds / 60 / there, changes * grams / there


# ---------------------------------------------------------------- the check


def check_cost(cost: ColourCost) -> Check:
    name = "colour changes"
    if not cost.changes:
        return Check(name, "ok", "one filament from the bed to the top, so no changes")
    figures = f"about {changes_text(cost.changes)}, {_time(cost.minutes)} and {_grams(cost.grams)} g of purged filament (an estimate until it is sliced)"
    if cost.changes <= MANY:
        return Check(name, "ok", figures)
    return Check(name, "warn", f"{figures}; {_blame(cost)}. {ADVICE}")


def _blame(cost: ColourCost) -> str:
    if cost.shared:
        labels = [f"“{label}”" for label in cost.shared["labels"]]
        return f"{', '.join(labels[:-1])} and {labels[-1]} together account for about {cost.shared['changes']} of them"
    worst = max(cost.bodies, key=lambda piece: piece.changes)
    return (
        f"“{worst.label}” accounts for about {worst.changes} of them, because it is in {worst.layers} layers,"
        f" at {worst.low:g}..{worst.high:g} mm above the bed"
    )


ADVICE = (
    "Every layer in two colors takes a change, however small the spot of color. Put the color in fewer layers:"
    " let it into a flat top, make it a band right across the part, move it to layers that have that color already,"
    " or print the piece in the main color"
)


def changes_text(number: int) -> str:
    return "1 change of filament" if number == 1 else f"{number} changes of filament"


def _grams(grams: float) -> str:
    return f"{grams:.0f}" if grams >= 10 else f"{grams:g}"


def _time(minutes: float) -> str:
    whole = max(round(minutes), 1)
    return f"{whole} min" if whole < 60 else f"{whole // 60} h {whole % 60} min"

