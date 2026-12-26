"""The worker's operations on model files and mesh designs (docs/worker-protocol.md, "Model files").

Each takes a request and returns the reply's own fields. A failure is an exception whose `kind`
goes into the reply.
"""

import math
from collections.abc import Callable
from pathlib import Path

from . import mesh_edit
from .mesh_import import import_mesh
from .project_slice import op_slice_project


class RequestError(Exception):
    kind = "request"


def register(ops: dict, bed: Callable[[Path], tuple[float, float, float] | None] = lambda folder: None) -> None:
    """`bed` gives the printer's build volume for a working folder, or None if it is not known."""

    def imported(request: dict) -> dict:
        return _import(request, bed(Path(request["workdir"])))

    def scaled(request: dict) -> dict:
        return _scale(request, bed(Path(request["design"]).parent))

    ops.update(
        import_mesh=_fields("source", "workdir", "name")(imported),
        measure=_fields("design")(_measure),
        scale=_fields("design")(scaled),
        add_base=_fields("design", "thickness")(_add_base),
        fit_to=_fields("design", "opening", "clearance")(_fit_to),
        slice_project=_fields("workdir", "name", "project")(op_slice_project),
    )


def _fields(*needed: str):
    def wrap(operation):
        def checked(request: dict) -> dict:
            missing = [field for field in needed if request.get(field) is None]
            if missing:
                raise RequestError(f"The request is missing {', '.join(missing)}.")
            return operation(request)

        return checked

    return wrap


def _import(request: dict, bed: tuple[float, float, float] | None) -> dict:
    plate = request.get("plate")
    if plate is not None and (isinstance(plate, bool) or not isinstance(plate, int)):
        raise RequestError("`plate` must be a whole number.")
    workdir, name = Path(request["workdir"]), str(request["name"])
    reply = import_mesh(Path(request["source"]), workdir, name, plate)
    percent = None if bed is None else scale_to_fit(reply["size"], bed)
    if percent is not None:
        # A model too big for the printer comes in as large as fits. The person can make it bigger, and split it.
        mesh_edit.scale(workdir / "designs" / name / "part.py", factor=percent / 100)
    return reply | {"scaled_to_fit_percent": percent}


def scale_to_fit(size, bed) -> float | None:
    """The percentage, rounded down to a tenth, that makes a part of this size fit the build volume
    turned as it fits best, or None if it already fits."""
    footprint, plate = sorted(size[:2]), sorted(bed[:2])
    factor = min([plate[i] / footprint[i] for i in range(2)] + [bed[2] / size[2]])
    return None if factor >= 1 else math.floor(factor * 1000) / 10


def _measure(request: dict) -> dict:
    return mesh_edit.measure(mesh_edit.load_design(Path(request["design"])))


def _scale(request: dict, bed: tuple[float, float, float] | None) -> dict:
    sizes = {field: request.get(field) for field in ("factor", "longest_mm", "side", "length_mm")}
    summary = mesh_edit.scale(Path(request["design"]), **sizes, bed=bed)
    return {"summary": summary or "The part already has that size.", "changed": summary is not None}


def _add_base(request: dict) -> dict:
    margin = request.get("margin")
    return _changed(mesh_edit.add_base(Path(request["design"]), request["thickness"], 0.0 if margin is None else margin))


def _fit_to(request: dict) -> dict:
    return _changed(mesh_edit.fit_to(Path(request["design"]), request["opening"], request["clearance"]))


def _changed(summary: str) -> dict:
    return {"summary": summary, "changed": True}
