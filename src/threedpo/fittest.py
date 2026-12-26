"""A fit test piece: a small print that tries one fit of a design at several clearances.

Only the design's code knows where its parts meet, so whoever writes the design writes `fit_test.py`
beside `part.py`, with the least of it that has the same fit:

    from build123d import *
    from threedpo import fittest

    CLEARANCE = "LID_CLEARANCE"  # the parameter of part.py that is tried
    HOW = "Press the loose lid into each box."  # what the user does with it

    def piece(clearance):  # the side the clearance changes, printed once for each clearance
        lid, box = fittest.design(LENGTH=20, WIDTH=20, HEIGHT=8, LID_CLEARANCE=clearance).part.solids().sort_by(Axis.X)
        return box

    def mate():  # the other side, printed once and tried in every piece
        return fittest.design(LENGTH=20, WIDTH=20, HEIGHT=8).part.solids().sort_by(Axis.X)[0]

The rest is done here: which clearances are tried, a rail along the front (-Y) that holds the pieces
in order, and raised dots on it that number them from the left, one dot for the tightest. Everything
made from it goes to `out/fit-test/`. Neither `part.py` nor anything built from it is touched.
"""

import json
import re
import traceback
from collections.abc import Callable
from contextlib import chdir
from dataclasses import asdict, dataclass
from pathlib import Path
from types import SimpleNamespace

import trimesh
from build123d import Box, Compound, Cylinder, Pos, export_stl

from . import viewport
from .checks import Check, DesignError
from .design import STL_ANGULAR_TOLERANCE_RAD, STL_TOLERANCE_MM, check, is_mesh, fits, measure, outer_size, run_design
from .params import extract
from .render import render

SCRIPT = "fit_test.py"
FOLDER = "fit-test"  # in the design's `out`
CLEARANCE_NAME = re.compile(r"([A-Z0-9_]*_)?CLEARANCE")
PIECES = 5
STEP_MM, WIDE_STEP_MM = 0.05, 0.1  # between two pieces, and from WIDE_FROM_MM up
WIDE_FROM_MM = 0.5
MOST_MM = 10.0  # a gap wider than this is no fit
LONG_MINUTES = 30  # a test piece that takes longer is hardly worth printing first
USUAL_HOW = "Try the loose part in each place on the strip, starting at one dot."
HOW_LIMIT = 200

GAP_MM = 3.0
RAIL_DEPTH_MM, RAIL_HEIGHT_MM = 5.0, 1.2
RAIL_JOIN_MM = 0.6  # how far the rail reaches into a piece, less than the thinnest wall
DOT_MM, DOT_HEIGHT_MM, DOT_PITCH_MM = 2.0, 0.8, 3.2


@dataclass
class FitTest:
    parameter: str
    clearances: list[float]  # mm, by the number of dots: the first has one
    how: str
    size: tuple[float, float, float]
    checks: list[Check]
    stl: Path
    preview: Path | None = None

    @property
    def failed(self) -> bool:
        return any(check.status == "fail" for check in self.checks)


def design(**values) -> SimpleNamespace:
    """part.py run with some of its parameters set to other values, and everything it names: `.part`, `.WALL`.

    Nothing in part.py changes. Smaller outer sizes with the same walls make a small sample with the same fit.
    """
    part, namespace = run_design(Path("part.py").resolve(), values)
    return SimpleNamespace(**{name: value for name, value in namespace.items() if not name.startswith("__")} | {"part": part})


def steps(around: float) -> list[float]:
    """The clearances to try, in mm, with `around` in the middle unless that would go below none at all."""
    step = STEP_MM if around < WIDE_FROM_MM else WIDE_STEP_MM
    first = max(around - PIECES // 2 * step, 0)
    return [round(first + number * step, 3) for number in range(PIECES)]


def row(piece: Callable, clearances: list[float], mate=None) -> Compound:
    """One piece for each clearance, in order on a rail with its dots, and the loose mate behind them."""
    pieces = [_standing(piece(clearance), f"piece({clearance})") for clearance in clearances]
    if len({(round(p.volume, 3), *(round(v, 4) for v in outer_size(p))) for p in pieces}) < len(pieces):
        raise DesignError("piece(clearance) gives the same shape for different clearances, so there is nothing to try.")
    loose = None if mate is None else _standing(mate, "mate()")
    # Room for the mate to go onto a piece without meeting the next one.
    room = 0 if loose is None else outer_size(loose)[0]
    shapes, x, depth = [], 0.0, 0.0
    for dots, shape in enumerate(pieces, 1):
        width, deep, _ = outer_size(shape)
        place = max(width, room, (dots - 1) * DOT_PITCH_MM + DOT_MM)
        middle = x + place / 2
        shapes.append(Pos(middle, 0, 0) * shape)
        for dot in range(dots):
            at = middle + (dot - (dots - 1) / 2) * DOT_PITCH_MM
            tall = RAIL_HEIGHT_MM + DOT_HEIGHT_MM
            shapes.append(Pos(at, -RAIL_DEPTH_MM / 2, tall / 2) * Cylinder(DOT_MM / 2, tall))
        x += place + GAP_MM
        depth = max(depth, deep)
    length, across = x - GAP_MM, RAIL_DEPTH_MM + RAIL_JOIN_MM
    strip = (Pos(length / 2, across / 2 - RAIL_DEPTH_MM, RAIL_HEIGHT_MM / 2) * Box(length, across, RAIL_HEIGHT_MM)).fuse(*shapes)
    solids = list(strip.solids())
    if len(solids) != 1:
        raise DesignError("The pieces do not all join the rail along their front. Each has to be one solid that reaches its frontmost edge (-Y) on the bed.")
    if loose is not None:
        solids += (Pos(length / 2, depth + GAP_MM, 0) * loose).solids()
    return Compound(solids)


def build(script: Path, out: Path, bed, supports: str = "none", around: float | None = None, mesh_out: Path | None = None, draw: bool = True) -> FitTest:
    """Make the test piece of the design whose `part.py` is `script`, and export, check and draw it in `out`/fit-test.

    `around` is the clearance in the middle, or the design's own if it is left out.
    """
    code = script.with_name(SCRIPT)
    if not code.is_file():
        raise DesignError(f"There is no {SCRIPT} beside {script.name} yet, so nothing says where the fit is.")
    with chdir(script.parent):
        namespace = _run(code, lambda: _exec(code))
        parameter = _parameter(script, namespace.get("CLEARANCE"))
        clearances = steps(parameter.value if around is None else around)
        piece, mate = namespace.get("piece"), namespace.get("mate")
        if not callable(piece):
            raise DesignError(f"{SCRIPT} has to define piece(clearance).")
        part = _run(code, lambda: row(piece, clearances, mate() if callable(mate) else mate))
    if not fits(outer_size(part), bed):
        raise DesignError("The test piece is too big for the printer’s bed. Make each piece smaller.")

    folder = out / FOLDER
    folder.mkdir(parents=True, exist_ok=True)
    if mesh_out:  # before the STL, as in `design.build`
        viewport.write_cad(part, mesh_out, str(code))
    stl = folder / "part.stl"
    export_stl(part, stl, tolerance=STL_TOLERANCE_MM, angular_tolerance=STL_ANGULAR_TOLERANCE_RAD)
    measured = measure(part)
    found = check(part, trimesh.load_mesh(stl), {"solids": measured[2]}, bed, measured, supports)
    how = str(namespace.get("HOW") or USUAL_HOW).strip()[:HOW_LIMIT]
    result = FitTest(
        parameter.name, clearances, how, tuple(round(v, 3) for v in measured[0]),
        [one for one in found if one.name not in ("size", "volume")], stl,
    )  # fmt: skip
    if draw:
        result.preview = render(part, f"{script.parent.name}: fit test piece", folder / "preview.png")
    (folder / "report.json").write_text(json.dumps(asdict(result) | {"stl": str(stl), "preview": str(result.preview or "")}, indent=2))
    return result


def tried(out: Path) -> tuple[str, list[float]]:
    """The parameter and the clearances of the test piece that was built last."""
    report = out / FOLDER / "report.json"
    if not report.is_file():
        raise DesignError("There is no fit test piece of this design yet.")
    found = json.loads(report.read_text())
    return found["parameter"], found["clearances"]


def sliced_name(name: str) -> str:
    """What the sliced file and its job in Bambu Connect are called, so that neither passes for the design's."""
    return f"{name}-fit-test"


def _parameter(script: Path, name):
    if not isinstance(name, str) or not CLEARANCE_NAME.fullmatch(name):
        raise DesignError(f'{SCRIPT} has to name the parameter it tries, such as CLEARANCE = "LID_CLEARANCE".')
    found = next((p for p in extract(script.read_text()) if p.name == name and not p.derived), None)
    if found is None or found.type not in ("int", "float") or found.unit not in (None, "mm"):
        raise DesignError(f"The design has no length called {name} to try.")
    return found


def _standing(shape, name: str):
    """The shape on the bed, its front at y = 0 and its middle at x = 0."""
    shape = getattr(shape, "part", shape)  # a BuildPart context as well
    if shape is None or is_mesh(shape) or not hasattr(shape, "solids") or not shape.solids():
        raise DesignError(f"{name} has to return a build123d solid.")
    box = shape.bounding_box()
    return Pos(-(box.min.X + box.max.X) / 2, -box.min.Y, -box.min.Z) * shape


def _exec(code: Path) -> dict:
    namespace = {"__name__": "<run_path>", "__file__": str(code)}
    exec(compile(code.read_text(), str(code), "exec"), namespace)
    return namespace


def _run(code: Path, work: Callable):
    """What the script's own code raises, as an error that says which line of it."""
    try:
        return work()
    except DesignError:
        raise
    except Exception as error:
        lines = [frame.lineno for frame in traceback.extract_tb(error.__traceback__) if frame.filename == str(code)]
        line = lines[-1] if lines else getattr(error, "lineno", None)
        raise DesignError(f"{SCRIPT}{f', line {line}' if line else ''}: {type(error).__name__}: {error}") from error
