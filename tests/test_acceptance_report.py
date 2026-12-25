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


def example(folder, tools, **guide):
    figures = {"shown": "25 min · 7.4 g · 8.0 ft", "seconds": 1500, "grams": 7.4, "changes": 4, "purged": 2.6, "changeSeconds": 470, "filaments": [
        {"name": "Bambu PLA Basic", "colour": "#F7C81E", "grams": 5.0, "purged": 1.4}, {"name": "Bambu PLA Basic", "colour": "#1A1A1A", "grams": 2.4, "purged": 1.2}]}
    part = {"size": [24, 24, 30], "checks": [{"name": "size", "status": "ok", "detail": ""}], "figures": figures,
            "bodies": [{"label": "body", "colour": "#F7C81E", "slot": 1}, {"label": "stripes", "colour": "#1A1A1A", "slot": 2}],
            "estimate": {"changes": 4, "minutes": 6, "grams": 2, "pieces": [{"label": "body", "changes": 0}, {"label": "stripes", "changes": 4}]}}
    evidence = {"turn": {"prompt": "A bee.", "seconds": 40}, "part": part, "guide": {"wasThere": True, "wasNamed": True, **guide}}
    (folder / "phase-example.json").write_text(json.dumps({"tools": tools, "steps": [{"number": 1, "name": "example", "state": "passed", "problems": [], "evidence": evidence}]}))
    report.write(folder, "claude", rehearsal=False, planned=report.EXAMPLE_STEPS)
    return (folder / "report.md").read_text()


def call(tool, what, state="ok"):
    return {"tool": tool, "what": what, "seconds": 1, "state": state}


def test_the_example_run_reports_the_colours_and_what_they_cost(tmp_path):
    text = example(tmp_path, [call("Read", "Read COLOR-GUIDE.md"), call("Edit", "Edited part.py")])
    assert "1 of 2 steps passed" in text and "2 pieces in 2 colors" in text
    assert "4 color changes, which take 7 min 50 s" in text and "2.6 g is purged" in text
    assert "| Bambu PLA Basic | #1A1A1A | 2.4 g | 1.2 g |" in text and "stripes: about 4 of the changes" in text
    assert "The agent was told about the guide to colors (`COLOR-GUIDE.md`) **and opened it**, before it changed the design." in text


def test_the_example_run_says_when_the_guide_was_not_opened(tmp_path):
    assert "**It was not seen to open it.**" in example(tmp_path, [call("Edit", "Edited part.py"), call("Read", "Read COLOR-GUIDE.md", "failed")])
    assert "**The agent was not told about the guide" in example(tmp_path, [], wasNamed=False)
    assert "after it had begun" in example(tmp_path, [call("Edit", "Edited part.py"), call("Bash", "Ran a command: cat COLOR-GUIDE.md")])


def test_the_examples_the_script_takes_are_the_apps():
    """The names are in the app's list of examples, in the script that takes one, and nowhere else."""
    import re

    swift = (ROOT / "app/Packages/ThreeDPOKit/Sources/AppUI/Conversation/StarterExample.swift").read_text()
    script = (ROOT / "scripts/acceptance.sh").read_text()
    assert "|".join(re.findall(r'StarterExample\(name: "(\w+)"', swift)) in script
