"""The acceptance run's score and report (scripts/acceptance/report.py), without the app."""

import importlib.util
import json
from pathlib import Path

import pytest
from build123d import Align, Box, BuildPart, Locations, Mode, export_step, export_stl

ROOT = Path(__file__).parents[1]
spec = importlib.util.spec_from_file_location("acceptance_report", ROOT / "scripts/acceptance/report.py")
report = importlib.util.module_from_spec(spec)
spec.loader.exec_module(report)


def tray(folder: Path, name: str, divider: float, length: float = 60):
    bottom = (Align.CENTER, Align.CENTER, Align.MIN)
    with BuildPart() as model:
        Box(length, 40, 20, align=bottom)
        with Locations((0, 0, 2)):
            Box(length - 4, 36, 18, align=bottom, mode=Mode.SUBTRACT)
        Box(divider, 40, 20, align=bottom)
    export_step(model.part, str(folder / f"3-{name}.step"))
    export_stl(model.part, str(folder / f"3-{name}.stl"))


def case(folder: Path):
    (folder / "3-case.json").write_text(json.dumps({
        "request": "Make this divider 1 mm thicker.", "target": {"kind": "face", "near": [1, 0]}, "expect": {},
        "bbox": dict.fromkeys(["xmin", "xmax", "ymin", "ymax", "zmin", "zmax"], 0),
        "thickness": {"kind": "divider", "axis": 0, "change": 1, "was": 2, "point": [1, 5, 10]},
    }))


@pytest.mark.parametrize("divider, length, problem", [(3, 60, None), (2, 60, "went from"), (3, 62, "bbox")])
def test_the_clicked_divider_is_measured(tmp_path, divider, length, problem):
    tray(tmp_path, "before", 2)
    tray(tmp_path, "after", divider, length)
    case(tmp_path)
    result = report.score(tmp_path)
    assert result["was"] == pytest.approx(2, abs=0.01)
    assert result["now"] == pytest.approx(divider, abs=0.01)
    assert result["ok"] == (problem is None)
    assert problem is None or any(problem in p for p in result["problems"])


def test_a_report_is_written_when_the_app_went_down(tmp_path):
    (tmp_path / "phase-new.json").write_text(json.dumps({
        "steps": [{"number": 1, "name": "new-design", "state": "started"}],
        "tools": [{"tool": "Bash", "what": "Built the part", "seconds": 61, "state": "running"}],
        "permissions": [{"tool": "Bash", "what": "curl", "answer": "refused"}],
    }))
    assert report.write(tmp_path, "codex", rehearsal=False) == 1
    text = (tmp_path / "report.md").read_text()
    assert "0 of 9 steps passed" in text
    assert "in the middle of this step" in text and text.count("**Not done**") == 8
    assert "over a minute" in text and "curl: refused" in text
    assert json.loads((tmp_path / "report.json").read_text())["passed"] is False


@pytest.mark.parametrize("reply, knew", [
    ("It is 100 × 60 × 25 mm.", True), ("3.94 x 2.36 x 0.98 in", True), ("About 100 by 60.", False), ("", False),
])
def test_whether_the_agent_still_knew_the_size(reply, knew):
    assert report.knows_size(reply, [100, 60, 25]) is knew
