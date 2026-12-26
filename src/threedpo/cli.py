import argparse
import sys
from pathlib import Path

from . import fittest
from .bodies import Printing, saved
from .colourcost import changes_text
from .config import QUALITIES, Config, ConfigError, load_config
from .connect import ConnectError, hand_off, import_url
from .design import BuildResult, DesignError, bed_size, build
from .presets import PresetError, PresetLibrary
from .quality import layer_height, process_of
from .render import render
from .slicer import Piece, SliceError, slice_model
from .template import PART_TEMPLATE
from .outlines import TraceError, save, trace
from .params import apply_overrides

MARKS = {"ok": "ok  ", "warn": "WARN", "fail": "FAIL"}


def main() -> None:
    parser = argparse.ArgumentParser(prog="3dpo", description="Design, check, slice and hand off a 3D print.")
    commands = parser.add_subparsers(dest="command", required=True)

    new = commands.add_parser("new", help="start a design from the template")
    new.add_argument("name")

    building = commands.add_parser("build", help="export the design, check it and draw a preview")
    building.add_argument("design")

    slicing = commands.add_parser("slice", help="build the design, then slice it for the printer")
    slicing.add_argument("design")
    slicing.add_argument("--filament", help="filament preset, such as 'Bambu PETG HF'")
    settings = slicing.add_mutually_exclusive_group()
    settings.add_argument("--quality", choices=sorted(QUALITIES), help="print quality; standard is the process in printer.toml")
    settings.add_argument("--process", help="process preset, such as '0.16mm Standard'")
    slicing.add_argument("--set", action="append", default=[], metavar="KEY=VALUE", help="override one slicer setting, such as wall_loops=3; repeatable")
    slicing.add_argument("--copies", type=int, default=1, metavar="N", help="print this many of the object at once")
    slicing.add_argument("--with", action="append", default=[], dest="others", metavar="DESIGN[:N]", help="print another design beside it, N copies of it; repeatable")
    slicing.add_argument("--orient", action="store_true", help="let the slicer choose the orientation")

    fitting = commands.add_parser("fit-test", help="slice a small print that tries the design's fit at several clearances, from its fit_test.py")
    fitting.add_argument("design")
    answer = fitting.add_mutually_exclusive_group()
    answer.add_argument("--around", type=float, metavar="MM", help="the clearance in the middle; the design's own if left out")
    answer.add_argument("--fits", type=int, metavar="DOTS", help="set the design's clearance to that of the piece with this many dots, instead of making another")

    send = commands.add_parser("send", help="open the sliced file in Bambu Connect")
    send.add_argument("design")
    send.add_argument("--fit-test", action="store_true", help="send the fit test piece, not the design")
    send.add_argument("--dry-run", action="store_true", help="print the link without opening it")

    commands.add_parser("presets", help="list the filament and process presets for this printer")

    tracing = commands.add_parser("trace", help="trace a picture or an SVG drawing into an outline file that the design's part.py reads")
    tracing.add_argument("design")
    tracing.add_argument("picture")
    size = tracing.add_mutually_exclusive_group(required=True)
    size.add_argument("--width", type=float, help="the outline's width in mm")
    size.add_argument("--height", type=float, help="the outline's height in mm")
    tracing.add_argument("--threshold", type=float, help="the level between dark and light, 0 black to 1 white; found from the picture if left out")
    tracing.add_argument("--invert", action="store_true", help="trace the background's color instead of the shape's")
    tracing.add_argument("--transparency", choices=("auto", "shape", "ignore"), default="auto", help="whether what is opaque is the shape")
    tracing.add_argument("--min-area", type=float, help="drop pieces and holes smaller than this, in mm2; 0.3 by default, 0.01 for an SVG")
    tracing.add_argument("--smooth", type=float, default=0.15, help="how much to even out the edge, in mm; an SVG's edges stay as they are")
    tracing.add_argument("--name", help="the outline file's name, without .outline.json; the picture's by default")

    args = parser.parse_args()
    try:
        config = load_config()
        commands = {"new": cmd_new, "build": cmd_build, "slice": cmd_slice, "fit-test": cmd_fit_test, "send": cmd_send, "presets": cmd_presets, "trace": cmd_trace}
        commands[args.command](config, args)
    except (ConfigError, DesignError, PresetError, SliceError, ConnectError, TraceError) as problem:
        sys.exit(f"error: {problem}")


def design_dir(config: Config, design: str) -> Path:
    path = Path(design)
    if path.name == "part.py":
        path = path.parent
    if not path.is_dir():
        path = config.designs_dir / design
    if not (path / "part.py").is_file():
        raise DesignError(f"No design '{design}'. Expected {path / 'part.py'}.")
    return path.resolve()


def cmd_new(config: Config, args) -> None:
    folder = config.designs_dir / args.name
    script = folder / "part.py"
    if script.exists():
        raise DesignError(f"{script} already exists.")
    folder.mkdir(parents=True)
    script.write_text(PART_TEMPLATE.format(name=args.name))
    print(f"Created {script}")


def run_build(config: Config, folder: Path) -> BuildResult:
    library = PresetLibrary(config.profiles_dir)
    machine = library.flatten("machine", config.machine_preset)
    printing = Printing.of(config, layer_height(library, config))
    out_dir = folder / "out"
    result, part = build(folder / "part.py", out_dir, bed_size(machine), supports=config.supports, printing=printing)
    size = " x ".join(f"{v:g}" for v in result.size)
    preview = render(part, f"{result.name}: {size} mm", out_dir / "preview.png", result.bodies, result.front)

    print(f"{result.name}: {size} mm, {result.volume_mm3:g} mm3, {result.triangles} triangles")
    for check in result.checks:
        print(f"  {MARKS[check.status]}  {check.name.replace('colour', 'color')}: {check.detail}")
    for body in result.bodies:
        filament = result.filaments[body["slot"] - 1]
        print(f"  body:    {body['label']}, {body['colour'] or 'no color'}, {filament['name']} (slot {body['slot']})")
    print(f"  preview: {preview}")
    print(f"  model:   {result.step or result.stl}")
    return result


def cmd_build(config: Config, args) -> None:
    if run_build(config, design_dir(config, args.design)).failed:
        sys.exit(1)


def cmd_slice(config: Config, args) -> None:
    folder = design_dir(config, args.design)
    overrides = dict(_key_value(item) for item in args.set)
    if args.quality:
        config = config.with_quality(args.quality)
        process_of(PresetLibrary(config.profiles_dir), config)  # which says so at once if the printer does not have it
    result = run_build(config, folder)
    if result.failed:
        sys.exit("error: the design has failing checks, so it was not sliced.")

    others = []
    for given in args.others:
        design, _, count = given.partition(":")
        if count and not count.isdecimal():
            raise SliceError(f"--with expects DESIGN or DESIGN:N, got '{given}'.")
        other = design_dir(config, design)
        if run_build(config, other).failed:
            sys.exit(f"error: {other.name} has failing checks, so nothing was sliced.")
        others.append(Piece(other.name, other / "out" / "part.stl", saved(other / "out"), Printing.of(config, filament=args.filament), int(count or 1)))

    out = folder / "out"
    sliced = slice_model(config, result.stl, out, folder.name, args.process, args.filament, overrides, args.orient, saved(out), args.copies, others)
    minutes = round(sliced.seconds / 60)
    print(f"sliced for {sliced.machine}, {sliced.plate}")
    if not args.process:
        print(f"  quality:  {sliced.quality}")
    print(f"  process:  {sliced.process}")
    print(f"  material: {sliced.filament}")
    print(f"  supports: {sliced.supports}")
    if sliced.copies > 1:
        print(f"  copies:   {sliced.copies}, and the time and filament are for all of them")
    for other in sliced.others:
        print(f"  with:     {other['name']}" + (f", {other['copies']} copies" if other["copies"] > 1 else ""))
    if sliced.others:
        print("            one printer, plate, quality and supports for all of them; each keeps its own colors")
    for key, value in overrides.items():
        print(f"  override: {key} = {value}")
    print(f"  time:     {minutes // 60}h {minutes % 60}m")
    print(f"  filament: {sliced.grams:.1f} g ({sliced.metres:.2f} m), {sliced.layers} layers")
    if sliced.bodies:
        for used in sliced.filaments:
            print(f"    slot {used.slot}: {used.name}, {used.colour}, {used.grams:.1f} g ({used.metres:.2f} m), {used.wasted_grams:.1f} g of it wasted")
        print(f"  changes:  {changes_text(sliced.filament_changes)}, {sliced.wasted_grams:.1f} g wasted on {'it' if sliced.filament_changes == 1 else 'them'}")
    if sliced.warning:
        print(f"  WARN      {sliced.warning}")
    print(f"  file:     {sliced.file}")


def cmd_fit_test(config: Config, args) -> None:
    folder = design_dir(config, args.design)
    script, out = folder / "part.py", folder / "out"
    if args.fits is not None:
        parameter, clearances = fittest.tried(out)
        if not 1 <= args.fits <= len(clearances):
            raise DesignError(f"The pieces have 1 to {len(clearances)} dots, not {args.fits}.")
        fitted = clearances[args.fits - 1]
        script.write_text(apply_overrides(script.read_text(), {parameter: fitted}))
        print(f"{parameter} is now {fitted:g} mm in {script}. Build and slice the design again.")
        return
    if args.around is not None and not 0 <= args.around <= fittest.MOST_MM:
        raise DesignError(f"--around is a clearance from 0 to {fittest.MOST_MM:g} mm.")

    machine = PresetLibrary(config.profiles_dir).flatten("machine", config.machine_preset)
    made = fittest.build(script, out, bed_size(machine), config.supports, args.around)
    print(f"fit test piece of {folder.name}: {' x '.join(f'{v:g}' for v in made.size)} mm. The design is unchanged.")
    for check in made.checks:
        print(f"  {MARKS[check.status]}  {check.name}: {check.detail}")
    for dots, clearance in enumerate(made.clearances, 1):
        print(f"  {dots} dot{'s' if dots > 1 else ' '}   {made.parameter} = {clearance:g} mm")
    print(f"  use:      {made.how}")
    print(f"  preview:  {made.preview}")
    if made.failed:
        sys.exit("error: the fit test piece has failing checks, so it was not sliced.")
    sliced = slice_model(config, made.stl, made.stl.parent, fittest.sliced_name(folder.name))
    print(f"  material: {sliced.filament}")
    print(f"  time:     {round(sliced.seconds / 60)}m, {sliced.grams:.1f} g")
    if sliced.seconds >= fittest.LONG_MINUTES * 60:
        print(f"  WARN      a test piece should take less than {fittest.LONG_MINUTES} minutes; make it smaller")
    if sliced.warning:
        print(f"  WARN      {sliced.warning}")
    print(f"  file:     {sliced.file}")


def cmd_send(config: Config, args) -> None:
    folder = design_dir(config, args.design)
    out, name = folder / "out", folder.name
    if args.fit_test:
        out, name = out / fittest.FOLDER, fittest.sliced_name(name)
    file = out / f"{name}.gcode.3mf"
    if args.dry_run:
        print(import_url(file, name))
        return
    hand_off(file, name, config.bambu_connect)
    print(f"Opened {file.name} in Bambu Connect. Confirm the import there, pick the filament slot, and click Send to print.")


def cmd_presets(config: Config, args) -> None:
    library = PresetLibrary(config.profiles_dir)
    for kind in ("process", "filament"):
        print(f"{kind} presets for {config.machine_preset}:")
        for name in library.compatible(kind, config.machine_preset):
            print(f"  {name.split(' @')[0]}")


def cmd_trace(config: Config, args) -> None:
    folder = design_dir(config, args.design)
    picture = Path(args.picture)
    outline, summary = trace(
        picture, args.width, args.height, threshold=args.threshold, invert=args.invert,
        transparency=args.transparency, min_area=args.min_area, smooth=args.smooth)
    file = save(outline, folder, args.name or picture.stem)
    print(summary)
    print(f"  file: {file}")
    print(f'  use:  outlines.load("{file.name}").faces() in part.py, after `from threedpo import outlines`')


def _key_value(item: str) -> tuple[str, str]:
    key, separator, value = item.partition("=")
    if not separator or not key:
        raise PresetError(f"--set expects KEY=VALUE, got '{item}'.")
    return key.strip(), value.strip()
