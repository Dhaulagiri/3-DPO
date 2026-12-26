"""Measure a mesh design, and change one by rewriting its part.py. Any design can be scaled.

A change is written as code, with its values in the parameters block. That makes it part of the
design's history like any other edit, and its values can be tweaked afterwards.
"""

import ast
import math
import re
import runpy
from dataclasses import dataclass
from pathlib import Path

import numpy as np

from . import resize
from .design import outer_size, refuse_if_too_big, run_design
from .mesh_import import triangles
from .meshdoc import Manifold, bounds, cylinder, is_mesh, size, tidy, whole
from .params import apply_overrides, extract

FLAT_MM = 0.01
MIN_OPENING_MM = 1.0
SAME_CENTRE_MM = 0.5
SAME_DIAMETER_MM = 0.2
SAME_SIZE_MM = 1e-3
LEAST_SIZE_MM = 1.0  # of the longest side: nothing smaller can be printed


class MeshEditError(Exception):
    def __init__(self, message: str, kind: str = "request"):
        super().__init__(message)
        self.kind = kind


def load_design(design: Path) -> Manifold:
    if not design.is_file():
        raise MeshEditError(f"There is no design at {design}.")
    try:
        part = runpy.run_path(str(design)).get("part")
    except (Exception, SystemExit) as problem:
        raise MeshEditError(f"{type(problem).__name__}: {problem}", "build") from problem
    if part is None:
        raise MeshEditError("The design does not assign `part`.", "build")
    part = whole(part)  # one in several colours is measured as one part
    if not is_mesh(part):
        raise MeshEditError("This design is not a mesh. Change its code or its parameters instead.")
    if part.is_empty():
        raise MeshEditError("The design makes no solid.", "build")
    return part


# ---------------------------------------------------------------- measuring


@dataclass
class Opening:
    axis: str
    centre: tuple[float, float, float]  # half way along
    diameter: float  # of the circle with the same area
    clear_diameter: float  # of the largest circle that fits all the way along
    length: float


def measure(part: Manifold) -> dict:
    return {
        "size": [tidy(v) for v in size(part)],
        "volume_mm3": round(part.volume(), 1),
        "triangles": part.num_tri(),
        "bodies": len(part.decompose()),
        "flat_bottom_area_mm2": round(_flat_bottom_area(part), 2),
        "openings": [
            {"axis": o.axis, "centre": [tidy(v) for v in o.centre], "diameter": tidy(o.diameter)} for o in find_openings(part)
        ],
    }


def _flat_bottom_area(part: Manifold) -> float:
    corners = triangles(part).astype(np.float64)
    resting = corners[(corners[:, :, 2] < bounds(part)[0][2] + FLAT_MM).all(axis=1)]
    normals = np.cross(resting[:, 1] - resting[:, 0], resting[:, 2] - resting[:, 0])
    return float(-normals[normals[:, 2] < 0, 2].sum() / 2)


def find_openings(part: Manifold) -> list[Opening]:
    """Circular openings along X, Y and Z, always in the same order for the same part."""
    found = []
    for turn, axis in enumerate("xyz", 1):
        # Bring the axis upright by renaming the axes in rotation: for x, (y, z, x).
        order = [turn % 3, (turn + 1) % 3, (turn + 2) % 3]
        upright = part.transform(np.eye(3, 4)[order])
        for circle, low, high in _Sections(upright).openings():
            centre = np.empty(3)
            centre[order] = (*circle.centre, (low + high) / 2)
            found.append(Opening(axis, tuple(centre), circle.diameter, circle.clear_diameter, high - low))
    return found


@dataclass
class _Circle:
    centre: tuple[float, float]
    diameter: float
    clear_diameter: float

    def continues(self, other: "_Circle") -> bool:
        return math.dist(self.centre, other.centre) < SAME_CENTRE_MM and abs(self.diameter - other.diameter) < SAME_DIAMETER_MM


class _Sections:
    """Horizontal cuts through a part, and the round holes in them."""

    def __init__(self, part: Manifold):
        self.part = part
        self.circles: dict[float, list[_Circle]] = {}
        low, high = bounds(part)
        self.low, self.high = low[2], high[2]
        # A few cuts spread over the height suit a sculpted shape. One made of flat steps also gets
        # a cut inside each step, so that a hole through a thin flange is not missed.
        levels = np.unique(np.round(np.asarray(part.to_mesh().vert_properties)[:, 2].astype(np.float64), 2))
        steps = sorted(((b - a, (a + b) / 2) for a, b in zip(levels, levels[1:]) if b - a > 0.2), reverse=True)[:40]
        spread = [self.low + f * (self.high - self.low) for f in (0.15, 0.3, 0.5, 0.7, 0.85)]
        self.heights = sorted({*spread, *(float(middle) for _, middle in steps)})

    def openings(self) -> list[tuple[_Circle, float, float]]:
        found: list[tuple[_Circle, float, float]] = []
        for index, height in enumerate(self.heights):
            for circle in self.at(height):
                if any(circle.continues(other) and low <= height <= high for other, low, high in found):
                    continue
                low, narrowest = self._follow(circle, self.heights[: index + 1][::-1], self.low)
                high, narrowest_up = self._follow(circle, self.heights[index:], self.high)
                clear = min(narrowest, narrowest_up)
                found.append((_Circle(circle.centre, circle.diameter, clear), low, high))
        return sorted(found, key=lambda f: (round(f[1], 2), *np.round(f[0].centre, 2), f[0].diameter))

    def _follow(self, circle: _Circle, heights: list[float], limit: float) -> tuple[float, float]:
        """How far the hole goes on from heights[0] towards the limit, and its tightest diameter."""
        reached, clear = heights[0], circle.clear_diameter
        for stop in (*heights[1:], limit):
            match = self._match(circle, stop) if stop != limit else None
            if match:
                reached, clear = stop, min(clear, match.clear_diameter)
                continue
            for _ in range(12):
                middle = (reached + stop) / 2
                match = self._match(circle, middle)
                if match:
                    reached, clear = middle, min(clear, match.clear_diameter)
                else:
                    stop = middle
            break
        return reached, clear

    def _match(self, circle: _Circle, height: float) -> _Circle | None:
        return next((c for c in self.at(height) if circle.continues(c)), None)

    def at(self, height: float) -> list[_Circle]:
        if height not in self.circles:
            loops = (_round_hole(np.asarray(loop)) for loop in self.part.slice(height).to_polygons())
            self.circles[height] = [circle for circle in loops if circle]
        return self.circles[height]


def _round_hole(loop: np.ndarray) -> _Circle | None:
    if len(loop) < 8:
        return None
    ends = np.roll(loop, -1, axis=0)
    cross = loop[:, 0] * ends[:, 1] - ends[:, 0] * loop[:, 1]
    signed = cross.sum() / 2
    if signed >= 0:  # outlines run anticlockwise, holes clockwise
        return None
    centre = ((loop + ends) * cross[:, None]).sum(axis=0) / (6 * signed)
    edges = ends - loop
    lengths = np.linalg.norm(edges, axis=1)
    radii = np.linalg.norm(loop - centre, axis=1)
    diameter = 2 * math.sqrt(-signed / math.pi)
    roundness = 4 * math.pi * -signed / lengths.sum() ** 2
    if diameter < MIN_OPENING_MM or roundness < 0.97 or radii.std() / radii.mean() > 0.03:
        return None
    real = lengths > 1e-6
    offset = centre - loop[real]
    to_edges = np.abs(edges[real][:, 0] * offset[:, 1] - edges[real][:, 1] * offset[:, 0]) / lengths[real]
    return _Circle((float(centre[0]), float(centre[1])), diameter, 2 * float(to_edges.min()))


# ---------------------------------------------------------------- changing


def scale(
    design: Path,
    factor: float | None = None,
    longest_mm: float | None = None,
    side: str | None = None,
    length_mm: float | None = None,
    bed: tuple[float, float, float] | None = None,
) -> str | None:
    """Scale a design evenly: by a factor, to a longest side, or until its `side` ("x", "y" or "z")
    is `length_mm`. A design that already ends with such a step has that step's value changed.

    Returns a line for the transcript, or None if the part already has that size. A size that does
    not fit `bed`, the printer's build volume, even in pieces is refused before anything is written."""
    if (side is None) != (length_mm is None) or [factor, longest_mm, side].count(None) != 2:
        raise MeshEditError("Give a factor, a longest side, or one side and its length.")
    if side is not None and side not in ("x", "y", "z"):
        raise MeshEditError("side must be x, y or z.")
    if factor is not None:
        factor = _number(factor, "factor", above=0)
    longest = None if longest_mm is None else _number(longest_mm, "longest_mm", above=0)
    length = None if length_mm is None else _number(length_mm, "length_mm", above=0)

    now = outer_size(_run(design))
    if longest is not None:
        factor = longest / max(now)
    elif length is not None:
        factor = length / now["xyz".index(side)]
    if abs(factor - 1) * max(now) < SAME_SIZE_MM:
        return None
    new = [v * factor for v in now]
    if max(new) < LEAST_SIZE_MM:
        raise MeshEditError("That is too small to print.")
    if bed is not None:
        refuse_if_too_big(new, bed)

    if (step := _last_scaling(design.read_text())) is not None:
        name, value, is_percent = step
        value = round(value * factor, 4) if is_percent else max(new)
        design.write_text(apply_overrides(design.read_text(), {name: value}))
    elif "load_mesh" not in design.read_text():  # designed here, in CAD or as a sculpture
        _add_step(
            design,
            values=[(resize.PERCENT, round(factor * 100, 4), "% of the size the other lengths give")],
            step=f"part = resize.scaled(part, {{{resize.PERCENT}}} / 100)",
            expect=("resize.scaled_expect", f"{{{resize.PERCENT}}} / 100"),
            note="The user resized the finished object. Every length above is multiplied by this percentage, so\n"
            "# divide by it for a length they name. Keep this step last, and make other changes above it.",
            module="resize",
            # Names that EXPECT is written with can have another value by the end of a model.
            moves_expect=False,
        )
    elif longest is not None:
        _add_step(
            design,
            values=[("LONGEST_SIDE", longest, "mm")],
            step="part = meshdoc.scaled_to(part, {LONGEST_SIDE})",
            expect=("meshdoc.scaled_to_expect", "{LONGEST_SIDE}"),
            note="Scale the part so that its longest side has this length.",
        )
    else:
        _add_step(
            design,
            values=[("SCALE_PERCENT", round(factor * 100, 4), "% of the size before this step")],
            step="part = meshdoc.scaled(part, {SCALE_PERCENT} / 100)",
            expect=("meshdoc.scaled_expect", "{SCALE_PERCENT} / 100"),
            note="Scale the part.",
        )
    if longest is not None:
        return f"Scaled to {longest:g} mm on the longest side."
    if length is not None:
        return f"Resized to {' x '.join(f'{v:.2f}' for v in new)} mm."
    return f"Scaled to {round(factor * 100, 4):g}%."


def _run(design: Path):
    """A design's shape, CAD or mesh, as `run_design` gives it."""
    if not design.is_file():
        raise MeshEditError(f"There is no design at {design}.")
    try:
        return run_design(design)[0]
    except (Exception, SystemExit) as problem:
        raise MeshEditError(f"{type(problem).__name__}: {problem}", "build") from problem


SCALING = re.compile(r"part = (?:meshdoc|resize)\.scaled\(part, (\w+) / 100\)|part = meshdoc\.scaled_to\(part, (\w+)\)")
SCALING_EXPECT = re.compile(r"(?s)EXPECT = (?:meshdoc|resize)\.scaled(?:_to)?_expect\(.*, (\w+)(?: / 100)?\)")


def _last_scaling(source: str) -> tuple[str, float, bool] | None:
    """The parameter, its value and whether it is a percentage, if the last thing a design does to
    its part is a scaling step as `scale` writes it, whose value nothing else uses."""
    body = ast.parse(source).body

    def about(name: str) -> list[ast.stmt]:
        return [node for node in body if any(isinstance(inner, ast.Name) and inner.id == name for inner in ast.walk(node))]

    steps, expects = about("part"), about("EXPECT")
    found = SCALING.fullmatch(ast.unparse(steps[-1])) if steps else None
    if found is None:
        return None
    name = found[1] or found[2]
    allowed = [steps[-1]]
    if expects:
        follows = SCALING_EXPECT.fullmatch(ast.unparse(expects[-1]))
        if follows is None or follows[1] != name:
            return None
        allowed.append(expects[-1])
    param = next((p for p in extract(source) if p.name == name and not p.derived and p.type in ("int", "float")), None)
    if param is None or any(node not in allowed and node.lineno != param.line for node in about(name)):
        return None
    return name, float(param.value), found[1] is not None


def add_base(design: Path, thickness: float, margin: float = 0.0) -> str:
    thickness = _number(thickness, "thickness", above=0)
    margin = _number(margin, "margin")
    if margin < 0:
        raise MeshEditError("margin cannot be negative.")
    load_design(design)
    _add_step(
        design,
        values=[("BASE_THICKNESS", thickness, "mm"), ("BASE_MARGIN", margin, "mm beyond the part's footprint")],
        step="{without_base} = part\npart = meshdoc.with_base({without_base}, {BASE_THICKNESS}, {BASE_MARGIN})",
        expect=("meshdoc.with_base_expect", "{without_base}, {BASE_THICKNESS}, {BASE_MARGIN}"),
        note="Join a slab under the part.",
    )
    return f"Added a {thickness:g} mm base." if not margin else f"Added a {thickness:g} mm base, {margin:g} mm wider all round."


PEG_PART = '''"""A peg for the {diameter:g} mm opening along {axis} at ({centre}) in the imported mesh.

It is a part of its own, to be pushed into that opening. The mesh is still in source.stl.
"""

from build123d import *

# --- parameters (mm) ---
OPENING_DIAMETER = {clear}  # mm, the largest circle that fits through the opening as measured
CLEARANCE = {clearance}  # mm, taken off the diameter
PEG_LENGTH = {length}  # mm, as deep as the opening is round

PEG_DIAMETER = OPENING_DIAMETER - CLEARANCE

# What the finished part must measure.
volume = 3.1416 * PEG_DIAMETER**2 / 4 * PEG_LENGTH
EXPECT = {{
    "size": (PEG_DIAMETER, PEG_DIAMETER, PEG_LENGTH),
    "volume": (0.99 * volume, 1.01 * volume),
}}

# --- model: the peg stands upright on the bed ---
part = Pos(0, 0, PEG_LENGTH / 2) * Cylinder(PEG_DIAMETER / 2, PEG_LENGTH)
'''


def fit_to(design: Path, opening: int, clearance: float) -> str:
    """Make the design a peg for one of the openings that `measure` lists."""
    clearance = _number(clearance, "clearance")
    if clearance < 0:
        raise MeshEditError("clearance cannot be negative.")
    part = load_design(design)
    openings = find_openings(part)
    if isinstance(opening, bool) or not isinstance(opening, int) or not 0 <= opening < len(openings):
        raise MeshEditError(f"There is no opening {opening}. The part has {len(openings)}, counted from 0.")
    chosen = openings[opening]
    clear, length = math.floor(chosen.clear_diameter * 1000) / 1000, tidy(chosen.length)
    diameter = clear - clearance
    if diameter <= 0:
        raise MeshEditError(f"A clearance of {clearance:g} mm leaves nothing of a {chosen.diameter:.2f} mm opening.")
    if not _can_enter(part, chosen, diameter):
        raise MeshEditError("Nothing can be pushed into that opening: it is closed off, or narrower at both ends.")
    design.write_text(
        PEG_PART.format(
            diameter=round(chosen.diameter, 2),
            axis=chosen.axis,
            centre=", ".join(f"{tidy(v):g}" for v in chosen.centre),
            clear=clear,
            clearance=clearance,
            length=length,
        )
    )
    return f"Made a {diameter:.2f} mm peg, {length:.1f} mm long, for the {chosen.diameter:.2f} mm opening."


def _can_enter(part: Manifold, opening: Opening, diameter: float) -> bool:
    """Whether a straight peg can reach the opening from outside, from one end or the other."""
    reach = 2 * sum(size(part))
    peg = cylinder(diameter / 2, reach)
    turns = {"x": (0, 90, 0), "y": (-90, 0, 0), "z": (0, 0, 0)}[opening.axis]
    back = {"x": (0, -90, 0), "y": (90, 0, 0), "z": (180, 0, 0)}[opening.axis]
    return any((peg.rotate(turn).translate(opening.centre) ^ part).volume() < 1e-3 for turn in (turns, back))


def _number(value, name: str, above: float | None = None) -> float:
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value):
        raise MeshEditError(f"{name} must be a number.")
    if above is not None and value <= above:
        raise MeshEditError(f"{name} must be more than {above:g}.")
    return float(value)


# ---------------------------------------------------------------- rewriting part.py


def _add_step(design: Path, **step) -> None:
    design.write_text(add_step(design.read_text(), **step))


def add_step(
    source: str,
    values: list[tuple[str, float, str]],
    step: str,
    expect: tuple[str, str],
    note: str,
    module: str = "meshdoc",
    moves_expect: bool = True,
) -> str:
    """Add a modelling step to the end of a design's code, whoever wrote what is there.

    `values` become parameters: name, value and comment. `expect` is the function that brings
    EXPECT up to date, and its arguments after the old one. In code, {NAME} stands for a name of
    this step's own, which is numbered if the design already uses it. `module` is the toolkit's
    module that the step uses. `moves_expect` rewrites a plain EXPECT as one expression at the end,
    where it can be; otherwise the old one stays in its place and is brought up to date there."""
    tree = ast.parse(source)
    taken = {node.id for node in ast.walk(tree) if isinstance(node, ast.Name)}
    wanted = set(re.findall(r"\{(\w+)\}", step + expect[1]))
    suffixes = ("" if n == 1 else f"_{n}" for n in range(1, len(taken) + 2))
    suffix = next(s for s in suffixes if not any(name + s in taken for name in wanted))
    names = {name: name + suffix for name in wanted}

    lines: list[str | None] = [*source.splitlines()]
    ending = [f"# {note}", *step.format(**names).splitlines(), ""]
    if "EXPECT" in taken:
        old = "EXPECT"
        if moves_expect and (moved := _movable_expect(tree, lines)):
            old = ast.get_source_segment(source, moved.value)
            start = moved.lineno - 1
            while start and lines[start - 1].startswith("#") and not _is_heading(lines[start - 1]):
                start -= 1
            ending += lines[start : moved.lineno - 1]
            while start and not lines[start - 1].strip():
                start -= 1
            lines[start : moved.end_lineno] = [None] * (moved.end_lineno - start)  # keeps the line numbers
        ending += [f"EXPECT = {expect[0]}(", *(f"    {line}" for line in f"{old},".splitlines()), f"    {expect[1].format(**names)},", ")"]

    inserts = [_parameters_place(tree, lines, [f"{names[name]} = {value!r}  # {hint}" for name, value, hint in values])]
    if not _imports(tree, module):
        inserts.append((_after_imports(tree), [f"from threedpo import {module}"]))
    for place, new in sorted(inserts, key=lambda insert: insert[0], reverse=True):
        lines[place:place] = new
    kept = "\n".join(line for line in lines if line is not None).rstrip()
    result = kept + "\n\n" + "\n".join(ending).rstrip() + "\n"
    ast.parse(result)
    return result


def _is_heading(line: str) -> bool:
    return bool(re.match(r"#\s*-{2,}", line))


def _movable_expect(tree: ast.Module, lines: list[str]) -> ast.Assign | None:
    """The one plain `EXPECT = ...` of a design, if it can be moved to the end unharmed. It has to
    be there to follow the new step, and as one expression it shows that it uses the parameters."""
    uses = [node for node in ast.walk(tree) if isinstance(node, ast.Name) and node.id == "EXPECT"]
    found = [node for node in tree.body if isinstance(node, ast.Assign) and node.targets == uses]
    if len(found) != 1 or found[0].col_offset:
        return None
    last_line = lines[found[0].end_lineno - 1]
    after = last_line.encode()[found[0].end_col_offset :].decode().strip()
    reads_part = any(isinstance(node, ast.Name) and node.id == "part" for node in ast.walk(found[0].value))
    return None if reads_part or (after and not after.startswith("#")) else found[0]


def _parameters_place(tree: ast.Module, lines: list[str | None], new: list[str]) -> tuple[int, list[str]]:
    heading = next((i for i, line in enumerate(lines) if line and re.match(r"#\s*-{2,}\s*parameters", line, re.IGNORECASE)), None)
    if heading is None:
        return _after_imports(tree), ["", "# --- parameters (mm) ---", *new]
    end = heading + 1
    while end < len(lines) and lines[end] is not None and lines[end].strip():
        end += 1
    return end, new


def _after_imports(tree: ast.Module) -> int:
    place = 0
    for index, node in enumerate(tree.body):
        docstring = index == 0 and isinstance(node, ast.Expr) and isinstance(node.value, ast.Constant)
        if docstring or isinstance(node, (ast.Import, ast.ImportFrom)):
            place = node.end_lineno
        else:
            break
    return place


def _imports(tree: ast.Module, module: str) -> bool:
    return any(
        isinstance(node, ast.ImportFrom) and node.module == "threedpo" and any(a.name == module and not a.asname for a in node.names)
        for node in tree.body
    )
