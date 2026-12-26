"""Slice a model with Bambu Studio's command line. No window opens, and no icon in the Dock.

The slicer runs with its own home folder under `.3dpo/`, so it never reads
or writes the settings of the Bambu Studio app the user runs by hand.
"""

import json
import re
import shutil
import subprocess
from dataclasses import asdict, dataclass, field, replace
from functools import partial
from pathlib import Path

import numpy as np

from . import copies as copying
from . import headless
from .bodies import Printing, SavedBody, assign
from .config import Config, too_many_filaments
from .design import bed_size
from .headless import TIMEOUT_SECONDS
from .modelfile import ModelFileError, stl_triangles, weld
from .presets import PresetError, PresetLibrary, apply_overrides, purge_into_infill, supports_in, use_supports
from .quality import process_of

# Failures that can come from the project a model is put in, or from where the model is in it: those
# from before slicing starts, and an object that is off the bed. The rest would fail in any case.
NOTHING_ON_THE_BED = -50
OVER_THE_EDGE = -52
PROJECT_FAILURES = {*headless.UNREAD, NOTHING_ON_THE_BED, OVER_THE_EDGE}
IN_ONE_ANOTHERS_WAY = -101  # two objects, or an object and the prime tower


class SliceError(Exception):
    pass


@dataclass
class FilamentUsage:
    slot: int  # 1-based
    name: str
    grams: float
    metres: float
    colour: str | None = None  # "#RRGGBB"
    wasted_grams: float = 0.0  # flushed out at the changes of filament, or in the prime tower


@dataclass
class SliceResult:
    file: Path
    seconds: float
    grams: float
    metres: float
    layers: int
    machine: str
    process: str
    filament: str
    plate: str
    warning: str
    quality: str = "standard"  # "standard", "draft", "fine" or "strong"
    supports: str = "none"  # what it was sliced with, whoever chose it: "none", "tree" or "normal"
    filaments: list[FilamentUsage] = field(default_factory=list)
    filament_changes: int = 0  # while it prints
    wasted_grams: float = 0.0  # of `grams`, over every filament
    change_seconds: float = 0.0  # of `seconds`, spent on the changes and the prime tower
    bodies: list[dict] = field(default_factory=list)  # of a design in several colours, as `bodies.assign` has them
    copies: int = 1  # of the object on the bed; every figure is for all of them


def slice_model(
    config: Config,
    model: Path,
    out_dir: Path,
    name: str,
    process: str | None = None,
    filament: str | None = None,
    overrides: dict[str, str] | None = None,
    auto_orient: bool = False,
    bodies: list[SavedBody] | None = None,
    copies: int = 1,
) -> SliceResult:
    """Slice an STL for the printer, with the print quality in `config`, or with the `process` named here
    instead. If the design is in several colours, `bodies` is what its build saved of them; they are
    sliced instead of `model`, each in its own filament. With `copies` that many stand on the bed,
    where `copies.lay_out` puts them, and all of them or none are sliced."""
    if not 1 <= copies <= copying.MOST:
        raise SliceError(f"{copies} copies cannot be printed at once. It can be 1 to {copying.MOST}.")
    if auto_orient and copies > 1:
        raise SliceError("Several copies are printed the way up the object was modeled. Turn it in the design instead.")
    if not config.slicer_binary.is_file():
        raise SliceError(f"Bambu Studio not found at {config.bambu_studio}.")

    library = PresetLibrary(config.profiles_dir)
    machine = config.machine_preset
    if process:
        config = replace(config, process=process, quality="standard")
    names = {"machine": machine}
    presets = {"machine": library.flatten("machine", machine)}
    try:
        names["process"], presets["process"] = process_of(library, config)
    except PresetError as problem:
        raise SliceError(str(problem)) from None
    presets["process"]["curr_bed_type"] = config.plate
    use_supports(presets["process"], config.supports)
    printing = Printing.of(config, filament=filament)
    listed, wanted = assign(bodies or [], printing)
    if problem := too_many_filaments(len(wanted), printing.slots):  # the build checked this too, but printer.toml may have changed since
        raise SliceError(f"The design needs {problem}.")
    if auto_orient and listed:
        raise SliceError("A design in several colors is printed the way up it was modeled. Turn it in the design instead.")
    if len(wanted) > 1:
        purge_into_infill(presets["process"])
    filaments = [library.flatten("filament", library.resolve("filament", slot["name"], machine)) for slot in wanted]
    for preset in filaments:
        apply_overrides({"process": presets["process"], "filament": preset, "machine": presets["machine"]}, overrides or {})
    colours = [slot["colour"] or headless.usual_colour(preset) for slot, preset in zip(wanted, filaments)]
    if listed or printing.colour:
        for preset, colour in zip(filaments, colours):
            preset["filament_colour"] = [colour]

    preset_dir = out_dir / "presets"
    preset_dir.mkdir(parents=True, exist_ok=True)
    settings = Settings(presets, filaments, colours, preset_dir)

    out_dir, model = out_dir.absolute(), model.absolute()
    output = out_dir / f"{name}.gcode.3mf"
    result_file = out_dir / "result.json"
    for stale in (output, result_file):
        stale.unlink(missing_ok=True)
    log = out_dir / headless.LOG_NAME
    try:
        if copies > 1:
            shapes = [(body["label"], saved.mesh(), body["slot"]) for body, saved in zip(listed, bodies or [])]
            _run_copies(config, out_dir, output, name, model, shapes, copies, settings)
        elif listed:
            _run_bodies(config, out_dir, output, name, [(body["slot"], saved) for body, saved in zip(listed, bodies)], settings)
        else:
            _run(config, out_dir, output, model, settings, auto_orient)
    except subprocess.TimeoutExpired:
        raise SliceError(f"The slicer did not finish within {TIMEOUT_SECONDS} seconds. See {log}.") from None

    if not result_file.is_file():
        raise SliceError(f"The slicer produced no result.{_sandbox_hint(log)} See {log}.")
    result = json.loads(result_file.read_text())
    if copies > 1 and result.get("return_code") in (NOTHING_ON_THE_BED, OVER_THE_EDGE, IN_ONE_ANOTHERS_WAY):
        raise SliceError(f"Bambu Studio could not print {copies} copies at once: they are in one another’s way on the bed. Print fewer. See {log}.")
    if listed and result.get("return_code") == NOTHING_ON_THE_BED:
        raise SliceError(
            f"The part and the prime tower do not both fit on the {config.model}. Printing in several colors needs room beside the part"
            f" for the tower. Make the part smaller, or in one color. See {log}."
        )
    if result.get("return_code") != 0 or not output.is_file():
        raise SliceError(f"Slicing failed: {result.get('error_string', 'unknown error')}{_sandbox_hint(log)} See {log}.")

    plate = result["sliced_plates"][0]
    header = _header(out_dir / "plate_1.gcode")
    names["filament"] = ", ".join(preset["name"] for preset in filaments)
    used = filament_usage(plate, header, [preset["name"] for preset in filaments], colours if listed or printing.colour else None)
    sliced = SliceResult(
        file=output,
        seconds=plate["total_predication"],
        grams=sum(f.grams for f in used),
        metres=sum(f.metres for f in used),
        layers=int(_header_number(header, "total layer number")),
        machine=machine,
        process=names["process"],
        filament=names["filament"],
        plate=config.plate,
        warning=" ".join(filter(None, [plate.get("warning_message", ""), _left_out(listed, used)])),
        quality=config.quality,
        supports=supports_in(presets["process"]),
        filaments=used,
        filament_changes=plate.get("filament_change_times", 0),
        wasted_grams=sum(f.wasted_grams for f in used),
        change_seconds=change_seconds(plate),
        bodies=listed,
        copies=copies,
    )
    (out_dir / "slice.json").write_text(json.dumps(asdict(sliced) | {"file": str(output)}, indent=2))
    return sliced


class Settings:
    """The presets a slice is made with: a machine, a process and a filament for each slot."""

    def __init__(self, presets: dict[str, dict], filaments: list[dict], colours: list[str], folder: Path):
        self.presets, self.filaments, self.colours = presets, filaments, colours
        slots = {"filament": filaments[0]} if len(filaments) == 1 else {f"filament_{slot}": preset for slot, preset in enumerate(filaments, 1)}
        self.files = {}
        for name, preset in {**presets, **slots}.items():
            self.files[name] = folder / f"{name}.json"
            self.files[name].write_text(json.dumps(preset, indent=1))
        self.slots = [str(self.files[name]) for name in slots]

    def arguments(self, out_dir: Path) -> list[str]:
        return [
            "--load-settings", f"{self.files['machine']};{self.files['process']}",
            "--load-filaments", ";".join(self.slots),
            "--outputdir", str(out_dir),
        ]  # fmt: skip


def _run_bodies(config: Config, out_dir: Path, output: Path, name: str, bodies: list[tuple[int, SavedBody]], given: Settings) -> None:
    """Slice the bodies as one object in several filaments. Bambu Studio first finds room for the object
    and the prime tower, and then slices them there. Those are two runs because one that does both
    draws the pictures again, with its icon in the Dock. If this fails nothing simpler is tried: what
    Bambu Studio would make of the part by itself is in one colour."""
    settings = [*given.arguments(out_dir), "--orient", "0", *filament_colours(given.colours)]
    placed, project = out_dir / "stl", out_dir / "presets" / "model.3mf"
    chosen = out_dir / "presets" / "placed.json"
    shutil.rmtree(placed, ignore_errors=True)
    headless.start_log(out_dir)
    try:
        solids = headless.solids_of([(body.label, body.mesh(), slot) for slot, body in bodies])
        middle = [side / 2 for side in bed_size(given.presets["machine"])[:2]]
        write = partial(headless.write_project, config, name, solids, target=project, presets=given.presets, filaments=given.filaments, colours=given.colours)
        write(places=[np.array([*middle, 0.0])])
        headless.run(config, out_dir, *settings, "--arrange", "1", "--export-stl", "--export-settings", str(chosen), str(project))
        found = next(placed.glob("*.stl"), None)
        if found is None:
            return  # and `result.json` says why
        (out_dir / "result.json").unlink(missing_ok=True)
        write(places=[headless.middle_of(found)], tower=headless.tower_in(chosen))
        headless.run(config, out_dir, *settings, "--arrange", "0", "--slice", "0", "--export-3mf", output.name, str(project))
        if output.is_file():
            headless.check_pictures(out_dir, project, output, plate=1)
    except (headless.ShowsIcon, ModelFileError, OSError, ValueError) as problem:
        raise SliceError(f"The bodies could not be put into a project to slice: {problem}") from None
    finally:
        shutil.rmtree(placed, ignore_errors=True)
        chosen.unlink(missing_ok=True)


def _run_copies(
    config: Config, out_dir: Path, output: Path, name: str, model: Path, bodies: list[tuple], count: int, given: Settings
) -> None:
    """Slice several copies of the object, standing where `copies.lay_out` puts them, which is where the
    app shows them. If this fails nothing simpler is tried: Bambu Studio by itself would print one."""
    process = given.presets["process"]
    if process.get("timelapse_type") == "1":
        raise SliceError("A smooth timelapse can be made of one copy at a time. Print one, or turn the timelapse off.")
    project = out_dir / "presets" / "model.3mf"
    headless.start_log(out_dir)
    try:
        solids = headless.solids_of(bodies or [(model.name, weld(stl_triangles(model)), 1)])
        corners = np.concatenate([solid.vertices for solid in solids])
        room, size = copying.Room.of(given.presets["machine"]), np.ptp(corners, axis=0)
        layout = copying.lay_out(room, size, count, len(given.filaments), supports_in(process))
        if layout.fits < count:
            raise SliceError(f"{copying.too_many(count, layout.fits)} Nothing was sliced. Print fewer, or make the object smaller.")
        tower = {"wipe_tower_x": [f"{layout.tower[0]:g}"], "wipe_tower_y": [f"{layout.tower[1]:g}"]} if layout.tower else None
        places = [np.array([*place, 0.0]) for place in layout.places]
        headless.write_project(config, name, solids, places, project, given.presets, given.filaments, given.colours, tower)
        settings = [*given.arguments(out_dir), "--orient", "0", "--arrange", "0", *filament_colours(given.colours)]
        headless.run(config, out_dir, *settings, "--slice", "0", "--export-3mf", output.name, str(project))
        if output.is_file():
            headless.check_pictures(out_dir, project, output, plate=1)
    except (headless.ShowsIcon, ModelFileError, OSError, ValueError) as problem:
        raise SliceError(f"The copies could not be put into a project to slice: {problem}") from None


def filament_colours(colours: list[str]) -> list[str]:
    """Bambu Studio takes several slots of the same filament for one filament, and leaves out the prime
    tower, unless it is told their colours here as well as in the project."""
    return ["--filament-colour", ";".join(colours)] if len(colours) > 1 else []


def _left_out(bodies: list[dict], used: list[FilamentUsage]) -> str:
    slots = {usage.slot for usage in used if usage.grams > usage.wasted_grams}
    missing = " and ".join(dict.fromkeys(f"“{body['label']}”" for body in bodies if body["slot"] not in slots))
    return f"Nothing of {missing} is printed, because it is too thin to slice." if missing else ""


def _run(config: Config, out_dir: Path, output: Path, model: Path, given: Settings, auto_orient: bool) -> None:
    """Have Bambu Studio place the model on the bed, and then slice it there inside a project with
    pictures, which keeps the icon out of the Dock. If that cannot be done, or fails in a way the
    project may be to blame for, both are left to Bambu Studio in one go."""
    settings = given.arguments(out_dir)
    presets = given.presets | {"filament": given.filaments[0]}
    export = ["--slice", "0", "--export-3mf", output.name]
    place = ["--arrange", "1", "--orient", "1" if auto_orient else "0", "--ensure-on-bed"]
    result_file = out_dir / "result.json"
    placed = out_dir / "stl"  # where Bambu Studio writes the placed model
    shutil.rmtree(placed, ignore_errors=True)
    headless.start_log(out_dir)
    try:
        headless.run(config, out_dir, *settings, *place, "--export-stl", str(model))
        result_file.unlink(missing_ok=True)
        found = next(placed.glob("*.stl"), None)
        if found is None:
            raise headless.ShowsIcon("it did not write the model where it had placed it")
        project = headless.project_around(config, model, found, out_dir / "presets" / "model.3mf", presets)
        headless.run(config, out_dir, *settings, *export, "--arrange", "0", "--orient", "0", str(project))
        result = headless.result_of(out_dir) or {}
        if result.get("return_code", -1) not in PROJECT_FAILURES:
            if output.is_file():
                headless.check_pictures(out_dir, project, output, plate=1)
            return
        why = f"in a project it failed ({result.get('error_string', 'no result')})"
    except headless.ShowsIcon as reason:
        why = str(reason)
    finally:
        shutil.rmtree(placed, ignore_errors=True)
    result_file.unlink(missing_ok=True)
    headless.note(out_dir, f"Bambu Studio gets the model by itself, so its icon may show in the Dock: {why}.")
    headless.run(config, out_dir, *settings, *export, *place, str(model))


def _header(gcode: Path) -> str:
    lines = []
    with gcode.open() as stream:
        for line in stream:
            if "HEADER_BLOCK_END" in line:
                break
            lines.append(line)
    return "".join(lines)


def _header_number(header: str, label: str) -> float:
    match = re.search(rf"^; {label} ?: ?([\d.]+)", header, re.MULTILINE)
    return float(match.group(1)) if match else 0.0


def filament_usage(plate: dict, header: str, names: list[str], colours: list[str | None] | None = None) -> list[FilamentUsage]:
    """What each filament of a sliced plate uses. `plate` is its entry in the slicer's result.json,
    which has the grams; the lengths are only in the G-code header, listed in the order of its
    `filament` line. `names` and `colours` are by slot, for every slot of the project."""
    slots = [int(slot) for slot in _header_numbers(header, "filament")]
    metres = dict(zip(slots, (mm / 1000 for mm in _header_numbers(header, r"total filament length \[mm\]"))))
    return [
        FilamentUsage(
            slot=used["id"],
            name=names[used["id"] - 1],
            grams=used["total_used_g"],
            metres=metres.get(used["id"], 0.0),
            colour=colours[used["id"] - 1] if colours else None,
            # What is not the part or its supports. The two differ by a rounding error in one filament.
            wasted_grams=max(round(used["total_used_g"] - used.get("main_used_g", used["total_used_g"]), 6), 0.0),
        )
        for used in plate["filaments"]
    ]


def change_seconds(plate: dict) -> float:
    """How long a sliced plate spends on its changes of filament: flushing, and on the prime tower."""
    if not plate.get("filament_change_times"):
        return 0.0
    spent = plate.get("feature_type_times", {})
    return float(spent.get("Flush", 0) + spent.get("Prime tower", 0))


def _header_numbers(header: str, label: str) -> list[float]:
    match = re.search(rf"^; {label} ?: ?([\d.,]+)", header, re.MULTILINE)
    return [float(value) for value in match.group(1).split(",") if value] if match else []


def _sandbox_hint(log: Path) -> str:
    """What to say when a failed slice got as far as Bambu Studio's `Invalid T command (T65535)` line.

    Bambu Studio prints that line on every slice, good or bad, once the G-code is generated. Inside
    a sandbox it then stops without writing a result, so the line is the last thing in the log and
    gets blamed, along with the printer presets. Neither is the cause.
    """
    if "T65535" not in log.read_text(errors="replace"):
        return ""
    return (
        " Bambu Studio got as far as its `Invalid T command (T65535)` line and then stopped, which is what happens"
        " when it runs inside a sandbox, such as an agent's shell. Slice again outside the sandbox. That line is"
        " printed on successful slices too, and the printer presets are not at fault."
    )
