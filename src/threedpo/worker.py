"""The app's warm geometry worker: one per open document, JSON lines on stdin and stdout.

The contract is docs/worker-protocol.md. Start it as the environment's own interpreter, isolated,
with the design's working folder as the current folder:

    <environment>/bin/python -I -m threedpo.worker

Each operation is a function in OPS that takes the request and returns the reply's fields. To
report a failure it raises. An exception's `kind` attribute ("build", "slice", "request" or
"internal") becomes the reply's `kind`. Without one, an exception that came out of the design's own
code is "build", a slicer error is "slice" and anything else is "internal".
"""

import os
import sys


def _claim_stdout():
    """Keep standard output for protocol lines; whatever else is printed there, by a library, a design or the kernel, goes nowhere."""
    sys.stdout.flush()
    protocol = os.fdopen(os.dup(1), "w", encoding="utf-8")
    nowhere = os.open(os.devnull, os.O_WRONLY)
    os.dup2(nowhere, 1)
    os.close(nowhere)
    return protocol


def _claim_stdin():
    """Keep standard input for requests; a design that reads it, with `input()` or otherwise, finds it at its end.

    Left where it was, a design could take the next request off the stream, and whoever sent it would wait for an answer for good.
    """
    requests = os.fdopen(os.dup(0), "r", encoding="utf-8")
    # A pipe nobody can write to, and not the null device: the app's sandbox lets the worker write there but not read.
    ended, writer = os.pipe()
    os.close(writer)
    os.dup2(ended, 0)
    os.close(ended)
    return requests


if __name__ == "__main__":
    # Serve as the module threedpo.worker, so that code which imports it gets this OPS and not a second one.
    out = _claim_stdout()  # first, because libraries print too as they are imported
    requests = _claim_stdin()
    from threedpo.worker import main

    sys.exit(main(out, requests))

import time

STARTED = time.perf_counter()

import errno
import gc
import importlib.util
import json
import math
import pydoc
import socket
import traceback
from collections.abc import Callable
from dataclasses import asdict
from pathlib import Path

import build123d

from . import copies, faces, fittest, split, spots, viewport
from .bodies import Printing, assign, bodies_of, saved
from .colourcost import colour_cost
from .config import ConfigError, load_config
from .design import bed_size, build, is_mesh, outer_size, refuse_if_too_big, run_design
from .front import front_of
from .params import apply_overrides, as_json, expect_is_parametric, extract
from .presets import PresetError, PresetLibrary
from .project_slice import designers_supports
from .quality import Offer, layer_height, offers
from .render import render
from .slicer import Piece, SliceError, SliceResult, shared, slice_model
from .outlines import save, trace

IMPORT_SECONDS = time.perf_counter() - STARTED

PROTOCOL = 1
KINDS = ("build", "slice", "request", "internal")
HELP_LIMIT = 12_000
TRACE_FRAMES = 8
SANDBOX_HINT = (
    " A design runs in a sandbox: it can compute and write in its own folder. It cannot use the network,"
    " start other programs, or read or write other files."
)


class RequestError(Exception):
    """The request is malformed, or names something that does not exist."""

    kind = "request"


class Last:
    """The last thing built, which `describe` and `resolve` refer to."""

    part = None  # a build123d part, or a trimesh mesh for a mesh design
    bodies = []  # of a design in several colours
    listed = []  # the same, as the replies have them
    front = None  # the side the design marks as its front
    param_faces = None  # which faces each parameter moves, known after a full build only


# ---------------------------------------------------------------- building


def op_live(request: dict) -> dict:
    started = time.perf_counter()
    script = _script(Path(_need(request, "design")))
    mesh_out = Path(_need(request, "mesh_out"))
    part, namespace = run_design(script, _overrides(request))
    front = front_of(namespace)
    ran = time.perf_counter() - started
    size = list(outer_size(part))
    volume = float(part.volume) if is_mesh(part) else None  # the full build measures a CAD part's volume
    if (bed := _bed(script.parent)) is not None:
        refuse_if_too_big(size, bed)
    bodies = bodies_of(part)
    printing = _printing(script.parent)
    listed, filaments = assign(bodies, printing)
    if is_mesh(part):
        faces_written, triangles = viewport.write_mesh(part, mesh_out, str(script), front, bodies, listed)
    else:
        faces_written, triangles = viewport.write_cad(part, mesh_out, str(script), bodies, listed, front)
    cost = colour_cost(bodies, listed, printing.layer, script.parent / "out")
    Last.part, Last.bodies, Last.listed, Last.front, Last.param_faces = part, bodies, listed, front, None
    return {
        "bodies": listed, "filaments": filaments, "colour_cost": cost.as_json() if cost else None, "front": front,
        "faces": faces_written, "triangles": triangles, "size": [round(v, 3) for v in size], "volume": volume,
        "seconds": {"exec": ran, "total": time.perf_counter() - started},
    }


def op_full(request: dict) -> dict:
    started = time.perf_counter()
    workdir = Path(_need(request, "workdir"))
    folder = workdir / "designs" / _need(request, "name")
    script = _script(folder / "part.py")
    mesh_out = Path(_need(request, "mesh_out"))
    config, (bed, layer, _, qualities, _) = load_config(workdir), _printer(workdir)
    # A project sliced as its designer set it up is printed with the designer's supports.
    project = request.get("project")
    supports = designers_supports(Path(project)) if project else config.supports
    printing = Printing.of(config, layer)
    result, part = build(script, folder / "out", bed, mesh_out=mesh_out, supports=supports, printing=printing, designers=bool(project))
    Last.part, Last.listed, Last.front, Last.param_faces = part, result.bodies, result.front, None
    Last.bodies = bodies_of(part) if result.bodies else []
    seconds = dict(result.seconds)

    checks = [asdict(check) for check in result.checks]
    if request.get("tweaked") and not expect_is_parametric(script.read_text()):
        # EXPECT in fixed numbers describes the part as the agent wrote it, not as the user has since set it.
        for check in checks:
            if check["name"] in ("size", "volume") and check["status"] == "fail":
                check["status"] = "stale"
                check["detail"] += " (EXPECT predates your parameter change)"

    preview = None
    if request.get("render"):
        at = time.perf_counter()
        size_text = " x ".join(f"{v:g}" for v in result.size)
        preview = render(part, f"{result.name}: {size_text} mm", folder / "out" / "preview.png", result.bodies, result.front)
        seconds["preview"] = time.perf_counter() - at

    at = time.perf_counter()
    param_faces = [] if is_mesh(part) else faces.parameter_faces(script, part)
    Last.param_faces = param_faces
    seconds["param_faces"] = time.perf_counter() - at
    at = time.perf_counter()
    face_list = [] if is_mesh(part) else faces.listing(part)
    seconds["face_list"] = time.perf_counter() - at
    seconds["total"] = time.perf_counter() - started
    return {
        "name": result.name, "size": list(result.size), "volume_mm3": result.volume_mm3, "solids": result.solids,
        "triangles": result.triangles, "checks": checks, "failed": any(check["status"] == "fail" for check in checks),
        "stl": str(result.stl), "step": str(result.step) if result.step else None, "preview": str(preview) if preview else None,
        "bodies": result.bodies, "filaments": result.filaments, "colour_cost": result.colour_cost, "front": result.front,
        "faces": result.faces, "viewport_triangles": result.viewport_triangles, "param_faces": param_faces,
        "face_list": face_list, "qualities": [asdict(offer) for offer in qualities], "seconds": seconds,
    }


def op_params(request: dict) -> dict:
    source = _script(Path(_need(request, "design"))).read_text()
    return {"params": as_json(extract(source)), "parametric_expect": expect_is_parametric(source)}


def op_apply(request: dict) -> dict:
    script = _script(Path(_need(request, "design")))
    _need(request, "overrides")
    script.write_text(apply_overrides(script.read_text(), _overrides(request)))
    return {}


def op_fit_test(request: dict) -> dict:
    """The design's fit test piece. The design itself, and what `describe` refers to, stay as they were."""
    workdir = Path(_need(request, "workdir"))
    script = _script(workdir / "designs" / _need(request, "name") / "part.py")
    around = request.get("around")
    if around is not None and (type(around) not in (int, float) or not 0 <= around <= fittest.MOST_MM):
        raise RequestError(f"`around` is a clearance from 0 to {fittest.MOST_MM:g} mm.")
    bed, mesh_out = _printer(workdir)[0], Path(_need(request, "mesh_out"))
    made = fittest.build(script, script.parent / "out", bed, load_config(workdir).supports, around, mesh_out)
    return {
        "parameter": made.parameter, "clearances": made.clearances, "how": made.how, "size": list(made.size),
        "checks": [asdict(check) for check in made.checks], "preview": str(made.preview),
    }


def op_split(request: dict) -> dict:
    """The design cut into pieces that fit the printer. The design itself, and what `describe` refers to, stay as they were."""
    workdir = Path(_need(request, "workdir"))
    script = _script(workdir / "designs" / _need(request, "name") / "part.py")
    config, (bed, layer, room, _, library) = load_config(workdir), _printer(workdir)
    printing, fit = Printing.of(config, layer), request.get("fit") or "normal"
    if fit not in split.FITS:
        raise RequestError(f"`fit` is one of {', '.join(split.FITS)}.")
    part, namespace = run_design(script)
    made = split.split(
        part, script.parent / "out", bed, room, _cuts(request), printing, config.supports,
        split.clearance_for(printing.nozzle, fit), front_of(namespace), str(script), split.filaments_on(library, config),
    )  # fmt: skip
    return asdict(made)


# ---------------------------------------------------------------- pointing at geometry


def op_describe(request: dict) -> dict:
    part = _last()
    point, normal, wants_spot = request.get("point"), request.get("normal"), request.get("spot")
    if wants_spot and not point:
        raise RequestError("A `spot` needs a `point`.")
    if is_mesh(part):
        text, label = faces.describe_point(part, point, normal)
        # A mesh design in several colours has one face for each body.
        number = request.get("face")
        owner = number if isinstance(number, int) and not isinstance(number, bool) and 0 <= number < len(Last.listed) else None
        if owner is not None:
            colour = Last.listed[owner]["colour"]
            text += f"\nIt belongs to the body “{Last.listed[owner]['label']}”" + (f", printed in {colour}." if colour else ".")
        body = None if owner is None else Last.listed[owner]
        reply = {"label": label, "text": text, "signature": {"type": "point", "vec": list(point or [0, 0, 0])}, "body": body}
        return reply | ({"spot": spots.describe_on_mesh(part, point, normal, Last.front)} if wants_spot else {})
    number = _need(request, "face")
    all_faces = part.faces()
    if not isinstance(number, int) or not 0 <= number < len(all_faces):
        raise RequestError(f"There is no face {number}; the last build has {len(all_faces)} faces.")
    text = faces.describe(part, number)
    face = all_faces[number]
    owner = next((i for i, body in enumerate(Last.bodies) if face in body.shape.faces()), None)
    body = None
    if owner is not None:
        colour = Last.listed[owner]["colour"]
        body = f"to the body “{Last.listed[owner]['label']}”" + (f", printed in {colour}" if colour else "")
        text += f"\nIt belongs {body}."
    if point:
        text += f"\nThe user clicked at ({', '.join(f'{c:.2f}' for c in point)}) mm on this face."
    reply = {
        "label": faces.label(part, number), "text": text, "body": None if owner is None else Last.listed[owner],
        "signature": {"type": faces.kind_of(face), "vec": faces.signature(face).tolist()},
    }
    if wants_spot:
        effects = Last.param_faces
        moved_by = None if effects is None else [effect["parameter"] for effect in effects if number in effect["faces"]]
        reply["spot"] = spots.describe(part, number, point, body and f"belongs {body}", moved_by, Last.front)
    return reply


def op_resolve(request: dict) -> dict:
    part = _last()
    signature = _need(request, "signature")
    if not isinstance(signature, dict) or "type" not in signature or "vec" not in signature:
        raise RequestError("A signature has a `type` and a `vec`.")
    if is_mesh(part):
        return {"face": 0, "distance": 0.0} if signature["type"] == "point" else {"face": None, "distance": None}
    face, distance = faces.nearest(signature["type"], signature["vec"], part.faces())
    return {"face": face, "distance": distance if face is not None else None}


# ---------------------------------------------------------------- help


# The toolkit's modules that a part.py imports. An agent asks about them as it does about
# build123d, instead of looking for their source with a shell command, which stops to ask the user.
HELP_MODULES = ("fittest", "lettering", "meshdoc", "outlines", "sculpt")


def op_help(request: dict) -> dict:
    name = str(request.get("name", "")).strip()
    pieces = name.split(".")
    if not all(piece.isidentifier() and not piece.startswith("_") for piece in pieces):
        return {"text": f"not a name to look up: {name}"}
    if pieces[0] in HELP_MODULES:
        found, owner, pieces = importlib.import_module(f"{__package__}.{pieces[0]}"), pieces[0], pieces[1:]
    else:
        found, owner = build123d, "build123d"
    for piece in pieces:
        found = getattr(found, piece, None)
        if found is None:
            return {"text": f"{owner} has no {name.removeprefix(owner + '.')}"}
    return {"text": pydoc.render_doc(found, renderer=pydoc.plaintext)[:HELP_LIMIT]}


# ---------------------------------------------------------------- pictures


def op_trace(request: dict) -> dict:
    workdir = Path(_need(request, "workdir"))
    folder = workdir / "designs" / _need(request, "name")
    picture = (workdir / str(_need(request, "picture"))).resolve()
    if not picture.is_relative_to(workdir.resolve()):
        raise RequestError("The picture has to be in the working folder, such as ./attachments/logo.png.")
    options = {key: request[key] for key in ("width", "height", "threshold", "invert", "transparency") if request.get(key) is not None}
    outline, summary = trace(picture, **options)
    file = save(outline, folder, picture.stem)
    return {
        "file": file.name, "summary": summary, "width": outline.width, "height": outline.height,
        "area": outline.area, "pieces": len(outline.shapes), "holes": outline.holes,
    }


# ---------------------------------------------------------------- slicing


def op_place(request: dict) -> dict:
    """Where the copies of an object of a `size` stand, and what is printed with it, as `slice` prints them."""
    workdir, size = Path(_need(request, "workdir")), _size(request)
    config, (_, _, room, _, library) = load_config(workdir), _printer(workdir)
    others, given = _with(request), request.get("filaments") or 1
    if not others:
        layout = copies.lay_out(room, size, _copies(request), given if isinstance(given, int) else len(given), config.supports)
        return {"fits": layout.fits, "offsets": layout.offsets}
    # Told only how many, the object's filaments are taken to be its own and nobody else's.
    own = [(config.filament, f"filament {number}") for number in range(given)] if isinstance(given, int) else _filaments(request)
    slots: dict[tuple[str, str | None], int] = {}
    for filament in own + [filament for other in others for filament in _filaments(other)]:
        slots.setdefault(filament, len(slots) + 1)
    pieces = [copies.Footprint(tuple(size), _copies(request)), *(copies.Footprint(tuple(_size(other)), _copies(other)) for other in others)]
    count, problem = len(slots), ""
    if sum(piece.count for piece in pieces) > copies.MOST:
        problem = f"That is more than can be printed at once. Together it can be up to {copies.MOST} objects."
    try:
        count = len(shared(library, config, slots)[0])
    except SliceError as cannot:
        problem = problem or str(cannot)
    standing = copies.lay_out_pieces(room, pieces, count, config.supports)
    names = [str(request.get("title") or request.get("name", "")), *(str(other.get("name", "")) for other in others)]
    problem = problem or copies.does_not_fit(names, pieces, standing.left_out)
    first, *rest = standing.offsets
    return {
        "fits": pieces[0].count - standing.left_out[0], "offsets": first,
        "with": [{"fits": len(offsets), "offsets": offsets} for offsets in rest], "problem": problem,
    }


def op_slice(request: dict) -> dict:
    others = _with(request)
    bed = request.get("bed")
    if bed is not None and (type(bed) is not int or not 1 <= bed <= split.MOST_BEDS):
        raise RequestError("`bed` is the number of a bed of the split object, from 1.")
    if bed is not None and (request.get("project") or request.get("fit_test") or _copies(request) > 1 or others):
        raise RequestError("An object that is split is printed once and by itself.")
    if request.get("project"):
        if _copies(request) > 1 or others:
            raise RequestError("A project is sliced as its designer set it up, in one copy and by itself.")
        if "slice_project" not in OPS:
            raise RequestError("This worker cannot slice a 3MF project.")
        return OPS["slice_project"](request)

    started = time.perf_counter()
    workdir, name = Path(_need(request, "workdir")), _need(request, "name")
    out = workdir / "designs" / name / "out"
    if request.get("fit_test"):
        out, file_name = out / fittest.FOLDER, fittest.sliced_name(name)
    else:
        file_name = name
    if bed is not None:
        return _sliced(split.slice_bed(load_config(workdir), out, name, bed), started)
    if not (out / "part.stl").is_file():
        raise RequestError(f"Nothing to slice: there is no build of '{name}' yet.")
    # A fit test piece is printed by itself, whatever the design is printed with.
    pieces = [] if request.get("fit_test") else [Piece.read(Path(str(_need(other, "folder"))), _copies(other)) for other in others]
    sliced = slice_model(load_config(workdir), out / "part.stl", out, file_name, bodies=saved(out), copies=_copies(request), others=pieces, title=request.get("title"))
    return _sliced(sliced, started)


def _sliced(sliced: SliceResult, started: float) -> dict:
    filaments = [asdict(used) | {"name": used.name.split(" @")[0]} for used in sliced.filaments]
    return {
        "file": str(sliced.file), "seconds": sliced.seconds, "grams": sliced.grams, "metres": sliced.metres,
        "layers": sliced.layers, "machine": sliced.machine, "process": sliced.process, "plate": sliced.plate,
        "warning": sliced.warning, "quality": sliced.quality, "supports": sliced.supports, "filaments": filaments,
        "filament_changes": sliced.filament_changes, "wasted_grams": sliced.wasted_grams,
        "change_seconds": sliced.change_seconds, "bodies": sliced.bodies, "copies": sliced.copies,
        "with": [{"name": other["name"], "copies": other["copies"]} for other in sliced.others],
        "wall_seconds": time.perf_counter() - started,
    }


OPS: dict[str, Callable[[dict], dict]] = {
    "live": op_live, "full": op_full, "params": op_params, "apply": op_apply,
    "describe": op_describe, "resolve": op_resolve, "help": op_help, "place": op_place, "slice": op_slice, "trace": op_trace,
    "fit_test": op_fit_test, "split": op_split,
}


# ---------------------------------------------------------------- what the operations share


def _need(request: dict, field: str):
    if field not in request:
        raise RequestError(f"The request has no `{field}`.")
    return request[field]


def _size(request: dict) -> list[float]:
    size = _need(request, "size")
    if not (isinstance(size, list) and len(size) == 3 and all(isinstance(v, (int, float)) and v >= 0 for v in size)):
        raise RequestError("`size` is the width, depth and height of the object in mm.")
    return size


def _with(request: dict) -> list[dict]:
    """What else is printed with the design."""
    others = request.get("with") or []
    if not isinstance(others, list) or not all(isinstance(other, dict) for other in others):
        raise RequestError("`with` is a list of what else is printed, each an object.")
    return others


def _cuts(request: dict) -> list[split.Cut] | None:
    """Where someone chose to cut, or None to have it chosen."""
    given = request.get("cuts")
    if given is None:
        return None
    if not isinstance(given, list) or not all(
        isinstance(cut, dict) and cut.get("axis") in tuple(split.AXES) and type(cut.get("at")) in (int, float) and math.isfinite(cut["at"]) for cut in given
    ):
        raise RequestError("`cuts` is a list of cuts, each with an `axis`, x, y or z, and `at`, the place along it in mm.")
    return [split.Cut(cut["axis"], float(cut["at"])) for cut in given]


def _filaments(request: dict) -> list[tuple[str, str | None]]:
    """What an object is printed in: the name and the colour of each of its filaments."""
    given = request.get("filaments")
    if not (isinstance(given, list) and given and all(isinstance(filament, dict) and isinstance(filament.get("name"), str) for filament in given)):
        raise RequestError("`filaments` lists what the object is printed in, each with a `name` and a `colour`.")
    return [(filament["name"], filament.get("colour")) for filament in given]


def _copies(request: dict) -> int:
    count = request.get("copies", 1)
    if type(count) is not int or not 1 <= count <= copies.MOST:
        raise RequestError(f"`copies` is a whole number from 1 to {copies.MOST}.")
    return count


def _overrides(request: dict) -> dict:
    overrides = request.get("overrides") or {}
    if not isinstance(overrides, dict):
        raise RequestError("`overrides` is an object of parameter names and values.")
    return overrides


def _script(path: Path) -> Path:
    if not path.is_file():
        raise RequestError(f"No design script at {path}.")
    return path


def _last():
    if Last.part is None:
        raise RequestError("Nothing has been built yet.")
    return Last.part


_printers: dict = {}


def _printer(workdir: Path) -> tuple[tuple[float, float, float], float, copies.Room, list[Offer], PresetLibrary]:
    """The printer's build volume, the height of a layer, where on its bed objects can stand, the choices of print quality and Bambu Studio's presets, read
    again only when printer.toml changes."""
    config = load_config(workdir)
    key = (config.root, (config.root / "printer.toml").stat().st_mtime_ns)
    if key not in _printers:
        _printers.clear()
        library = PresetLibrary(config.profiles_dir)
        machine = library.flatten("machine", config.machine_preset)
        _printers[key] = bed_size(machine), layer_height(library, config), copies.Room.of(machine), offers(library, config), library
    return _printers[key]


def _bed(folder: Path) -> tuple[float, float, float] | None:
    """The printer's build volume, if there are settings to say what it is."""
    try:
        return _printer(folder)[0]
    except (ConfigError, PresetError):
        return None


def _printing(folder: Path) -> Printing:
    """What the settings say about colours. A design can be shown without any."""
    try:
        config = load_config(folder)
        return Printing.of(config, _printer(folder)[1])
    except (ConfigError, PresetError):
        return Printing()


def _design_of(request: dict) -> Path | None:
    """The design script a request is about, if it names one."""
    if isinstance(request.get("design"), str):
        return Path(request["design"])
    if isinstance(request.get("workdir"), str) and isinstance(request.get("name"), str):
        return Path(request["workdir"]) / "designs" / request["name"] / "part.py"
    return None


def _kind(error: Exception, script: Path | None) -> str:
    kind = getattr(error, "kind", None)
    if kind in KINDS:
        return kind
    if isinstance(error, SliceError):
        return "slice"
    return "build" if script and _design_frame(error, script) is not None else "internal"


def _was_refused(error: BaseException | None) -> bool:
    """Whether the app's sandbox is behind an error: it answers EPERM, and a host name has no address."""
    seen = []
    while isinstance(error, BaseException) and error not in seen:
        if isinstance(error, socket.gaierror) or (isinstance(error, OSError) and error.errno == errno.EPERM):
            return True
        seen.append(error)
        reason = getattr(error, "reason", None)  # urllib keeps the cause there
        error = reason if isinstance(reason, BaseException) else error.__cause__ or error.__context__
    return False


def _design_frame(error: Exception, script: Path) -> int | None:
    """Where in the traceback the design's own code starts, or None if the error did not come from it."""
    if isinstance(error, SyntaxError) and error.filename == str(script):
        return len(traceback.extract_tb(error.__traceback__))
    frames = traceback.extract_tb(error.__traceback__)
    return next((i for i, frame in enumerate(frames) if frame.filename == str(script)), None)


def _trace(error: Exception, script: Path | None) -> str:
    """The traceback from the design's code inwards, or else its last frames, kept short."""
    frames = traceback.extract_tb(error.__traceback__)
    first = _design_frame(error, script) if script else None
    if first is not None:
        frames = frames[first:]
        if len(frames) > TRACE_FRAMES:
            frames = frames[:2] + frames[2 - TRACE_FRAMES :]
    else:
        frames = frames[-TRACE_FRAMES:]
    return "".join(traceback.format_list(frames) + traceback.format_exception_only(error))


# ---------------------------------------------------------------- the loop


def answer(line: str) -> dict | None:
    """The reply to one request line, or None when the request is to quit."""
    request = None
    try:
        request = json.loads(line)
        if not isinstance(request, dict):
            raise RequestError("A request is one JSON object.")
        op = request.get("op")
        if op == "quit":
            return None
        if not isinstance(op, str) or op not in OPS:
            raise RequestError(f"There is no operation {op!r}.")
        reply = dict(OPS[op](request))
        reply["ok"] = True
    except json.JSONDecodeError as error:
        reply = {"ok": False, "error": f"The request is not JSON: {error}", "trace": "", "kind": "request"}
    except SystemExit:
        reply = {"ok": False, "error": "SystemExit: the design called exit().", "trace": "", "kind": "build"}
    except Exception as error:  # report it and keep serving
        script = _design_of(request) if isinstance(request, dict) else None
        kind = _kind(error, script)
        hint = SANDBOX_HINT if kind == "build" and _was_refused(error) else ""
        reply = {"ok": False, "error": f"{type(error).__name__}: {error}{hint}", "trace": _trace(error, script), "kind": kind}
    reply["id"] = request.get("id") if isinstance(request, dict) else None
    return reply


def encode(reply: dict) -> str:
    """One protocol line. A reply that JSON cannot carry becomes an error reply, so the stream stays whole."""
    try:
        return json.dumps(reply, default=_plain, allow_nan=False)
    except (TypeError, ValueError) as error:
        failed = {"ok": False, "error": f"The reply could not be written as JSON: {error}", "trace": "", "kind": "internal"}
        return json.dumps(failed | {"id": reply.get("id")})


def _plain(value):
    """Paths and numpy numbers, as JSON can carry them."""
    if isinstance(value, Path):
        return str(value)
    if hasattr(value, "item"):
        return value.item()
    raise TypeError(f"{type(value).__name__} is not something a reply can hold")


def _register_mesh_operations() -> None:
    """Mesh and project-file operations live in their own module, which adds itself to OPS."""
    if importlib.util.find_spec("threedpo.mesh_worker"):
        from . import mesh_worker

        mesh_worker.register(OPS, bed=_bed)


def main(out, requests) -> None:
    """Serve until told to quit. `requests` is where the requests come from, a line each, and `out` is where protocol lines go."""

    def send(reply: dict) -> None:
        out.write(encode(reply) + "\n")
        out.flush()

    _register_mesh_operations()
    # Without this the collection after each reply walks everything the imports made, which takes
    # as long as rebuilding the cable clip and holds up the next request.
    gc.freeze()
    send({"ready": True, "import_seconds": IMPORT_SECONDS, "protocol": PROTOCOL})
    for line in requests:
        if not line.strip():
            continue
        reply = answer(line)
        if reply is None:
            break
        send(reply)
        gc.collect()  # the kernel frees the previous build here, after the reply has gone
    gc.unfreeze()  # so the interpreter can tidy up as usual on the way out
