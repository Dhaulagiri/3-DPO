"""What the tests start in place of Bambu Studio's program, which is slow and can put an icon in the Dock.

It writes the files the real command line writes, for the plate and the filaments it is asked for,
with made-up figures. Asked for `--export-stl` it writes the model as it got it, or a project's as
an STL standing where the project has it, and with `--export-settings` where the prime tower would
go. Like the real one it keeps the pictures of a project that has them. It runs from inside a made-up app folder, where a
file called `mode` beside it chooses what happens:

- "ok"
- "sandbox": it stops after the G-code, as the real one does in a sandbox when it has to draw
- "error": it reports a failure
- "refuses": it cannot read projects
- "refuses pictures": it cannot read projects with pictures
- "too big": it finds no room on the bed
- "turns": it turns a model a quarter as it finds it a place
- "draws": it takes no notice of a project's pictures

`conftest.py` and the Swift package's `StandInSlicer` both put it in place, with a first line that
names the interpreter.
"""

import json
import struct
import sys
import zipfile
from pathlib import Path
from xml.etree import ElementTree


def option(name: str) -> str:
    return sys.argv[sys.argv.index(name) + 1]


mode_file = Path(__file__).with_name("mode")
mode = mode_file.read_text().strip() if mode_file.exists() else "ok"
out = Path(option("--outputdir"))
model = Path(sys.argv[-1])


print("Started with", json.dumps(sys.argv[1:]))


def fail(code: int, message: str) -> None:
    (out / "result.json").write_text(json.dumps({"return_code": code, "error_string": message}))
    sys.exit(1)


def stl_of(project: Path) -> bytes:
    """The one object of a project that `headless.write_project` made, whose place is a plain shift."""
    core = "{http://schemas.microsoft.com/3dmanufacturing/core/2015/02}"
    with zipfile.ZipFile(project) as archive:
        root = ElementTree.fromstring(archive.read("3D/3dmodel.model"))
    shift = [float(v) for v in root.find(f"{core}build/{core}item").get("transform").split()[9:]]
    facets = []
    for mesh in root.iter(f"{core}mesh"):
        corners = [[float(vertex.get(k)) + by for k, by in zip("xyz", shift)] for vertex in mesh.iter(f"{core}vertex")]
        for triangle in mesh.iter(f"{core}triangle"):
            points = [v for k in ("v1", "v2", "v3") for v in corners[int(triangle.get(k))]]
            facets.append(struct.pack("<12fH", 0, 0, 0, *points, 0))
    return bytes(80) + struct.pack("<I", len(facets)) + b"".join(facets)


def turned(stl: bytes) -> bytes:
    """A quarter turn about the upright line through zero, which leaves its middle at (-y, x)."""
    facets = [list(facet) for facet in struct.iter_unpack("<12fH", stl[84:])]
    for facet in facets:
        for at in range(0, 12, 3):
            facet[at], facet[at + 1] = -facet[at + 1], facet[at]
    return stl[:84] + b"".join(struct.pack("<12fH", *facet) for facet in facets)


if mode == "too big":
    fail(-50, "Nothing on the bed.")
if "--export-stl" in sys.argv:
    (out / "stl").mkdir()
    (out / "stl" / f"obj_1_{model.stem}.stl").write_bytes(
        stl_of(model) if model.suffix == ".3mf" else turned(model.read_bytes()) if mode == "turns" else model.read_bytes()
    )
    if "--export-settings" in sys.argv:
        Path(option("--export-settings")).write_text(json.dumps({"wipe_tower_x": ["165"], "wipe_tower_y": ["217.5"]}))
    sys.exit(0)
if mode == "refuses" and model.suffix == ".3mf":
    fail(-24, "Unsupported 3MF version.")
if mode == "refuses pictures" and any(name.endswith(".png") for name in zipfile.ZipFile(model).namelist()):
    fail(-24, "Unsupported 3MF version.")
if mode == "error":
    print("[error] nothing to print")
    fail(-50, "The model is empty.")

plate = int(option("--slice")) or 1
slots = range(1, len(option("--load-filaments").split(";")) + 1)
lengths, numbers = ",".join("678.48" for _ in slots), ",".join(map(str, slots))
(out / f"plate_{plate}.gcode").write_text(
    f"; HEADER_BLOCK_START\n; total layer number: 64\n; total filament length [mm] : {lengths}\n"
    f"; filament: {numbers}\n; HEADER_BLOCK_END\nM83\nG1 X100 Y100\n"
    "; CHANGE_LAYER\n; Z_HEIGHT: 0.2\n; FEATURE: Outer wall\nG1 X140 E1\n; CHANGE_LAYER\n; Z_HEIGHT: 0.4\nG1 Y120 E1\n"
)
print("[error]   [GCodeProcessor.cpp:6045 process_T] Invalid T command (T65535).")
if mode == "sandbox":
    sys.exit(1)

with zipfile.ZipFile(out / option("--export-3mf"), "w") as archive:
    archive.write(out / f"plate_{plate}.gcode", f"Metadata/plate_{plate}.gcode")
    if model.suffix == ".3mf" and mode != "draws":
        with zipfile.ZipFile(model) as project:
            for name in project.namelist():
                if name.endswith(".png"):
                    archive.writestr(name, project.read(name))
wasted = 0.5 if len(slots) > 1 else 0
sliced = {
    "id": plate,
    "total_predication": 780.5,
    "filament_change_times": 2 * (len(slots) - 1),
    "feature_type_times": {"Flush": 180.0 if len(slots) > 1 else 0, "Prime tower": 20.0 if len(slots) > 1 else 0, "Outer wall": 300.0},
    "filaments": [{"id": slot, "total_used_g": 2.06, "main_used_g": 2.06 - wasted} for slot in slots],
    "warning_message": "",
    "objects": [],
}
(out / "result.json").write_text(json.dumps({"return_code": 0, "error_string": "Success.", "sliced_plates": [sliced]}))
