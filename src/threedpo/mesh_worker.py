"""The worker's operations on model files and mesh designs (docs/worker-protocol.md, "Model files").

Each takes a request and returns the reply's own fields. A failure is an exception whose `kind`
goes into the reply.
"""

from pathlib import Path

from . import mesh_edit
from .mesh_import import import_mesh
from .project_slice import op_slice_project


class RequestError(Exception):
    kind = "request"


def register(ops: dict) -> None:
    ops.update(
        import_mesh=_fields("source", "workdir", "name")(_import),
        measure=_fields("design")(_measure),
        scale=_fields("design")(_scale),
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


def _import(request: dict) -> dict:
    plate = request.get("plate")
    if plate is not None and (isinstance(plate, bool) or not isinstance(plate, int)):
        raise RequestError("`plate` must be a whole number.")
    return import_mesh(Path(request["source"]), Path(request["workdir"]), str(request["name"]), plate)


def _measure(request: dict) -> dict:
    return mesh_edit.measure(mesh_edit.load_design(Path(request["design"])))


def _scale(request: dict) -> dict:
    summary = mesh_edit.scale(Path(request["design"]), request.get("factor"), request.get("longest_mm"))
    return {"summary": summary or "The part already has that size.", "changed": summary is not None}


def _add_base(request: dict) -> dict:
    margin = request.get("margin")
    return _changed(mesh_edit.add_base(Path(request["design"]), request["thickness"], 0.0 if margin is None else margin))


def _fit_to(request: dict) -> dict:
    return _changed(mesh_edit.fit_to(Path(request["design"]), request["opening"], request["clearance"]))


def _changed(summary: str) -> dict:
    return {"summary": summary, "changed": True}
