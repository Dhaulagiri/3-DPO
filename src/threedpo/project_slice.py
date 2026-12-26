"""Slice a 3MF project as its designer set it up, changing only the machine.

Bambu Studio's command line can do this only with a folder of flattened presets that the app does
not ship, so its rule is followed here instead. Each preset the project was made with is swapped
for the same preset for the user's printer, and what the designer changed from the preset is laid
over it. Plates, positions, painted colours and settings of single objects stay in the project.

Objects are placed from the corner of the bed the project was made for, so on a bed of another size
they are moved to keep each plate's layout centred.

The project is untrusted, and slicer settings can hold a script to run after slicing and G-code to
send to the printer. Neither is ever taken from it.
"""

import json
import re
import shutil
import subprocess
import time
from dataclasses import asdict
from pathlib import Path

from . import headless
from .config import Config, load_config, too_many_filaments
from .design import bed_size
from .headless import TIMEOUT_SECONDS
from .modelfile import (
    MAIN_MODEL,
    MODEL_SETTINGS,
    PROJECT_SETTINGS,
    Archive,
    ModelFileError,
    copy_3mf,
    filament_colour,
    project_settings,
)
from .presets import PresetError, PresetLibrary, supports_in
from .slicer import SliceError, SliceResult, _header, _header_number, change_seconds, filament_colours, filament_usage

# Names, links between presets, and the machine's own business: never carried from the project.
NOT_SETTINGS = {
    "name", "from", "type", "version", "inherits", "instantiation", "setting_id", "filament_id", "description",
    "compatible_printers", "compatible_prints", "compatible_printers_condition", "compatible_prints_condition",
    "print_settings_id", "filament_settings_id", "printer_settings_id", "filament_self_index",
    "print_extruder_id", "print_extruder_variant", "filament_extruder_variant", "curr_bed_type",
}  # fmt: skip


class ProjectSliceError(SliceError):
    kind = "slice"


class ProjectRequestError(SliceError):
    kind = "request"


def slice_project(
    config: Config,
    project: Path,
    out_dir: Path,
    name: str,
    plate: int = 1,
    filaments: dict[int, str] | None = None,
    colours: dict[int, str] | None = None,
) -> SliceResult:
    """`filaments` says which of the user's filaments stands in for a slot of the project, and
    `colours` which colour a slot is printed in instead of the designer's. What is painted in a slot
    stays in that slot, in its new colour."""
    if not config.slicer_binary.is_file():
        raise ProjectSliceError(f"Bambu Studio not found at {config.bambu_studio}.")
    if not project.is_file():
        raise ProjectRequestError(f"There is no project at {project}.")
    with Archive(project) as archive:
        settings = project_settings(archive)
        plates = len(archive.xml(MODEL_SETTINGS).findall("plate")) if MODEL_SETTINGS in archive.names else 0
    if not settings or not plates or not isinstance(settings.get("filament_settings_id"), list):
        raise ProjectRequestError("The 3MF file is only a model: it has no print settings to slice it with.")
    if isinstance(plate, bool) or not isinstance(plate, int) or not 1 <= plate <= plates:
        raise ProjectRequestError(f"There is no plate {plate}. The project has {plates}.")
    settings = with_colours(settings, colours or {})

    presets = ProjectPresets(PresetLibrary(config.profiles_dir), config, settings)
    try:
        process, slots = presets.process(), presets.filaments(filaments or {})
    except PresetError as problem:
        raise ProjectRequestError(str(problem)) from None
    if problem := too_many_filaments(len(slots), config.ams_slots):
        raise ProjectRequestError(f"The project needs {problem}.")

    out_dir.mkdir(parents=True, exist_ok=True)
    work = out_dir / "project"  # emptied each time, so that nothing left there can be picked up
    shutil.rmtree(work, ignore_errors=True)
    work.mkdir()
    files = {"machine": presets.machine, "process": process} | {f"filament_{i}": f for i, f in enumerate(slots, 1)}
    for file, preset in files.items():
        (work / f"{file}.json").write_text(json.dumps(preset, indent=1))
    model = work / "model.3mf"
    bed = bed_size(presets.machine)
    designed_for = bed_size(settings | {"printable_height": 0}) if "printable_area" in settings else bed
    _write_for_printer(project, model, settings, designed_for, bed)
    added, undrawn = _add_pictures(model, plate, settings, designed_for, bed)

    output, result_file, gcode = out_dir / f"{name}.gcode.3mf", out_dir / "result.json", out_dir / f"plate_{plate}.gcode"
    for stale in (output, result_file, gcode):
        stale.unlink(missing_ok=True)
    headless.start_log(out_dir)
    if undrawn:
        headless.note(out_dir, f"Bambu Studio's icon may show in the Dock, because it has to draw the pictures: {undrawn}")
    arguments = [
        "--load-settings", f"{work / 'machine.json'};{work / 'process.json'}",
        "--load-filaments", ";".join(str(work / f"filament_{i}.json") for i in range(1, len(slots) + 1)),
        "--arrange", "0",
        "--orient", "0",
        *(filament_colours([preset["filament_colour"][0] for preset in slots]) if len({preset["name"] for preset in slots}) == 1 else []),
        "--slice", str(plate),
        "--outputdir", str(out_dir),
        "--export-3mf", output.name,
        str(model),
    ]  # fmt: skip
    _run(config, out_dir, *arguments)
    result = headless.result_of(out_dir) or {}
    if added and result.get("return_code", -1) in headless.UNREAD:
        why = result.get("error_string", "no result")
        headless.note(out_dir, f"With pictures added the project failed ({why}). It is sliced without, so Bambu Studio's icon may show in the Dock.")
        _write_for_printer(project, model, settings, designed_for, bed)
        result_file.unlink(missing_ok=True)
        _run(config, out_dir, *arguments)
        result = headless.result_of(out_dir) or {}
    if "fully inside" in result.get("error_string", ""):
        raise ProjectSliceError(f"Plate {plate} is empty, or nothing on it fits on the {config.model}.")
    if result.get("return_code") != 0 or not output.is_file():
        raise ProjectSliceError(_failure(result, out_dir / "slicer.log"))
    sliced = next(p for p in result["sliced_plates"] if p["id"] == plate)
    if left_out := _off_the_bed(sliced["objects"], plate, plates, designed_for, bed):
        output.unlink()
        raise ProjectSliceError(f"Plate {plate} does not fit on the {config.model}: {', '.join(left_out)} would be left out.")
    headless.check_pictures(out_dir, model, output, plate)
    header = _header(gcode)
    names = [preset["name"] for preset in slots]
    used = filament_usage(sliced, header, names, [filament_colour(settings, i) for i in range(1, len(slots) + 1)])
    return SliceResult(
        file=output,
        seconds=sliced["total_predication"],
        grams=sum(f.grams for f in used),
        metres=sum(f.metres for f in used),
        layers=int(_header_number(header, "total layer number")),
        machine=config.machine_preset,
        process=process["name"],
        filament=", ".join(f.name for f in used),
        plate=config.plate,
        warning=sliced.get("warning_message", ""),
        supports=supports_in(process),
        filaments=used,
        filament_changes=sliced.get("filament_change_times", 0),
        wasted_grams=sum(f.wasted_grams for f in used),
        change_seconds=change_seconds(sliced),
    )


def with_colours(settings: dict, colours: dict[int, str]) -> dict:
    """The project's settings with some of its slots in other colours, `#RRGGBB`. A slot the project
    gives no colour is white, as `ProjectPresets` has it."""
    if not colours:
        return settings
    slots = len(settings["filament_settings_id"])
    for slot, colour in colours.items():
        if isinstance(slot, bool) or not isinstance(slot, int) or not 1 <= slot <= slots:
            raise ProjectRequestError(f"The project has no filament slot {slot}. It has {slots}.")
        if not isinstance(colour, str) or not re.fullmatch(r"#[0-9A-Fa-f]{6}", colour):
            raise ProjectRequestError(f"The colour of slot {slot} is written #RRGGBB, not {colour!r}.")
    listed = [filament_colour(settings, slot) or "#FFFFFF" for slot in range(1, slots + 1)]
    # Newer projects say it again for filaments of several colours, which one colour replaces.
    multi = settings.get("filament_multi_colour")
    multi = [str(c) for c in multi] if isinstance(multi, list) and len(multi) == slots else None
    for slot, colour in colours.items():
        listed[slot - 1] = colour.upper()
        if multi:
            multi[slot - 1] = colour.upper()
    return settings | {"filament_colour": listed} | ({"filament_multi_colour": multi} if multi else {})


def designers_supports(project: Path) -> str:
    """The supports a project prints with as its designer set it up, as `slice_project` reports them.
    A project that cannot be read has none: slicing it fails and says why."""
    try:
        with Archive(project) as archive:
            settings = project_settings(archive)
    except ModelFileError:
        return "none"
    return supports_in(settings or {})


def _run(config: Config, out_dir: Path, *arguments: str) -> None:
    try:
        headless.run(config, out_dir, *arguments)
    except subprocess.TimeoutExpired:
        raise ProjectSliceError(f"The slicer did not finish within {TIMEOUT_SECONDS} seconds.") from None


def _add_pictures(model: Path, plate: int, settings: dict, designed_for: tuple, bed: tuple) -> tuple[bool, str]:
    """Give the project pictures of the plate if it has none, so that the slicer has nothing to draw
    and stays out of the Dock. If that cannot be done it is sliced as it is. Returns whether any
    were added, and why not if they could not be."""
    try:
        files = headless.missing_pictures(model, plate, settings, designed_for, bed)
        if files:
            copy_3mf(model, model, files)
        return bool(files), ""
    except (headless.ShowsIcon, ModelFileError, ValueError, IndexError) as problem:
        return False, str(problem)


def _failure(result: dict, log: Path) -> str:
    message = f"Slicing failed: {result.get('error_string') or 'the slicer produced no result'} See {log}."
    if "T65535" in log.read_text(errors="replace"):
        message += " The slicer reported T65535, which usually means that it was run inside a sandbox."
    return message


# ---------------------------------------------------------------- the copy that is sliced


def _write_for_printer(project: Path, target: Path, settings: dict, designed_for: tuple, bed: tuple) -> None:
    settings, replace = without_code(settings), {}
    if designed_for[:2] != bed[:2]:
        shift = [(new - old) / 2 for old, new in zip(designed_for[:2], bed)]
        with Archive(project) as archive:
            replace[MAIN_MODEL] = _move_items(archive.read(MAIN_MODEL).decode("utf-8"), shift).encode()
        for axis, key in enumerate(("wipe_tower_x", "wipe_tower_y")):
            if isinstance(settings.get(key), list):  # one for each plate, from that plate's corner
                settings[key] = [str(min(max(float(v) + shift[axis], 15), bed[axis] - 50)) for v in settings[key]]
    copy_3mf(project, target, replace | {PROJECT_SETTINGS: json.dumps(settings).encode()})


def _move_items(model: str, shift: list[float]) -> str:
    """Edited as text, because rewriting the XML would rename prefixes that 3MF refers to by name."""
    before, build, rest = model.partition("<build")

    def move(found: re.Match) -> str:
        tag = found.group(0)
        placed = re.search(r"""\stransform\s*=\s*["']([^"']*)["']""", tag)
        numbers = (placed.group(1) if placed else "1 0 0 0 1 0 0 0 1 0 0 0").split()
        numbers[9:11] = [f"{float(v) + by:.6f}" for v, by in zip(numbers[9:11], shift)]
        bare = tag.replace(placed.group(0), "") if placed else tag
        return bare.replace("<item", f'<item transform="{" ".join(numbers)}"', 1)

    return before + build + re.sub(r"<item\b[^>]*>", move, rest)


def _off_the_bed(objects: list[dict], plate: int, plates: int, designed_for: tuple, bed: tuple) -> list[str]:
    """Objects that are not wholly on the bed. The slicer skips them without a word, and still
    lists them in its result, with places as in the project."""
    corner = headless.corner_of(plate, plates, designed_for)
    left_out = []
    for item in objects:
        box = item["bbox"]
        low = (box["x"] - corner[0], box["y"] - corner[1])
        high = (low[0] + box["width"], low[1] + box["depth"], box["height"])
        if min(low) < -0.01 or any(h > limit + 0.01 for h, limit in zip(high, bed)):
            left_out.append(item["name"])
    return left_out


def without_code(settings: dict) -> dict:
    return {key: value for key, value in settings.items() if not _is_code(key)}


def _is_code(key: str) -> bool:
    return key == "post_process" or key.endswith("_gcode")


# ---------------------------------------------------------------- swapping presets


class ProjectPresets:
    """The presets of a project, as they would be had its designer owned the user's printer."""

    def __init__(self, library: PresetLibrary, config: Config, settings: dict):
        self.library, self.config, self.settings = library, config, settings
        self.machine = library.flatten("machine", config.machine_preset)
        slots = settings["filament_settings_id"]
        self.slot_names = [str(name) for name in slots]

    def process(self) -> dict:
        original = str(self.settings.get("print_settings_id", ""))
        preset = self.library.flatten("process", self._matching_process(original))
        source_variants = self.settings.get("print_extruder_variant") or []
        changed = self._changed("process", original, 0, lambda key: self.settings.get(key))
        for key in {*changed, "layer_height", "initial_layer_print_height"}:
            self._carry(preset, key, self.settings.get(key), source_variants, preset.get("print_extruder_variant") or [])
        preset["curr_bed_type"] = self.config.plate
        preset["post_process"] = []
        return preset

    def _matching_process(self, original: str) -> str:
        """The user's printer's process of the same name, or else one with the same layer height."""
        candidates = self.library.compatible("process", self.config.machine_preset)
        named = [name for name in candidates if _short(name) == _short(original)]
        if named:
            return named[0]
        default = self.library.resolve("process", self.config.process, self.config.machine_preset)
        height = self._height(self.settings)
        alike = [name for name in candidates if self._height(self.library.flatten("process", name)) == height]
        if not alike or default in alike:
            return default
        return next((name for name in alike if "Standard" in name), alike[0])

    @staticmethod
    def _height(settings: dict) -> float | None:
        try:
            return round(float(settings["layer_height"]), 4)
        except (KeyError, TypeError, ValueError):
            return None

    def filaments(self, chosen: dict[int, str]) -> list[dict]:
        unknown = sorted(set(chosen) - set(range(1, len(self.slot_names) + 1)))
        if unknown:
            raise ProjectRequestError(f"The project has no filament slot {unknown[0]}. It has {len(self.slot_names)}.")
        presets = []
        for slot, original in enumerate(self.slot_names, 1):
            preset = self._user_filament(chosen[slot]) if slot in chosen else self._own_filament(slot, original)
            preset["filament_colour"] = [filament_colour(self.settings, slot) or "#FFFFFF"]
            presets.append(preset)
        return presets

    def _user_filament(self, wanted: str) -> dict:
        return self.library.flatten("filament", self.library.resolve("filament", wanted, self.config.machine_preset))

    def _own_filament(self, slot: int, original: str) -> dict:
        def value(key):
            return self._slot_values(key, slot)

        try:
            preset = self._user_filament(_short(original))
            changed = self._changed("filament", original, slot, value)
        except PresetError:
            # A filament of the designer's own. All of its settings are in the project, so they are
            # laid over the user's default, which supplies the start and end G-code.
            preset = self._user_filament(self.config.filament)
            preset["name"] = original
            changed = set(preset) - NOT_SETTINGS
        variants = self._slot_values("filament_extruder_variant", slot) or []
        for key in changed:
            self._carry(preset, key, value(key), variants, preset.get("filament_extruder_variant") or [])
        return preset

    def _slot_values(self, key: str, slot: int):
        """One filament's part of a setting that a project joins end to end for all of them."""
        values = self.settings.get(key)
        if not isinstance(values, list):
            return values
        owners = self.settings.get("filament_self_index") or []
        if len(values) == len(owners):
            return [v for v, owner in zip(values, owners) if str(owner) == str(slot)]
        return [values[slot - 1]] if len(values) == len(self.slot_names) else None

    def _changed(self, kind: str, original: str, position: int, value) -> set[str]:
        """The settings the designer changed: those the project says differ from the preset, and
        those that do differ from it if Bambu Studio has that preset."""
        listed = self.settings.get("different_settings_to_system") or []
        changed = set(str(listed[position]).split(";")) if position < len(listed) else set()
        try:
            stock = self.library.flatten(kind, original)
            changed |= {key for key, usual in stock.items() if value(key) is not None and value(key) != usual}
        except PresetError:
            pass
        return {key for key in changed if key and key not in NOT_SETTINGS and not _is_code(key)}

    @staticmethod
    def _carry(preset: dict, key: str, value, from_variants: list, to_variants: list) -> None:
        """Lay one setting over a preset. Settings with a value for each kind of nozzle are matched
        up by kind, since printers have different ones."""
        if value is None or _is_code(key):
            return
        if isinstance(value, list) and value and len(value) == len(from_variants) and to_variants:
            by_variant = dict(reversed(list(zip(from_variants, value))))
            value = [by_variant.get(variant, value[0]) for variant in to_variants]
        preset[key] = value


def _short(preset_name: str) -> str:
    return preset_name.split(" @")[0]


def op_slice_project(request: dict) -> dict:
    """The worker's reply to a `slice` request that names a `project`."""
    started = time.perf_counter()
    workdir, name = Path(request["workdir"]), request["name"]
    try:
        filaments = {int(slot): filament for slot, filament in (request.get("filaments") or {}).items()}
    except ValueError:
        raise ProjectRequestError("The keys of `filaments` must be slot numbers.") from None
    try:
        colours = {int(slot): colour for slot, colour in (request.get("colours") or {}).items()}
    except (AttributeError, ValueError):
        raise ProjectRequestError("`colours` maps slot numbers to colours written #RRGGBB.") from None
    plate = request.get("plate")
    out_dir = workdir / "designs" / name / "out"
    result = slice_project(load_config(workdir), Path(request["project"]), out_dir, name, 1 if plate is None else plate, filaments, colours)
    fields = ("seconds", "grams", "metres", "layers", "machine", "process", "plate", "warning", "supports", "filament_changes", "wasted_grams", "change_seconds", "bodies")
    return {
        "file": str(result.file),
        **{key: getattr(result, key) for key in fields},
        "filaments": [asdict(used) for used in result.filaments],
        "wall_seconds": time.perf_counter() - started,
    }
