"""The worker, driven the way the app drives it: as a separate process speaking JSON lines.

Every operation that is not a mesh operation is run against a copy of designs/cable-clip.
"""

import importlib.machinery
import json
import platform
import shutil
import statistics
import subprocess
import sys
import time
import types
from dataclasses import asdict
from pathlib import Path

import coloured_designs
import fitted_designs
import model_files
import pytest

from conftest import REAL_STUDIO, set_mode
from dock import DockWatch

from threedpo import copies, pkvm, worker
from threedpo.design import build

REPO = Path(__file__).parent.parent
CABLE_CLIP = REPO / "designs" / "cable-clip" / "part.py"
BED = (256, 256, 256)


class Worker:
    def __init__(self, folder: Path, stderr=None):
        self.process = subprocess.Popen(
            [sys.executable, "-I", "-m", "threedpo.worker"], cwd=folder, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=stderr, text=True
        )
        self.ready = json.loads(self.process.stdout.readline())
        self.sent = 0

    def ask(self, op: str, **fields) -> dict:
        self.sent += 1
        self.send(json.dumps({"id": self.sent, "op": op} | fields))
        reply = json.loads(self.process.stdout.readline())
        assert reply["id"] == self.sent
        return reply

    def send(self, line: str) -> None:
        self.process.stdin.write(line + "\n")
        self.process.stdin.flush()

    def stop(self) -> None:
        """Closing standard input is how the app ends a worker."""
        self.process.stdin.close()
        assert self.process.wait(timeout=10) == 0
        self.process.stdout.close()


@pytest.fixture(scope="module")
def session(tmp_path_factory):
    running = Worker(tmp_path_factory.mktemp("cwd"))
    yield running
    running.stop()


@pytest.fixture
def clip(project):
    """A project holding a copy of the cable clip. Returns (working folder, script)."""
    folder = project / "designs" / "cable-clip"
    folder.mkdir()
    shutil.copy(CABLE_CLIP, folder / "part.py")
    return project, folder / "part.py"


def write_design(project: Path, name: str, source: str) -> Path:
    folder = project / "designs" / name
    folder.mkdir()
    (folder / "part.py").write_text(source)
    return folder / "part.py"


def full(session, workdir, name="cable-clip", **fields):
    return session.ask("full", workdir=str(workdir), name=name, mesh_out=str(workdir / "view.pkvm"), **fields)


def live(session, script, **overrides):
    return session.ask("live", design=str(script), overrides=overrides, mesh_out=str(script.parent / "live.pkvm"))


# ---------------------------------------------------------------- starting and stopping


def test_the_worker_says_it_is_ready_and_which_protocol_it_speaks(session):
    assert session.ready["ready"] is True
    assert session.ready["protocol"] == 1
    assert session.ready["import_seconds"] > 0


def test_quit_ends_the_worker_without_a_reply(tmp_path):
    running = Worker(tmp_path, stderr=subprocess.PIPE)

    running.send('{"op": "quit"}')

    assert running.process.wait(timeout=10) == 0
    assert running.process.stdout.read() == ""
    assert running.process.stderr.read() == ""


# ---------------------------------------------------------------- building


def test_params_lists_the_clips_controls_in_order(session, clip):
    _, script = clip

    reply = session.ask("params", design=str(script))

    assert reply["ok"] and reply["parametric_expect"] is True
    controls = [p for p in reply["params"] if not p["derived"] and not p["internal"]]
    assert [p["name"] for p in controls][:3] == ["BASE_LENGTH", "WIDTH", "BASE_THICKNESS"]
    assert len(controls) == 12
    assert set(controls[0]) == {"name", "value", "type", "kind", "unit", "range", "hint", "group", "line", "derived", "internal"}
    assert next(p for p in reply["params"] if p["name"] == "holder_radius")["value"] == 6.0


def test_live_rebuilds_with_overrides_and_leaves_the_code_alone(session, clip):
    _, script = clip
    before = script.read_text()

    reply = live(session, script, CABLE_DIAMETER=9, BASE_LENGTH=40)
    header, arrays = pkvm.read(script.parent / "live.pkvm")

    assert reply["ok"]
    assert reply["size"][:2] == [40, 16] and reply["size"][2] > 13
    assert reply["volume"] is None
    assert (reply["faces"], reply["triangles"]) == (len(header["faces"]), len(arrays["indices"]))
    assert 0 < reply["seconds"]["exec"] <= reply["seconds"]["total"]
    assert script.read_text() == before


def test_a_value_that_does_not_build_is_an_error_and_the_next_request_works(session, clip):
    _, script = clip

    broken = live(session, script, CORNER_RADIUS=40)
    after = live(session, script, CORNER_RADIUS=2)

    assert broken["ok"] is False and broken["kind"] == "build"
    assert broken["error"].startswith("ValueError: Failed creating a fillet")
    assert broken["trace"].lstrip().startswith(f'File "{script}", line')
    assert after["ok"]


def test_a_value_that_makes_the_part_too_big_for_the_plate_builds_and_fails_the_check(session, clip):
    _, script = clip

    long = live(session, script, BASE_LENGTH=300)
    too_big = live(session, script, BASE_LENGTH=9000)
    built = full(session, write_design(script.parents[2], "plank", "from build123d import *\npart = Box(10, 10, 300)\n").parents[2], name="plank")

    assert long["ok"] and long["size"][0] == 300
    assert too_big["ok"] is False and too_big["kind"] == "build"
    assert "too big for the printer’s 256 x 256 x 256 mm build volume even in 24 pieces" in too_big["error"]
    assert built["ok"] and built["failed"]
    assert "fits printer" in [check["name"] for check in built["checks"] if check["status"] == "fail"]
    assert live(session, script, BASE_LENGTH=40)["ok"]


@pytest.mark.timed
# The target is for the Apple-silicon Macs the app runs on. GitHub checks the toolkit on Intel Macs,
# which are slower, and there it is only a few milliseconds over.
@pytest.mark.skipif(platform.machine() != "arm64", reason="the 100 ms target is for Apple silicon")
def test_warm_live_rebuilds_of_the_clip_take_under_100_ms(session, clip):
    _, script = clip
    live(session, script)

    round_trips = []
    for step in range(20):
        started = time.perf_counter()
        assert live(session, script, CABLE_DIAMETER=7 + 0.1 * (step % 2))["ok"]  # alternate, so each is a real rebuild
        round_trips.append(time.perf_counter() - started)

    # Other work on the Mac only ever adds time, so the quickest quarter is the closest to what the
    # worker itself needs. On a quiet Mac it is within a millisecond or two of the median.
    quick = statistics.quantiles(round_trips, n=4)[0]
    print(f"warm live rebuild: quickest quarter {quick * 1000:.1f} ms, median {statistics.median(round_trips) * 1000:.1f} ms")
    assert quick < 0.1


def test_what_a_design_prints_does_not_reach_the_protocol_stream(session, project):
    script = write_design(project, "noisy", "import os\nfrom build123d import *\nprint('hello')\nos.write(1, b'raw bytes\\n')\npart = Box(1, 1, 1)\n")

    assert live(session, script)["ok"]
    assert live(session, script)["ok"]


def test_a_design_that_reads_its_input_takes_no_request(project):
    source = "import os, sys\nfrom build123d import *\nTAKEN = sys.stdin.readline() + os.read(0, 100).decode()\npart = Box(1 + len(TAKEN), 1, 1)\n"
    script = write_design(project, "greedy", source)
    running = Worker(project)
    # All three are on their way before the design runs, as when the app does not wait between them.
    requests = [{"id": 1, "op": "live", "design": str(script), "overrides": {}, "mesh_out": str(project / "live.pkvm")}, {"id": 2, "op": "params", "design": str(script)}, {"id": 3, "op": "params", "design": str(script)}]
    running.send("\n".join(json.dumps(request) for request in requests))

    replies = [json.loads(running.process.stdout.readline()) for _ in requests]

    assert [reply["id"] for reply in replies] == [1, 2, 3]
    assert replies[0]["ok"] and replies[0]["size"][0] == 1, "the design read nothing"
    running.stop()


@pytest.mark.parametrize(
    ("source", "error"),
    [
        ("from build123d import *\npart = Box(1, 1,\n", "SyntaxError"),
        ("from build123d import *\nLENGTH = 5\n", "DesignError"),
        ("from build123d import *\npart = Box(1, 1, 1) - Box(2, 2, 2)\n", "DesignError: The design made no solid."),
        ("raise SystemExit(3)\n", "SystemExit"),
        ("import nothing_of_the_kind\n", "ModuleNotFoundError"),
    ],
)
def test_a_design_that_cannot_build_is_a_build_error(session, project, source, error):
    script = write_design(project, "broken", source)

    reply = live(session, script)

    assert reply["ok"] is False and reply["kind"] == "build"
    assert reply["error"].startswith(error)
    assert session.ask("help", name="Box")["ok"]


@pytest.mark.parametrize(
    "failure",
    [
        "raise PermissionError(1, 'Operation not permitted', '/x')",
        "import urllib.error\nraise urllib.error.URLError(PermissionError(1, 'Operation not permitted'))",
        "import socket\nraise socket.gaierror(8, 'nodename nor servname provided, or not known')",
    ],
)
def test_what_the_sandbox_refuses_a_design_is_explained(session, project, failure):
    refused = live(session, write_design(project, "nosy", failure + "\n"))
    other = live(session, write_design(project, "lost", "open('/nowhere/at/all')\n"))

    assert refused["kind"] == other["kind"] == "build"
    assert "runs in a sandbox" in refused["error"]
    assert other["error"] == "FileNotFoundError: [Errno 2] No such file or directory: '/nowhere/at/all'"


def test_full_runs_the_command_lines_build_and_adds_the_viewport_mesh(session, clip):
    workdir, script = clip
    expected, _ = build(script, workdir / "elsewhere", BED)

    reply = full(session, workdir, render=True)
    out = script.parent / "out"

    assert reply["ok"] and reply["failed"] is False
    assert reply["checks"] == [asdict(check) for check in expected.checks]
    assert (reply["name"], reply["size"], reply["volume_mm3"], reply["solids"], reply["triangles"]) == (
        "cable-clip", list(expected.size), expected.volume_mm3, 1, expected.triangles,
    )
    assert (reply["stl"], reply["step"], reply["preview"]) == (str(out / "part.stl"), str(out / "part.step"), str(out / "preview.png"))
    assert all(Path(reply[key]).is_file() for key in ("stl", "step", "preview"))
    header, _ = pkvm.read(workdir / "view.pkvm")
    assert (reply["faces"], reply["viewport_triangles"]) == (22, header["triangleCount"])
    assert reply["seconds"]["total"] >= reply["seconds"]["exec"] > 0


def test_full_maps_each_parameter_to_the_faces_it_moves(session, clip):
    workdir, _ = clip

    reply = full(session, workdir)
    moved = {row["parameter"]: row for row in reply["param_faces"]}
    assert len(reply["face_list"]) == reply["faces"] == 22

    assert reply["preview"] is None
    assert set(moved) <= {p["name"] for p in session.ask("params", design=str(clip[1]))["params"]}
    screw = moved["SCREW_CLEARANCE_RADIUS"]
    assert screw["note"] == "radius +0.1 mm per +0.1 mm"
    labels = [session.ask("describe", face=face)["label"] for face in screw["faces"]]
    assert labels == ["Cylindrical face, ⌀4.20 mm hole", "Conical face"]


FIXED_EXPECT = "from build123d import *\nLENGTH = 20\nEXPECT = {'size': (20, 10, 5), 'volume': (900, 1100)}\npart = Box(LENGTH, 10, 5)\n"


def test_a_failed_check_is_a_reply_that_says_failed_not_an_error(session, project):
    script = write_design(project, "block", FIXED_EXPECT)
    session.ask("apply", design=str(script), overrides={"LENGTH": 30})

    reply = full(session, project, name="block")

    statuses = {check["name"]: check["status"] for check in reply["checks"]}
    assert reply["ok"] and reply["failed"] is True
    assert (statuses["size"], statuses["volume"]) == ("fail", "fail")


def test_after_a_tweak_a_fixed_expectation_is_stale_not_failed(session, project):
    script = write_design(project, "block", FIXED_EXPECT)
    session.ask("apply", design=str(script), overrides={"LENGTH": 30})

    reply = full(session, project, name="block", tweaked=True)

    checks = {check["name"]: check for check in reply["checks"]}
    assert reply["failed"] is False
    assert (checks["size"]["status"], checks["volume"]["status"]) == ("stale", "stale")
    assert checks["size"]["detail"].endswith("(EXPECT predates your parameter change)")


def test_after_a_tweak_an_expectation_over_the_parameters_still_fails(session, project):
    script = write_design(project, "block", "from build123d import *\nLENGTH = 20\nEXPECT = {'size': (LENGTH + 1, 10, 5)}\npart = Box(LENGTH, 10, 5)\n")

    reply = full(session, project, name="block", tweaked=True)

    assert session.ask("params", design=str(script))["parametric_expect"] is True
    assert reply["failed"] is True


def test_the_clips_expectations_follow_a_tweak(session, clip):
    workdir, script = clip
    session.ask("apply", design=str(script), overrides={"BASE_LENGTH": 60, "CABLE_DIAMETER": 9})

    reply = full(session, workdir, tweaked=True)

    statuses = {check["name"]: check["status"] for check in reply["checks"]}
    assert reply["size"][0] == 60 and reply["failed"] is False
    assert (statuses["size"], statuses["volume"]) == ("ok", "ok")


def test_apply_writes_values_into_the_code(session, clip):
    _, script = clip

    reply = session.ask("apply", design=str(script), overrides={"CABLE_DIAMETER": 8.5, "SLOT_WIDTH": 6})

    assert reply == {"ok": True, "id": reply["id"]}
    assert "CABLE_DIAMETER = 8.5  # 3..15\n" in script.read_text()
    assert "SLOT_WIDTH = 6  # 2..6, narrower than the cable, so it snaps in\n" in script.read_text()


def test_apply_refuses_a_name_that_is_not_a_parameter(session, clip):
    _, script = clip
    before = script.read_text()

    reply = session.ask("apply", design=str(script), overrides={"holder_radius": 9})

    assert reply["ok"] is False and reply["kind"] == "request"
    assert script.read_text() == before
    assert live(session, script, NOT_THERE=1)["kind"] == "request"


# ---------------------------------------------------------------- pointing at geometry


def test_a_described_face_is_found_again_after_a_rebuild_that_reorders_faces(session, clip):
    _, script = clip
    live(session, script)
    hole = next(face for face in range(22) if session.ask("describe", face=face)["label"].endswith("⌀4.20 mm hole"))

    described = session.ask("describe", face=hole, point=[-9, 2.1, 1.0], normal=[0, -1, 0])
    live(session, script, HOLDER_X=0, SCREW_X=-10)
    found = session.ask("resolve", signature=described["signature"])

    assert described["signature"]["type"] == "cylinder"
    assert "cylindrical face, concave" in described["text"]
    assert described["text"].endswith("The user clicked at (-9.00, 2.10, 1.00) mm on this face.")
    assert found["distance"] == pytest.approx(1.0)  # the hole moved 1 mm with SCREW_X
    assert session.ask("describe", face=found["face"])["label"] == described["label"]


def test_a_spot_is_described_when_asked_for_and_nothing_else_changes(session, clip):
    workdir, script = clip
    full(session, workdir)
    bottom = next(face for face in range(22) if "z 0.0..0.0 mm" in session.ask("describe", face=face)["text"])
    asked = {"face": bottom, "point": [-14, 0, 0], "normal": [0, 0, -1]}

    plain, spot = session.ask("describe", **asked), session.ask("describe", spot=True, **asked)

    assert "spot" not in plain
    assert {k: v for k, v in spot.items() if k not in ("spot", "id")} == {k: v for k, v in plain.items() if k != "id"}
    assert spot["spot"]["point"] == [-14, 0, 0] and spot["spot"]["normal"] == [0, 0, -1]
    assert "- 1.00 mm from the left edge and 8.00 mm from the line of the " in spot["spot"]["text"]
    assert "\n- parameters that move this face: " in spot["spot"]["text"]

    # A live build does not work out what the parameters move, so nothing is said of them.
    live(session, script)
    assert "parameters" not in session.ask("describe", spot=True, **asked)["spot"]["text"]
    # The part has changed under the point.
    assert session.ask("describe", face=bottom, point=[-14, 0, 3], spot=True)["spot"] is None
    assert session.ask("describe", face=bottom, spot=True)["kind"] == "request"


def test_resolve_finds_nothing_for_a_kind_of_face_the_part_does_not_have(session, clip):
    live(session, clip[1])

    reply = session.ask("resolve", signature={"type": "torus", "vec": [0, 0, 0, 1, 0, 0, 0, 0]})

    assert reply["ok"] and reply["face"] is None and reply["distance"] is None


def test_describe_refuses_a_face_the_part_does_not_have(session, clip):
    live(session, clip[1])

    assert session.ask("describe", face=22)["kind"] == "request"
    assert session.ask("describe")["kind"] == "request"


MESH_DESIGN = """import trimesh
EXPECT = {'size': (20, 10, 5), 'volume': (990, 1010)}
part = trimesh.creation.box((20, 10, 5))
part.apply_translation((0, 0, 2.5))
"""


def test_a_mesh_design_builds_as_one_face_and_is_pointed_at_by_position(session, project):
    script = write_design(project, "blob", MESH_DESIGN)

    lived = live(session, script)
    built = full(session, project, name="blob", render=True)
    described = session.ask("describe", face=0, point=[1, 2, 5], normal=[0, 0, 1])
    found = session.ask("resolve", signature=described["signature"])

    assert (lived["faces"], lived["triangles"], lived["volume"]) == (1, 12, pytest.approx(1000))
    assert built["ok"] and built["failed"] is False
    assert (built["step"], built["param_faces"], built["face_list"]) == (None, [], [])
    assert built["preview"] == str(project / "designs" / "blob" / "out" / "preview.png") and Path(built["preview"]).is_file()
    assert described["signature"] == {"type": "point", "vec": [1, 2, 5]}
    assert "height above the bed: 5.00 mm of 5.00 mm" in described["text"]
    assert "spot" not in described
    spot = session.ask("describe", face=0, point=[1, 2, 5], normal=[0, 0, 1], spot=True)["spot"]
    assert "- position (1.00, 2.00, 5.00) mm, where the surface is facing +Z" in spot["text"]
    assert (found["face"], found["distance"]) == (0, 0)


# ---------------------------------------------------------------- help


def test_help_returns_the_documentation_of_a_build123d_name(session):
    known = session.ask("help", name="CounterSinkHole")
    unknown = session.ask("help", name="CounterSunkHole")
    private = session.ask("help", name="Box._applies_to")

    assert known["ok"] and "countersink" in known["text"].lower() and len(known["text"]) <= 12_000
    assert unknown["ok"] and unknown["text"] == "build123d has no CounterSunkHole"
    assert private["ok"] and private["text"] == "not a name to look up: Box._applies_to"


def test_help_also_knows_the_toolkit_modules_a_part_imports(session):
    solid = session.ask("help", name="meshdoc.solid")
    module = session.ask("help", name="outlines")
    unknown = session.ask("help", name="meshdoc.solidify")

    assert solid["ok"] and "solid(shape" in solid["text"] and "joined to or cut from" in solid["text"]
    assert module["ok"] and "outline" in module["text"].lower()
    assert unknown["text"] == "meshdoc has no solidify"


# ---------------------------------------------------------------- several colours

DOT_BODIES = [
    {"label": "block", "colour": "#FFFFFF", "design_colour": "#FFFFFF", "slot": 1},
    {"label": "dot", "colour": "#E4572E", "design_colour": "#E4572E", "slot": 2},
]


def test_live_and_full_say_which_bodies_there_are_and_in_what(session, project):
    script = write_design(project, "dot", coloured_designs.DOT)

    for reply in (live(session, script, DOT_DIAMETER=6), full(session, project, "dot", render=True)):
        assert reply["ok"], reply.get("error")
        assert reply["bodies"] == DOT_BODIES
        assert reply["filaments"] == [{"slot": 1, "name": "Test PLA", "colour": "#FFFFFF"}, {"slot": 2, "name": "Test PLA", "colour": "#E4572E"}]
        assert reply["colour_cost"] == {
            "changes": 4, "minutes": 8.5, "grams": 3.2, "main": "block", "shared": None,
            "bodies": [
                {"label": "block", "layers": 25, "low": 0, "high": 5, "changes": 0},
                {"label": "dot", "layers": 4, "low": 4.2, "high": 5, "changes": 4},
            ],
        }  # fmt: skip
    assert not reply["failed"] and Path(reply["preview"]).is_file()
    assert "DOT_DIAMETER" in {row["parameter"] for row in reply["param_faces"] if row["faces"]}


def test_live_and_full_say_which_side_is_the_front(session, project):
    source = "from build123d import *\nWIDTH = 20\npart = Pos(0, 0, 5) * Box(40, WIDTH, 10)\n"
    script = write_design(project, "block", source)
    for front in (None, "+X"):
        script.write_text(source + (f'FRONT = "{front}"\n' if front else ""))
        for reply, mesh in ((live(session, script, WIDTH=22), script.parent / "live.pkvm"), (full(session, project, "block"), project / "view.pkvm")):
            assert reply["ok"], reply.get("error")
            assert reply["front"] == pkvm.read(mesh)[0].get("front") == front
            asked = [session.ask("describe", face=face, point=[15, 0, 10], spot=True)["spot"] for face in range(6)]
            top = next(spot for spot in asked if spot)
            assert f"5.00 mm from the {'front' if front else 'right'} edge" in top["text"]

    script.write_text(source + 'FRONT = "forward"\n')
    for reply in (live(session, script), full(session, project, "block")):
        assert (reply["ok"], reply["kind"]) == (False, "build")
        assert "FRONT is 'forward'. It must be the side" in reply["error"]


def test_one_solid_is_in_one_filament_that_has_no_colour(session, clip):
    workdir, script = clip

    for reply in (live(session, script), full(session, workdir)):
        assert (reply["bodies"], reply["filaments"], reply["colour_cost"]) == ([], [{"slot": 1, "name": "Test PLA", "colour": None}], None)


def test_one_solid_has_the_colour_printer_toml_gives_it(session, clip):
    workdir, script = clip
    (script.parent / "printer.toml").write_text((workdir / "printer.toml").read_text().replace("[defaults]\n", '[defaults]\ncolour = "#3A6EA5"\n'))

    assert live(session, script)["filaments"] == [{"slot": 1, "name": "Test PLA", "colour": "#3A6EA5"}]


def test_a_colour_chosen_in_printer_toml_is_shown_at_once(session, project):
    script = write_design(project, "dot", coloured_designs.DOT)
    (script.parent / "printer.toml").write_text((project / "printer.toml").read_text() + '\n[bodies]\ndot = { colour = "#00FF00" }\n')

    reply = live(session, script)
    header, _ = pkvm.read(script.parent / "live.pkvm")

    assert reply["bodies"][1] == {"label": "dot", "colour": "#00FF00", "design_colour": "#E4572E", "slot": 2}
    assert header["bodies"][1] == {"label": "dot", "colour": "#00FF00"}


def test_a_described_face_says_which_body_it_is_of(session, project):
    script = write_design(project, "dot", coloured_designs.DOT)
    live(session, script)
    header, _ = pkvm.read(script.parent / "live.pkvm")
    top = next(face["index"] for face in header["faces"] if face["body"] == 1 and face["type"] == "plane")

    reply = session.ask("describe", face=top)

    assert reply["body"] == DOT_BODIES[1]
    assert "It belongs to the body “dot”, printed in #E4572E." in reply["text"]


# ---------------------------------------------------------------- slicing


def test_place_says_where_copies_stand_and_how_many_fit(session, project):
    ask = lambda **fields: session.ask("place", workdir=str(project), size=[40, 20, 10], **fields)

    assert ask(copies=2) == {"ok": True, "id": session.sent, "fits": 45, "offsets": [[0.0, 0.0], [0.0, 26.0]]}
    crowded = ask(copies=60, filaments=2)
    assert crowded["fits"] == 44 == len(crowded["offsets"]), "the prime tower takes room"
    (project / "printer.toml").write_text((project / "printer.toml").read_text().replace("[defaults]", '[defaults]\nsupports = "tree"'))
    assert ask(copies=2)["offsets"][1] == [0.0, 30.0]
    for wrong in ({"copies": 0}, {"copies": 201}, {"copies": "2"}, {"copies": 2, "size": [1, 2]}):
        assert session.ask("place", **{"workdir": str(project), "size": [40, 20, 10]} | wrong)["kind"] == "request"


def test_slice_takes_copies(session, clip):
    workdir, _ = clip
    assert full(session, workdir)["ok"]
    assert session.ask("slice", workdir=str(workdir), name="cable-clip")["copies"] == 1
    assert session.ask("slice", workdir=str(workdir), name="cable-clip", copies=4)["copies"] == 4
    crowded = session.ask("slice", workdir=str(workdir), name="cable-clip", copies=200)
    assert crowded["kind"] == "slice" and "of the 200 copies fit on the bed" in crowded["error"]
    refused = session.ask("slice", workdir=str(workdir), name="cable-clip", copies=2, project="/x.3mf")
    assert refused["kind"] == "request" and "in one copy" in refused["error"]


def test_place_says_where_what_is_printed_with_the_design_stands(session, project):
    white, blue = {"name": "Test PLA", "colour": "#FFFFFF"}, {"name": "Test PLA", "colour": "#2F5FD0"}
    lid = {"name": "Lid", "size": [104, 64, 3], "copies": 2, "filaments": [blue]}
    ask = lambda **fields: session.ask("place", **{"workdir": str(project), "name": "design", "title": "Tray", "size": [100, 60, 25], "filaments": [white]} | fields)

    placed = ask(**{"with": [lid]})
    standing = copies.lay_out_pieces(copies.Room((3, 3, 253, 253)), [copies.Footprint((100, 60, 25)), copies.Footprint((104, 64, 3), 2)], 2)
    assert placed == {"ok": True, "id": session.sent, "fits": 1, "offsets": [[0.0, 0.0]], "with": [{"fits": 2, "offsets": standing.offsets[1]}], "problem": ""}
    crowded = ask(copies=2, **{"with": [lid | {"copies": 5}]})
    assert crowded["fits"] == 2 and crowded["with"][0]["fits"] == 4 == len(crowded["with"][0]["offsets"])
    assert crowded["problem"] == "Only 4 of the 5 copies of “Lid” fit on the bed with the rest."
    assert ask(**{"with": [lid | {"copies": 3}, lid | {"filaments": [white]}]})["problem"] == ""
    many = [lid | {"filaments": [{"name": "Test PLA", "colour": colour}]} for colour in ("#111111", "#222222", "#333333", None)]
    assert ask(**{"with": many})["problem"] == "Together, what is on the bed needs 5 filaments, and the printer can change between 4; use fewer colors, or print them separately."
    assert "No filament preset 'Other PLA'" in ask(**{"with": [lid | {"filaments": [{"name": "Other PLA"}]}]})["problem"]
    for wrong in ({"with": "lid"}, {"with": [lid | {"size": [1]}]}, {"with": [lid | {"copies": 0}]}, {"with": [lid | {"filaments": []}]}, {"with": [lid], "filaments": [{}]}):
        assert ask(**wrong)["kind"] == "request"


def test_slice_takes_what_is_printed_with_the_design(session, clip, tmp_path):
    workdir, _ = clip
    assert full(session, workdir)["ok"]
    kept = tmp_path / "kept" / "lid"
    kept.mkdir(parents=True)
    shutil.copy(workdir / "designs" / "cable-clip" / "out" / "part.stl", kept / "part.stl")
    (kept / "piece.json").write_text(json.dumps({"name": "Lid", "filament": "Test PLA", "colour": "#2F5FD0", "bodies": []}))
    ask = lambda **fields: session.ask("slice", workdir=str(workdir), name="cable-clip", **fields)

    sliced = ask(title="Clip", copies=2, **{"with": [{"folder": str(kept), "copies": 3}]})

    assert sliced["copies"] == 2 and sliced["with"] == [{"name": "Lid", "copies": 3}]
    assert [used["colour"] for used in sliced["filaments"]] == ["#00AE42", "#2F5FD0"]
    assert ask()["with"] == []
    crowded = ask(title="Clip", **{"with": [{"folder": str(kept), "copies": 199}]})
    assert crowded["kind"] == "slice" and "copies of “Lid” fit on the bed with the rest. Nothing was sliced" in crowded["error"]
    missing = ask(**{"with": [{"folder": str(tmp_path / "nothing")}]})
    assert missing["kind"] == "slice" and "Remove it from the print and add it again" in missing["error"]
    refused = ask(project="/x.3mf", **{"with": [{"folder": str(kept)}]})
    assert refused["kind"] == "request" and "by itself" in refused["error"]


def test_slice_reports_the_print_and_the_one_filament_it_uses(session, clip):
    workdir, script = clip
    full(session, workdir)

    reply = session.ask("slice", workdir=str(workdir), name="cable-clip")

    assert reply["ok"]
    assert reply["file"] == str(script.parent / "out" / "cable-clip.gcode.3mf") and Path(reply["file"]).is_file()
    assert (reply["seconds"], reply["grams"], reply["metres"], reply["layers"]) == (780.5, 2.06, 0.67848, 64)
    assert (reply["machine"], reply["process"], reply["plate"]) == ("Test Printer 0.4 nozzle", "0.20mm Standard @Test", "Textured PEI Plate")
    assert reply["warning"] == "" and reply["supports"] == "none"
    assert reply["filaments"] == [{"slot": 1, "name": "Test PLA", "grams": 2.06, "metres": 0.67848, "colour": None, "wasted_grams": 0.0}]
    assert (reply["filament_changes"], reply["wasted_grams"], reply["change_seconds"], reply["bodies"]) == (0, 0, 0, [])
    assert reply["wall_seconds"] > 0


def test_the_supports_in_printer_toml_are_built_for_and_sliced_with(session, project):
    script = write_design(project, "shelf", "from build123d import *\npart = Pos(0, 0, 5) * Box(5, 5, 10) + Pos(0, 0, 12) * Box(40, 40, 4)\n")

    def overhangs() -> str:
        return next(check["status"] for check in full(session, project, "shelf")["checks"] if check["name"] == "overhangs")

    assert overhangs() == "warn"
    settings = project / "printer.toml"
    settings.write_text(settings.read_text().replace("[defaults]", '[defaults]\nsupports = "tree"'))
    assert overhangs() == "ok"

    reply = session.ask("slice", workdir=str(project), name="shelf")

    assert reply["supports"] == "tree"
    process = json.loads((script.parent / "out" / "presets" / "process.json").read_text())
    assert (process["enable_support"], process["support_type"]) == ("1", "tree(auto)")


def test_the_quality_in_printer_toml_is_offered_built_for_and_sliced_with(session, project, fake_studio):
    presets = fake_studio / "Contents/Resources/profiles/BBL/process"
    preset = json.loads((presets / "process.json").read_text()) | {"name": "0.12mm High Quality @Test", "layer_height": "0.12"}
    (presets / "fine.json").write_text(json.dumps(preset))
    write_design(project, "dot", coloured_designs.DOT)
    before = full(session, project, "dot")
    offers = {offer["name"]: offer for offer in before["qualities"]}
    assert list(offers) == ["draft", "standard", "fine", "strong"]
    assert offers["fine"] == {"name": "fine", "process": "0.12mm High Quality @Test", "layer": 0.12, "walls": 2, "infill": 15, "problem": ""}
    assert "no preset with thicker layers" in offers["draft"]["problem"]

    settings = project / "printer.toml"
    settings.write_text(settings.read_text().replace("[defaults]", '[defaults]\nquality = "fine"'))
    after = full(session, project, "dot")

    assert after["colour_cost"]["changes"] > before["colour_cost"]["changes"], "thinner layers are more layers in two colors"
    assert session.ask("slice", workdir=str(project), name="dot")["quality"] == "fine"
    settings.write_text(settings.read_text().replace('"fine"', '"draft"'))
    assert full(session, project, "dot")["ok"]
    refused = session.ask("slice", workdir=str(project), name="dot")
    assert refused["kind"] == "slice" and "Draft is not available" in refused["error"]


@pytest.mark.parametrize("designers, status", [({"enable_support": "1", "support_type": "tree(auto)"}, "ok"), ({"enable_support": "0"}, "warn")])
def test_a_project_on_its_designers_settings_is_checked_with_the_designers_supports(session, project, designers, status):
    write_design(project, "shelf", "from build123d import *\npart = Pos(0, 0, 5) * Box(5, 5, 10) + Pos(0, 0, 12) * Box(40, 40, 4)\n")
    block = model_files.Item("Block", [model_files.Part(model_files.box(20, 20, 10))])
    settings = model_files.designer_settings() | designers
    source = model_files.write_3mf(project / "shelf.3mf", model_files.Project([block], model_files.CREDIT, settings=settings))

    def overhangs(**fields) -> dict:
        return next(check for check in full(session, project, "shelf", **fields)["checks"] if check["name"] == "overhangs")

    designed = overhangs(project=str(source))
    assert designed["status"] == status and "the designer's" in designed["detail"]
    # With 3-DPO's own settings, which have no supports here, it is checked as any part is.
    own = overhangs()
    assert own["status"] == "warn" and own["detail"].endswith("or turn on supports")


def test_slice_reports_a_design_in_several_colours(session, project):
    write_design(project, "dot", coloured_designs.DOT)
    built = full(session, project, "dot")

    reply = session.ask("slice", workdir=str(project), name="dot")

    assert reply["ok"], reply.get("error")
    assert reply["filaments"] == [
        {"slot": 1, "name": "Test PLA", "grams": 2.06, "metres": 0.67848, "colour": "#FFFFFF", "wasted_grams": 0.5},
        {"slot": 2, "name": "Test PLA", "grams": 2.06, "metres": 0.67848, "colour": "#E4572E", "wasted_grams": 0.5},
    ]
    assert (reply["filament_changes"], reply["wasted_grams"], reply["change_seconds"], reply["bodies"]) == (2, 1.0, 200, built["bodies"])

    # From here on a change is reckoned at what it took in this slice.
    again = live(session, project / "designs" / "dot" / "part.py")["colour_cost"]
    assert (again["changes"], again["minutes"], again["grams"]) == (4, 6.7, 2)


def test_a_mesh_design_in_several_colours_is_built_described_and_sliced_by_its_bodies(session, project):
    from test_bodies import MESH_EYES

    script = write_design(project, "eyes", MESH_EYES)
    built = full(session, project, "eyes")
    assert [body["label"] for body in built["bodies"]] == ["body", "eyes"] == [body["label"] for body in live(session, script)["bodies"]]

    eyes = session.ask("describe", face=1, point=[8, 0, 14], normal=[0, 0, 1])
    whole = session.ask("describe", face=0, point=[0, 0, 10], normal=[0, 0, 1])
    sliced = session.ask("slice", workdir=str(project), name="eyes")

    assert eyes["body"] == built["bodies"][1] and "It belongs to the body “eyes”, printed in #000000." in eyes["text"]
    assert whole["body"] == built["bodies"][0]
    assert sliced["ok"] and [filament["colour"] for filament in sliced["filaments"]] == ["#6FA36B", "#000000"]


def test_an_object_too_big_is_split_and_each_bed_sliced(session, project):
    script = write_design(project, "plank", "from build123d import *\npart = Pos(0, 0, 5) * Box(400, 230, 10)\n")
    code = script.read_text()

    made = session.ask("split", workdir=str(project), name="plank")

    assert made["ok"] and made["problem"] == "" and made["beds"] == 2
    assert made["bounds"] == [[-200, -115, 0], [200, 115, 10]] and [cut["axis"] for cut in made["cuts"]] == ["x"]
    assert [(piece["number"], piece["name"], piece["bed"]) for piece in made["pieces"]] == [(1, "left", 1), (2, "right", 2)]
    folder = script.parent / "out" / "split"
    assert all((folder / f"{name}.pkvm").is_file() for name in ("piece-1", "piece-2", "peg-1", "peg-2", "cut-1"))
    for bed in (1, 2):
        sliced = session.ask("slice", workdir=str(project), name="plank", bed=bed)
        assert sliced["ok"] and Path(sliced["file"]) == folder / f"bed-{bed}" / f"plank-bed-{bed}.gcode.3mf"
    assert script.read_text() == code

    moved = session.ask("split", workdir=str(project), name="plank", cuts=[{"axis": "x", "at": 180}], fit="loose")
    assert moved["clearance"] == 0.25 and "still too big" in moved["problem"]
    refused = session.ask("slice", workdir=str(project), name="plank", bed=1)
    assert refused["kind"] == "slice" and "still too big" in refused["error"]
    outside = session.ask("split", workdir=str(project), name="plank", cuts=[{"axis": "x", "at": 500}])
    assert outside["kind"] == "build" and "no longer goes through the object" in outside["error"]
    for wrong in ({"cuts": "x"}, {"cuts": [{"axis": "w", "at": 0}]}, {"cuts": [{"axis": "x", "at": True}]}, {"fit": "snug"}):
        assert session.ask("split", workdir=str(project), name="plank", **wrong)["kind"] == "request"
    for wrong in ({"bed": 0}, {"bed": True}, {"bed": 1, "copies": 2}, {"bed": 1, "fit_test": True}, {"bed": 1, "project": "x.3mf"}):
        assert session.ask("slice", workdir=str(project), name="plank", **wrong)["kind"] == "request"


def test_a_list_of_pieces_that_design_code_changed_leads_nowhere_else(session, project):
    script = write_design(project, "plank", "from build123d import *\npart = Pos(0, 0, 5) * Box(400, 100, 10)\n")
    session.ask("split", workdir=str(project), name="plank")
    report = script.parent / "out" / "split" / "split.json"
    for change in ({"order": [["../../secret-1"]]}, {"order": 3}, {"beds": "x"}, {"problem": None, "order": [[None]]}):
        report.write_text(json.dumps(json.loads(report.read_text()) | {"beds": 1} | change))
        refused = session.ask("slice", workdir=str(project), name="plank", bed=1)
        assert refused["kind"] == "slice" and "Split the object again" in refused["error"]


def test_a_fit_test_piece_is_made_and_sliced_beside_the_design(session, project):
    folder = fitted_designs.write(project).parent
    assert full(session, project, "box")["failed"] is False
    before = (folder / "out" / "part.stl").read_bytes()
    faces = session.ask("describe", face=0)["text"]

    made = session.ask("fit_test", workdir=str(project), name="box", around=0.3, mesh_out=str(project / "fit.pkvm"))
    assert made["ok"], made.get("error")
    assert made["parameter"] == "LID_CLEARANCE" and made["clearances"] == [0.2, 0.25, 0.3, 0.35, 0.4]
    assert made["how"] == "Press the loose box onto each lid." and Path(made["preview"]).is_file()
    assert {check["status"] for check in made["checks"]} == {"ok"} and pkvm.read(project / "fit.pkvm")
    sliced = session.ask("slice", workdir=str(project), name="box", fit_test=True)
    assert Path(sliced["file"]) == folder / "out" / "fit-test" / "box-fit-test.gcode.3mf"

    assert (folder / "out" / "part.stl").read_bytes() == before and session.ask("describe", face=0)["text"] == faces
    assert session.ask("fit_test", workdir=str(project), name="box", around=-1, mesh_out="x")["kind"] == "request"
    (folder / "fit_test.py").unlink()
    missing = session.ask("fit_test", workdir=str(project), name="box", mesh_out="x")
    assert missing["kind"] == "build" and "There is no fit_test.py" in missing["error"]


def test_slice_before_a_build_is_a_request_error(session, clip):
    workdir, _ = clip

    reply = session.ask("slice", workdir=str(workdir), name="cable-clip")

    assert reply["ok"] is False and reply["kind"] == "request"


def test_a_slicer_failure_is_a_slice_error_that_suggests_the_sandbox(session, clip, fake_studio):
    workdir, _ = clip
    full(session, workdir)
    set_mode(fake_studio, "sandbox")

    reply = session.ask("slice", workdir=str(workdir), name="cable-clip")

    assert reply["ok"] is False and reply["kind"] == "slice"
    assert "inside a sandbox" in reply["error"]
    assert session.ask("help", name="Box")["ok"]


@pytest.mark.skipif(not REAL_STUDIO.exists(), reason="Bambu Studio is not installed")
def test_the_real_engine_slices_the_clip(session, tmp_path):
    folder = tmp_path / "designs" / "cable-clip"
    folder.mkdir(parents=True)
    shutil.copy(CABLE_CLIP, folder / "part.py")
    shutil.copy(REPO / "printer.toml", tmp_path / "printer.toml")
    assert full(session, tmp_path)["failed"] is False

    with DockWatch() as dock:
        reply = session.ask("slice", workdir=str(tmp_path), name="cable-clip")

    assert reply["ok"], reply.get("error")
    assert dock.shown(folder / "out" / "slicer.log") == set(), "Bambu Studio's icon was in the Dock"
    assert "icon" not in (folder / "out" / "slicer.log").read_text()
    assert 600 < reply["seconds"] < 1100  # 13 minutes when this was written
    assert 1.8 < reply["grams"] < 2.4 and 0.6 < reply["metres"] < 0.8
    [used] = reply["filaments"]
    assert used["slot"] == 1 and used["name"] == "Bambu PLA Basic"
    assert (used["grams"], used["metres"]) == (reply["grams"], reply["metres"])


# ---------------------------------------------------------------- requests and replies, without a process


def ask(op=None, **fields):
    return worker.answer(json.dumps({"id": 7, "op": op} | fields))


def test_malformed_requests_are_request_errors():
    assert worker.answer("not json") == {"ok": False, "error": worker.answer("not json")["error"], "trace": "", "kind": "request", "id": None}
    assert worker.answer("[1, 2]")["kind"] == "request"
    assert ask("no-such-op")["kind"] == "request"
    assert ask("live")["error"] == "RequestError: The request has no `design`."
    assert ask("live", design="/nowhere/part.py", mesh_out="/nowhere/x.pkvm")["kind"] == "request"
    assert ask("apply", design=str(CABLE_CLIP), overrides=[1])["kind"] == "request"
    assert ask("quit") is None


def test_describe_before_any_build_is_a_request_error(monkeypatch):
    monkeypatch.setattr(worker.Last, "part", None)

    assert ask("describe", face=0)["kind"] == "request"
    assert ask("resolve", signature={"type": "plane", "vec": []})["kind"] == "request"


def test_an_operations_own_kind_is_used_and_anything_else_is_internal(monkeypatch):
    def refuse(request):
        error = ValueError("the mesh is open")
        error.kind = "request"
        raise error

    monkeypatch.setitem(worker.OPS, "refuse", refuse)
    monkeypatch.setitem(worker.OPS, "crash", lambda request: 1 / 0)

    assert ask("refuse") == {"ok": False, "error": "ValueError: the mesh is open", "trace": ask("refuse")["trace"], "kind": "request", "id": 7}
    assert ask("crash")["kind"] == "internal"
    assert "ZeroDivisionError" in ask("crash")["trace"]


def test_a_reply_json_cannot_carry_becomes_an_error_line():
    line = worker.encode({"id": 3, "ok": True, "distance": float("inf")})

    assert json.loads(line) == {"ok": False, "error": json.loads(line)["error"], "trace": "", "kind": "internal", "id": 3}
    assert json.loads(worker.encode({"id": 4, "ok": True, "file": Path("/a/b")})) == {"id": 4, "ok": True, "file": "/a/b"}


def test_a_project_slice_goes_to_the_mesh_modules_handler_when_there_is_one(monkeypatch):
    request = {"workdir": "/work", "name": "tray", "project": "/work/designs/tray/source/model.3mf", "plate": 2}

    assert ask("slice", **request)["kind"] == "request"

    monkeypatch.setitem(worker.OPS, "slice_project", lambda request: {"plate_sliced": request["plate"]})
    assert ask("slice", **request) == {"plate_sliced": 2, "ok": True, "id": 7}


def test_the_mesh_module_registers_its_operations_at_start_up(monkeypatch):
    module = types.ModuleType("threedpo.mesh_worker")
    module.__spec__ = importlib.machinery.ModuleSpec("threedpo.mesh_worker", None)
    module.register = lambda ops, bed: ops.update(measure=lambda request: {"bodies": 1})
    monkeypatch.setitem(sys.modules, "threedpo.mesh_worker", module)
    monkeypatch.setattr(worker, "OPS", dict(worker.OPS))

    worker._register_mesh_operations()

    assert ask("measure") == {"bodies": 1, "ok": True, "id": 7}


def test_the_bed_is_read_again_when_printer_toml_changes(project, fake_studio):
    assert worker._printer(project)[0] == BED

    machine = fake_studio / "Contents/Resources/profiles/BBL/machine/machine.json"
    machine.write_text(machine.read_text().replace('"printable_height": "256"', '"printable_height": "300"'))
    assert worker._printer(project)[0] == BED  # printer.toml has not changed, so nothing is read

    (project / "printer.toml").write_text((project / "printer.toml").read_text() + "\n# edited\n")
    assert worker._printer(project)[0] == (256, 256, 300)
