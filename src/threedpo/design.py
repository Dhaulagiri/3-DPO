"""Run a design script, export it, and check that the result is what was asked for."""

import json
import math
import os
import time
from dataclasses import asdict, dataclass, field
from pathlib import Path

import numpy as np
import trimesh
from build123d import Pos, export_step, export_stl

from . import viewport
from .bodies import Printing, assign, bodies_of, check_bodies, joined, mesh_bodies, save, saved
from .checks import Check, DesignError, passed
from .colourcost import check_cost, colour_cost
from .front import front_of
from .params import apply_overrides

OVERHANG_LIMIT_DEG = 45
OVERHANG_WARN_MM2 = 25
SIZE_TOLERANCE_MM = 0.1
STL_TOLERANCE_MM = 0.01
STL_ANGULAR_TOLERANCE_RAD = 0.1
VIEWPORT_NAME = "part.pkvm"
MOST_PIECES = 24  # that an object too big for the printer can be split into, by `split.py`


@dataclass
class BuildResult:
    name: str
    size: tuple[float, float, float]
    volume_mm3: float
    solids: int
    triangles: int
    checks: list[Check]
    stl: Path
    step: Path | None  # a mesh design has no STEP file
    faces: int  # of the viewport mesh
    viewport_triangles: int
    bodies: list[dict] = field(default_factory=list)  # of a design in several colours, and the
    filaments: list[dict] = field(default_factory=list)  # filaments, both as `bodies.assign` has them
    colour_cost: dict | None = None  # of a design in several colours, as `colourcost.ColourCost` has it
    front: str | None = None  # the side the design marks as its front, such as "-Y"
    seconds: dict[str, float] = field(default_factory=dict)

    @property
    def failed(self) -> bool:
        return any(check.status == "fail" for check in self.checks)


def run_design(script: Path, overrides: dict | None = None) -> tuple[object, dict]:
    """Run a design script and return its shape and its namespace.

    `overrides` replaces parameter values for this run only; the file is not changed. The shape is
    a build123d part, or for a mesh design a trimesh mesh. Whatever the script raises comes straight
    out; a script that runs but leaves no shape raises DesignError.
    """
    if not script.is_file():
        raise DesignError(f"No design script at {script}.")
    source = script.read_text()
    if overrides:
        source = apply_overrides(source, overrides)
    namespace = {"__name__": "<run_path>", "__file__": str(script)}
    code = compile(source, str(script), "exec")
    here = Path.cwd()
    os.chdir(script.parent)  # a mesh design loads its source file by relative path
    try:
        exec(code, namespace)
    finally:
        os.chdir(here)

    part = namespace.get("part")
    if part is None:
        raise DesignError(f"{script} must assign the finished shape to `part`.")
    part = getattr(part, "part", part)  # accept a BuildPart context as well
    if type(part).__module__ == "threedpo.meshdoc":  # Bodies, without loading the mesh kernel for a CAD design
        # A mesh design in several colours: the checks of the whole part measure the bodies joined.
        bodies = mesh_bodies(part)
        part = as_trimesh(part.whole)
        part.colour_bodies = bodies  # not in `metadata`, which trimesh copies with the mesh
    if is_mesh(part):
        part = as_trimesh(part)
        empty = len(part.faces) == 0
    else:
        empty = not hasattr(part, "faces") or not part.faces()
    if empty:
        raise DesignError("The design made no solid.")
    return part, namespace


def is_mesh(part) -> bool:
    """True for a mesh design's shape: a manifold3d or trimesh object, which has no CAD faces."""
    return type(part).__module__.startswith(("manifold3d", "trimesh"))


def as_trimesh(part) -> trimesh.Trimesh:
    if isinstance(part, trimesh.Trimesh):
        return part
    mesh = part.to_mesh()
    return trimesh.Trimesh(vertices=np.asarray(mesh.vert_properties)[:, :3], faces=np.asarray(mesh.tri_verts), process=True)


def build(
    script: Path,
    out_dir: Path,
    bed: tuple[float, float, float],
    overrides: dict | None = None,
    mesh_out: Path | None = None,
    supports: str = "none",
    printing: Printing = Printing(),
    designers: bool = False,
) -> tuple[BuildResult, object]:
    """Run the design, export it, write the viewport mesh and check the result.

    The command line and the app's worker both build through here. `mesh_out` is where the viewport
    mesh goes; by default it is VIEWPORT_NAME beside the other outputs. `supports` is what the part will be
    sliced with, which decides whether an overhang is a problem, and `printing` what there is to
    print the bodies of a design in several colours with. `designers` says the supports are those of
    an imported project's designer, which the user changes only by slicing with 3-DPO's own settings.
    """
    seconds = {}
    started = time.perf_counter()
    part, namespace = run_design(script, overrides)
    seconds["exec"] = time.perf_counter() - started
    refuse_if_too_big(outer_size(part), bed)
    front = front_of(namespace)
    bodies = bodies_of(part)
    listed, filaments = assign(bodies, printing)
    cost = colour_cost(bodies, listed, printing.layer, out_dir)
    expect = namespace.get("EXPECT", {})
    out_dir.mkdir(parents=True, exist_ok=True)
    stl = out_dir / "part.stl"
    mesh_out = mesh_out or out_dir / VIEWPORT_NAME

    # The viewport mesh is written before the STL: the kernel keeps the finest tessellation it
    # has made, so the other order would give the 3D view the STL's much denser mesh.
    started = time.perf_counter()
    if is_mesh(part):
        faces, viewport_triangles = viewport.write_mesh(part, mesh_out, str(script), front, bodies, listed)
    else:
        faces, viewport_triangles = viewport.write_cad(part, mesh_out, str(script), bodies, listed, front)
    seconds["viewport_mesh"] = time.perf_counter() - started

    started = time.perf_counter()
    bed_z = part.bounds[0][2] if is_mesh(part) else part.bounding_box().min.Z
    save(out_dir, bodies, bed_z, STL_TOLERANCE_MM, STL_ANGULAR_TOLERANCE_RAD)
    if is_mesh(part):
        step = None
        whole = joined(bodies) if bodies else None
        mesh = part.copy()
        mesh.apply_translation((0, 0, -mesh.bounds[0][2]))
        mesh.export(stl)
    else:
        step = out_dir / "part.step"
        export_step(part, step)
        whole = joined(bodies) if bodies else part
        on_bed = Pos(0, 0, -bed_z) * whole
        export_stl(on_bed, stl, tolerance=STL_TOLERANCE_MM, angular_tolerance=STL_ANGULAR_TOLERANCE_RAD)
        mesh = trimesh.load_mesh(stl)
    seconds["export"] = time.perf_counter() - started

    started = time.perf_counter()
    size, volume, solids = measured = measure(part)
    checks = check(part, mesh, expect, bed, measured, supports, designers)
    if bodies:
        in_parts = f"{solids} solid(s) in {len(bodies)} bodies"
        checks[0] = _bodies_check(bodies)
        checks[1] = _solids_check(solids, expect["solids"]) if "solids" in expect else Check("solid count", "ok", in_parts)
        checks = [_closed_check(out_dir) if check.name == "watertight mesh" else check for check in checks]
        checks[2:2] = [*check_bodies(bodies, whole, printing), check_cost(cost)]
    seconds["checks"] = time.perf_counter() - started

    result = BuildResult(
        name=script.parent.name,
        size=tuple(round(v, 3) for v in size),
        volume_mm3=round(volume, 1),
        solids=solids,
        triangles=len(mesh.faces),
        checks=checks,
        stl=stl,
        step=step,
        faces=faces,
        viewport_triangles=viewport_triangles,
        bodies=listed,
        filaments=filaments,
        colour_cost=cost.as_json() if cost else None,
        front=front,
        seconds=seconds,
    )
    report = asdict(result) | {"stl": str(stl), "step": str(step) if step else None}
    del report["seconds"]  # the report says what was built, and is the same for the same design
    (out_dir / "report.json").write_text(json.dumps(report, indent=2))
    return result, part


def outer_size(part) -> tuple[float, float, float]:
    if is_mesh(part):
        return tuple(float(v) for v in part.extents)
    size = part.bounding_box().size
    return size.X, size.Y, size.Z


def measure(part) -> tuple[tuple[float, float, float], float, int]:
    """(size, volume, number of solids) of a build123d part or a mesh design's mesh."""
    if is_mesh(part):
        bodies = trimesh.graph.connected_components(part.face_adjacency, nodes=np.arange(len(part.faces)))
        return outer_size(part), float(part.volume), len(bodies)
    return outer_size(part), part.volume, len(part.solids())


def check(
    part, mesh, expect: dict, bed: tuple[float, float, float], measured: tuple | None = None, supports: str = "none", designers: bool = False
) -> list[Check]:
    """Every check on a built part, in the order they are reported.

    `part` is what the design made: a build123d part, or a mesh for a mesh design. `mesh` is that
    part as a trimesh mesh standing on the bed, which is what gets sliced. It can be one loaded from
    the exported STL or one still in memory. `measured` saves measuring the part again.
    """
    size, volume, solids = measured or measure(part)
    if is_mesh(part):
        valid = passed(bool(part.is_volume), "valid solid", "the mesh is a closed, consistent volume", "the mesh is not a closed volume")
    else:
        valid = passed(part.is_valid, "valid solid", "geometry kernel reports a valid shape", "the shape is invalid")
    return [
        valid,
        _solids_check(solids, expect.get("solids", 1)),
        _size_check(size, expect),
        _volume_check(volume, expect),
        _fits_check(size, bed),
        *_mesh_checks(mesh, volume, supports, designers),
    ]


def _bodies_check(bodies: list) -> Check:
    broken = " and ".join(f"“{body.label}”" for body in bodies if not body.is_valid)
    return passed(not broken, "valid solid", "geometry kernel reports a valid shape for every body", f"the shape of {broken} is invalid")


def _closed_check(out_dir: Path) -> Check:
    """Of the bodies' own meshes, since those are what gets sliced."""
    open_ones = [body.label for body in saved(out_dir) if not trimesh.Trimesh(*body.mesh(), process=False).is_watertight]
    names = " and ".join(f"“{label}”" for label in dict.fromkeys(open_ones))
    return passed(not open_ones, "watertight mesh", "the exported mesh of every body is closed", f"the exported mesh of {names} has open edges")


def _solids_check(found: int, wanted: int) -> Check:
    return passed(found == wanted, "solid count", f"{found} solid(s)", f"{found} solid(s), expected {wanted}")


def _size_check(size, expect) -> Check:
    if "size" not in expect:
        return Check("size", "warn", "the design gives no expected size, so it is unchecked")
    tolerance = expect.get("tolerance", SIZE_TOLERANCE_MM)
    wanted = expect["size"]
    off = [axis for axis, got, want in zip("XYZ", size, wanted) if abs(got - want) > tolerance]
    got_text = " x ".join(f"{v:.2f}" for v in size)
    want_text = " x ".join(f"{v:.2f}" for v in wanted)
    if off:
        return Check("size", "fail", f"{got_text} mm, expected {want_text} mm (off in {', '.join(off)})")
    return Check("size", "ok", f"{got_text} mm, as the design expects")


def _volume_check(volume: float, expect) -> Check:
    if "volume" not in expect:
        return Check("volume", "warn", f"{volume:.0f} mm3; the design gives no expected volume, so it is unchecked")
    low, high = expect["volume"]
    if low <= volume <= high:
        return Check("volume", "ok", f"{volume:.0f} mm3 is within the estimated {low:.0f}-{high:.0f} mm3")
    return Check("volume", "fail", f"{volume:.0f} mm3 is outside the estimated {low:.0f}-{high:.0f} mm3")


def fits(size, bed) -> bool:
    # The part may be turned a quarter turn on the plate, so compare sorted footprints.
    fits_flat = all(a <= b for a, b in zip(sorted(size[:2]), sorted(bed[:2])))
    return fits_flat and size[2] <= bed[2]


def refuse_if_too_big(size, bed) -> None:
    """A part that does not fit on the printer's plate is built, fails the check `fits printer`, and can be
    split into pieces that do. One that would take more pieces than that is not built at all: the app
    keeps the last part, and says why."""
    if parts_needed(size, bed) > MOST_PIECES:
        raise DesignError(
            f"The part would be {_mm(size)} mm, too big for the printer’s {_mm(bed)} mm build volume even in {MOST_PIECES} pieces. Make it smaller."
        )


def parts_needed(size, bed) -> int:
    """How many pieces an object of this size takes at the least."""
    return math.prod(max(math.ceil(side / most - 1e-6), 1) for side, most in zip(size, bed))


def _mm(values) -> str:
    return " x ".join(f"{round(v, 1):g}" for v in values)


def _fits_check(size, bed) -> Check:
    bed_text = " x ".join(f"{v:.0f}" for v in bed)
    return passed(fits(size, bed), "fits printer", f"fits the {bed_text} mm build volume", f"does not fit the {bed_text} mm build volume; make it smaller, or split it into pieces")


def _mesh_checks(mesh, cad_volume: float, supports: str, designers: bool) -> list[Check]:
    # A triangle that is only a point or a line, which the kernel writes at a ball's pole, would pass for a hole.
    a, b, c = mesh.faces.T
    surface = trimesh.Trimesh(mesh.vertices, mesh.faces[(a != b) & (b != c) & (c != a)], process=False)
    checks = [passed(surface.is_watertight, "watertight mesh", "exported mesh is closed", "exported mesh has open edges")]

    drift = abs(mesh.volume - cad_volume) / cad_volume if cad_volume else 1
    checks.append(passed(drift < 0.01, "mesh volume", "mesh volume matches the solid", f"mesh volume differs from the solid by {drift:.1%}"))

    normals_z = mesh.face_normals[:, 2]
    on_bed = mesh.triangles[:, :, 2].max(axis=1) < 0.01
    steep = normals_z < -math.cos(math.radians(OVERHANG_LIMIT_DEG))
    overhang = float(mesh.area_faces[steep & ~on_bed].sum())
    if overhang > OVERHANG_WARN_MM2:
        found = f"{overhang:.0f} mm2 overhangs more than {OVERHANG_LIMIT_DEG} degrees"
        if designers and supports == "none":
            advice = "the designer's settings print it without supports; to add them, slice with 3-DPO's own settings under Print Settings"
            checks.append(Check("overhangs", "warn", f"{found}; {advice}"))
        elif designers:
            checks.append(Check("overhangs", "ok", f"{found}; the designer's supports will hold it up"))
        elif supports == "none":
            checks.append(Check("overhangs", "warn", f"{found}; turn the part another way up, chamfer the underside, or turn on supports"))
        else:
            checks.append(Check("overhangs", "ok", f"{found}; supports are on and will hold it up"))
    else:
        checks.append(Check("overhangs", "ok", f"{overhang:.0f} mm2 of steep overhang"))

    contact = float(mesh.area_faces[on_bed & (normals_z < -0.999)].sum())
    height = float(mesh.bounds[1][2])
    if contact < 1:
        checks.append(Check("bed contact", "fail", "no flat face rests on the bed; give the part a flat underside"))
    elif height > 6 * math.sqrt(contact):
        checks.append(Check("bed contact", "warn", f"{contact:.0f} mm2 on the bed for a {height:.0f} mm tall part; it may tip, so widen the base or lay it down"))
    else:
        checks.append(Check("bed contact", "ok", f"{contact:.0f} mm2 rests on the bed"))
    return checks


def bed_size(machine_preset: dict) -> tuple[float, float, float]:
    corners = np.array([[float(v) for v in corner.split("x")] for corner in machine_preset["printable_area"]])
    width, depth = corners.max(axis=0) - corners.min(axis=0)
    return float(width), float(depth), float(machine_preset["printable_height"])
