"""Every mesh operation, asked for the way the app asks: JSON lines to a separate process."""

import json
import shutil
import subprocess
import sys
from pathlib import Path

import model_files
import pytest

from threedpo.config import load_config
from threedpo.design import bed_size
from threedpo.presets import PresetLibrary

ROOT = Path(__file__).parent.parent
CONFIG = load_config(ROOT)


class Worker:
    def __init__(self, folder: Path):
        self.process = subprocess.Popen(
            [sys.executable, "-I", "-m", "threedpo.worker"], cwd=folder, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True
        )
        self.count = 0
        assert json.loads(self.process.stdout.readline())["ready"]

    def ask(self, op, **fields) -> dict:
        self.count += 1
        self.process.stdin.write(json.dumps({"id": self.count, "op": op, **fields}, default=str) + "\n")
        self.process.stdin.flush()
        reply = json.loads(self.process.stdout.readline())
        assert reply["id"] == self.count
        return reply


@pytest.fixture(scope="module")
def folder(tmp_path_factory):
    folder = tmp_path_factory.mktemp("work")
    shutil.copy(ROOT / "printer.toml", folder)
    return folder


@pytest.fixture(scope="module")
def worker(folder):
    worker = Worker(folder)
    yield worker
    worker.process.stdin.close()
    worker.process.wait(timeout=20)


def test_import_then_every_operation(worker, folder):
    model = model_files.knob_3mf(folder)
    design = folder / "designs" / "knob" / "part.py"

    reply = worker.ask("import_mesh", source=model, workdir=folder, name="knob")
    assert reply["ok"], reply
    assert set(reply) - {"id", "ok"} == {
        "triangles", "size", "volume_mm3", "bodies", "repair", "negative_parts_removed_mm3", "attribution", "description", "project", "plate",
        "scaled_to_fit_percent",
    }  # fmt: skip
    assert reply["scaled_to_fit_percent"] is None
    assert reply["attribution"]["designer"] == "Generated Designer"

    measured = worker.ask("measure", design=design)
    assert set(measured) - {"id", "ok"} == {"size", "volume_mm3", "triangles", "bodies", "flat_bottom_area_mm2", "openings"}

    for op, fields, summary, size in [
        ("scale", {"factor": 1.5}, "Scaled to 150%.", [45, 45, 30]),
        ("scale", {"longest_mm": 60}, "Scaled to 60 mm on the longest side.", [60, 60, 40]),
        ("scale", {"side": "z", "length_mm": 50}, "Resized to 75.00 x 75.00 x 50.00 mm.", [75, 75, 50]),
        ("scale", {"factor": 0.8}, "Scaled to 80%.", [60, 60, 40]),
        ("add_base", {"thickness": 2.0, "margin": 0.0}, "Added a 2 mm base.", [60, 60, 42]),
    ]:
        reply = worker.ask(op, design=design, **fields)
        assert reply == {"id": reply["id"], "ok": True, "summary": summary, "changed": True}
        assert worker.ask("measure", design=design)["size"] == pytest.approx(size, abs=0.01)

    reply = worker.ask("scale", design=design, side="x", length_mm=5000)
    assert not reply["ok"] and reply["kind"] == "build" and "too big for the printer" in reply["error"]

    reply = worker.ask("fit_to", design=design, opening=0, clearance=0.3)
    assert reply["ok"] and reply["changed"] and "peg" in reply["summary"]


def test_a_model_too_big_for_the_printer_comes_in_as_large_as_fits(worker, folder):
    side = min(bed_size(PresetLibrary(CONFIG.profiles_dir).flatten("machine", CONFIG.machine_preset)))
    model = model_files.write_stl(folder / "plank.stl", model_files.triangles(model_files.box(2 * side, 100, 50)))

    reply = worker.ask("import_mesh", source=model, workdir=folder, name="plank")
    measured = worker.ask("measure", design=folder / "designs" / "plank" / "part.py")

    assert reply["ok"] and reply["size"] == [2 * side, 100, 50]
    assert reply["scaled_to_fit_percent"] == 50.0
    assert measured["size"] == pytest.approx([side, 50, 25], abs=0.01)
    assert "SCALE_PERCENT = 50" in (folder / "designs" / "plank" / "part.py").read_text()


def test_failures_say_whose_they_are_and_the_worker_carries_on(worker, folder):
    broken = folder / "broken.py"
    broken.write_text("raise ValueError('no')\n")

    for op, fields, kind in [
        ("import_mesh", {"source": folder / "none.stl", "workdir": folder, "name": "x"}, "request"),
        ("import_mesh", {"workdir": folder, "name": "x"}, "request"),
        ("import_mesh", {"source": model_files.project_3mf(folder), "workdir": folder, "name": "x", "plate": 1.5}, "request"),
        ("measure", {"design": broken}, "build"),
        ("slice", {"workdir": folder, "name": "x", "project": folder / "none.3mf"}, "request"),
    ]:
        reply = worker.ask(op, **fields)
        assert not reply["ok"] and reply["error"] and reply["kind"] == kind, reply


@pytest.mark.skipif(not CONFIG.slicer_binary.is_file(), reason="Bambu Studio is not installed")
def test_slice_a_project(worker, folder, quiet_studio):
    project = model_files.project_3mf(folder, PresetLibrary(CONFIG.profiles_dir))
    settings = folder / "printer.toml"
    settings.write_text(settings.read_text().replace(str(CONFIG.bambu_studio), str(quiet_studio)))

    reply = worker.ask("slice", workdir=folder, name="tray", project=project, plate=1, filaments={"2": "Bambu PLA Basic"})

    assert reply["ok"], reply
    assert Path(reply["file"]) == folder / "designs" / "tray" / "out" / "tray.gcode.3mf" and Path(reply["file"]).is_file()
    assert {"seconds", "grams", "metres", "layers", "machine", "process", "plate", "warning", "wall_seconds"} <= set(reply)
    assert reply["supports"] == "none"
    assert [f["slot"] for f in reply["filaments"]] == [1, 2]
