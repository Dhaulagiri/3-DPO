"""Print quality: Draft, Standard, Fine or Strong, and what each is sliced with.

Standard is the process that printer.toml names, as it is. The others are one of Bambu Studio's own
presets, chosen by its layer height, with the walls and the infill set on top. What suits a printer
hangs on its nozzle, and not every printer has a preset for every choice.
"""

from dataclasses import dataclass

from .config import Config
from .presets import PresetError, PresetLibrary

USUAL_LAYER_MM = 0.2


@dataclass(frozen=True)
class Level:
    layer: float  # mm
    walls: int
    infill: int  # percent


# By nozzle. Walls are about as thick with each of them: a wide line needs fewer.
LEVELS = {
    "0.2": {"draft": Level(0.12, 4, 10), "fine": Level(0.08, 4, 15), "strong": Level(0.10, 8, 30)},
    "0.4": {"draft": Level(0.24, 2, 10), "fine": Level(0.12, 2, 15), "strong": Level(0.20, 5, 30)},
    "0.6": {"draft": Level(0.36, 2, 10), "fine": Level(0.18, 2, 15), "strong": Level(0.30, 4, 30)},
    "0.8": {"draft": Level(0.48, 2, 10), "fine": Level(0.24, 2, 15), "strong": Level(0.40, 3, 30)},
}
# Which of a printer's presets with the same layer height is meant, by what Bambu Studio calls it.
CALLED = {
    "draft": ("Draft", "Standard"),
    "fine": ("High Quality", "Fine"),
    "strong": ("Strength", "Balanced Strength", "Standard"),
}


# What a printer without a choice has no preset with. There are no sizes in it: the app would write them in inches.
MISSING = {"draft": "thicker layers", "fine": "thinner layers", "strong": "layers that suit it"}


@dataclass(frozen=True)
class Offer:
    """One choice of print quality, for one printer."""

    name: str
    process: str = ""  # the preset's full name
    layer: float = 0.0  # mm
    walls: int = 0
    infill: int = 0  # percent
    problem: str = ""  # why it cannot be chosen, and then the rest says nothing


def offers(library: PresetLibrary, config: Config) -> list[Offer]:
    """Every choice for the printer, Draft first, with why for one it does not have."""
    return [_offer(library, config, name) for name in ("draft", "standard", "fine", "strong")]


def process_of(library: PresetLibrary, config: Config) -> tuple[str, dict]:
    """The name of the process that the design's print quality is sliced with, and its settings."""
    if config.quality == "standard":
        name = library.resolve("process", config.process, config.machine_preset)
        return name, library.flatten("process", name)
    name = _preset(library, config, config.quality)
    level, settings = LEVELS[config.nozzle][config.quality], library.flatten("process", name)
    settings["wall_loops"], settings["sparse_infill_density"] = str(level.walls), f"{level.infill}%"
    return name, settings


def layer_height(library: PresetLibrary, config: Config) -> float:
    """How high a layer of the design is, in mm. A process that cannot be found is for the slice to
    complain about, so the usual height stands in for it."""
    try:
        return float(process_of(library, config)[1].get("layer_height", USUAL_LAYER_MM))
    except PresetError:
        return USUAL_LAYER_MM


def _offer(library: PresetLibrary, config: Config, quality: str) -> Offer:
    try:
        name, settings = process_of(library, config.with_quality(quality))
    except PresetError as problem:
        return Offer(quality, problem=str(problem))
    return Offer(
        quality, name, float(settings.get("layer_height", USUAL_LAYER_MM)), int(settings.get("wall_loops", 2)),
        round(float(str(settings.get("sparse_infill_density", "15%")).rstrip("%"))),
    )


def _preset(library: PresetLibrary, config: Config, quality: str) -> str:
    machine, level = config.machine_preset, LEVELS.get(config.nozzle, {}).get(quality)
    height = f"{level.layer:.2f}mm " if level else None
    found = {name.split(" @")[0].removeprefix(height): name for name in library.compatible("process", machine) if name.startswith(height)} if height else {}
    if not found:
        raise PresetError(f"{quality.capitalize()} is not available for the {machine}: Bambu Studio has no preset with {MISSING[quality]} for it.")
    return found[next((called for called in CALLED[quality] if called in found), min(found))]
