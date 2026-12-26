import os
import re
import tomllib
from dataclasses import dataclass, field, replace
from pathlib import Path

CONFIG_NAME = "printer.toml"
STATE_NAME = ".3dpo"
# The app sets this. An agent can write printer.toml, so the program that the app starts must not be
# one that printer.toml names.
BAMBU_STUDIO_VARIABLE = "THREEDPO_BAMBU_STUDIO"
# `supports` under `[defaults]`. Left out, it is the first.
SUPPORTS = ("none", "tree", "normal")
# `quality` under `[defaults]`: see `quality.py`. Left out, it is `standard`.
QUALITIES = ("standard", "draft", "fine", "strong")
# `ams_slots` under `[printer]`, left out: how many filaments one AMS holds. 0 is a printer without one.
AMS_SLOTS = 4


class ConfigError(Exception):
    pass


@dataclass(frozen=True)
class BodyChoice:
    """What `[bodies]` says about one body of a design in several colours. None is the usual."""

    colour: str | None = None  # "#RRGGBB"
    filament: str | None = None


@dataclass(frozen=True)
class Config:
    root: Path
    model: str
    nozzle: str
    plate: str
    process: str
    filament: str
    bambu_studio: Path
    bambu_connect: Path
    supports: str = SUPPORTS[0]
    quality: str = QUALITIES[0]
    ams_slots: int = AMS_SLOTS
    bodies: dict[str, BodyChoice] = field(default_factory=dict)
    colour: str | None = None  # "#RRGGBB" under [defaults], for a design in one filament

    def with_quality(self, quality: str) -> "Config":
        return replace(self, quality=quality)

    @property
    def machine_preset(self) -> str:
        return f"{self.model} {self.nozzle} nozzle"

    @property
    def slicer_binary(self) -> Path:
        return self.bambu_studio / "Contents/MacOS/BambuStudio"

    @property
    def profiles_dir(self) -> Path:
        return self.bambu_studio / "Contents/Resources/profiles/BBL"

    @property
    def state_dir(self) -> Path:
        return self.root / STATE_NAME

    @property
    def designs_dir(self) -> Path:
        return self.root / "designs"


def find_root(start: Path) -> Path:
    for folder in (start, *start.parents):
        if os.path.isfile(folder / CONFIG_NAME):  # False, not an error, for a folder the sandbox hides
            return folder
    raise ConfigError(f"No {CONFIG_NAME} found in {start} or any parent folder.")


def load_config(start: Path | None = None) -> Config:
    root = find_root((start or Path.cwd()).resolve())
    data = tomllib.loads((root / CONFIG_NAME).read_text())
    supports = data.get("defaults", {}).get("supports", SUPPORTS[0])
    if supports not in SUPPORTS:
        raise ConfigError(f"{CONFIG_NAME} has supports = {supports!r}. It can be {', '.join(SUPPORTS)}.")
    quality = data.get("defaults", {}).get("quality", QUALITIES[0])
    if quality not in QUALITIES:
        raise ConfigError(f"{CONFIG_NAME} has quality = {quality!r}. It can be {', '.join(QUALITIES)}.")
    colour = data.get("defaults", {}).get("colour")
    if colour is not None and not (isinstance(colour, str) and re.fullmatch(r"#[0-9A-Fa-f]{6}", colour)):
        raise ConfigError(f"{CONFIG_NAME} has colour = {colour!r} under [defaults]. A color is written as #RRGGBB.")
    slots = data.get("printer", {}).get("ams_slots", AMS_SLOTS)
    if type(slots) is not int or slots < 0:
        raise ConfigError(f"{CONFIG_NAME} has ams_slots = {slots!r}. It is how many filaments the printer can change between, and 0 if it has no AMS.")
    try:
        return Config(
            root=root,
            model=data["printer"]["model"],
            nozzle=str(data["printer"]["nozzle"]),
            plate=data["printer"]["plate"],
            process=data["defaults"]["process"],
            filament=data["defaults"]["filament"],
            bambu_studio=Path(os.environ.get(BAMBU_STUDIO_VARIABLE) or data["apps"]["bambu_studio"]),
            bambu_connect=Path(data["apps"]["bambu_connect"]),
            supports=supports,
            quality=quality,
            ams_slots=slots,
            bodies=_bodies(data.get("bodies", {})),
            colour=colour.upper() if colour else None,
        )
    except KeyError as missing:
        raise ConfigError(f"{CONFIG_NAME} is missing the key {missing}.") from None


def _bodies(table) -> dict[str, BodyChoice]:
    choices = {}
    for label, choice in table.items() if isinstance(table, dict) else [("", table)]:
        if not isinstance(choice, dict) or not set(choice) <= {"colour", "filament"} or not all(isinstance(v, str) for v in choice.values()):
            raise ConfigError(f'{CONFIG_NAME} has {choice!r} under [bodies]. A body is written as eyes = {{ colour = "#1A1A1A", filament = "Bambu PLA Basic" }}.')
        colour = choice.get("colour")
        if colour is not None and not re.fullmatch(r"#[0-9A-Fa-f]{6}", colour):
            raise ConfigError(f"{CONFIG_NAME} has the color {colour!r} for {label!r}. A color is written as #RRGGBB.")
        choices[label] = BodyChoice(colour.upper() if colour else None, choice.get("filament"))
    return choices


def matplotlib_cache(start: Path | None = None) -> Path | None:
    """Where matplotlib should keep its font cache when it cannot use the home folder, else None.

    Inside an agent's sandbox the home folder cannot be written. matplotlib then builds its font
    cache in a temporary folder on every run, which takes about ten seconds. A folder inside the
    project can be written there, so the cache is built once.
    """
    usual = Path.home() / ".matplotlib"
    if os.access(usual if usual.exists() else usual.parent, os.W_OK):
        return None
    try:
        return find_root((start or Path.cwd()).resolve()) / STATE_NAME / "matplotlib"
    except ConfigError:
        return None


def too_many_filaments(count: int, ams_slots: int) -> str:
    """What is wrong if a printer with `ams_slots` AMS slots (0 for none) cannot change between
    `count` filaments, or "". Every slice is checked with this, whatever it slices."""
    if count > 1 >= ams_slots:
        return f"{count} filaments, and the printer has no AMS to change between them; use one color"
    if count > ams_slots > 0:
        return f"{count} filaments, and the printer can change between {ams_slots}; use fewer colors"
    return ""
