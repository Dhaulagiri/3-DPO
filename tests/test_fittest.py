"""The small print that tries a design's fit at several clearances."""

import re
import shutil
import sys
from pathlib import Path

import fitted_designs
import pytest
from build123d import Box, Cylinder, Pos
from conftest import REAL_STUDIO

from threedpo import cli, fittest
from threedpo.checks import DesignError
from threedpo.config import load_config
from threedpo.design import run_design
from threedpo.params import extract
from threedpo.slicer import slice_model
from threedpo.template import fit_guide

BED = (256, 256, 256)


def make(project: Path, **options) -> fittest.FitTest:
    script = project / "designs" / "box" / "part.py"
    return fittest.build(script, script.parent / "out", BED, draw=False, **options)


def written(project: Path, code: str) -> None:
    (project / "designs" / "box" / fittest.SCRIPT).write_text(code)


@pytest.mark.parametrize("around, clearances", [
    (0.2, [0.1, 0.15, 0.2, 0.25, 0.3]),
    (0.05, [0, 0.05, 0.1, 0.15, 0.2]),
    (0.5, [0.3, 0.4, 0.5, 0.6, 0.7]),
])  # fmt: skip
def test_the_clearances_go_up_in_steps_around_one_and_never_below_none(around, clearances):
    assert fittest.steps(around) == clearances


def test_the_test_piece_has_the_designs_fit_at_each_clearance(project):
    script = fitted_designs.write(project)
    made = make(project)

    assert made.parameter == "LID_CLEARANCE" and made.clearances == [0.1, 0.15, 0.2, 0.25, 0.3]
    assert not made.failed and made.how == "Press the loose box onto each lid."
    part, _ = run_design(script, {"LENGTH": 16, "WIDTH": 16, "HEIGHT": 6, "LID_CLEARANCE": 0.3})
    lid = part.solids()[1]
    loosest = lid.faces().sort_by()[-1].bounding_box().size.X
    assert loosest == pytest.approx(16 - 2 * 2 - 2 * 0.3), "the design's own wall and clearance"


def test_the_pieces_are_numbered_by_dots_from_the_left_and_the_loose_part_is_apart():
    part = fittest.row(lambda clearance: Box(10, 10, 5) - Cylinder(3 + clearance, 5), fittest.steps(0.2), Cylinder(3, 8))
    strip, peg = sorted(part.solids(), key=lambda solid: -solid.volume)

    top = fittest.RAIL_HEIGHT_MM + fittest.DOT_HEIGHT_MM
    dots = [face.center().X for face in strip.faces() if abs(face.center().Z - top) < 0.001 and face.center().Y < 0]
    holes = sorted((face for face in strip.faces() if face.geom_type.name == "CYLINDER" and face.radius > 2), key=lambda face: face.center().X)
    assert [round(hole.radius, 3) for hole in holes] == [3.1, 3.15, 3.2, 3.25, 3.3]
    middles = [hole.bounding_box().center().X for hole in holes]
    nearest = [min(range(5), key=lambda place: abs(middles[place] - dot)) for dot in dots]
    assert [nearest.count(place) for place in range(5)] == [1, 2, 3, 4, 5]
    assert strip.bounding_box().min.Z == pytest.approx(0) and peg.bounding_box().min.Z == pytest.approx(0)
    assert peg.bounding_box().min.Y > strip.bounding_box().max.Y


def test_nothing_of_the_design_changes(project):
    script = fitted_designs.write(project)
    out = script.parent / "out"
    out.mkdir()
    (out / "part.stl").write_text("the design's")
    (out / "box.gcode.3mf").write_text("the design's")
    make(project)

    assert script.read_text() == fitted_designs.BOX
    assert (out / "part.stl").read_text() == (out / "box.gcode.3mf").read_text() == "the design's"
    assert sorted(file.name for file in out.iterdir()) == ["box.gcode.3mf", "fit-test", "part.stl"]


@pytest.mark.parametrize("code, reason", [
    ("def piece(c): ...", "has to name the parameter"),
    ('CLEARANCE = "WALL"', "has to name the parameter"),
    ('CLEARANCE = "PEG_CLEARANCE"\ndef piece(c): ...', "no length called PEG_CLEARANCE"),
    ('CLEARANCE = "LID_CLEARANCE"', "has to define piece"),
    ('CLEARANCE = "LID_CLEARANCE"\ndef piece(c):\n    return 1 / 0', "line 3: ZeroDivisionError"),
    ('CLEARANCE = "LID_CLEARANCE"\ndef piece(c)', "SyntaxError"),
    ('CLEARANCE = "LID_CLEARANCE"\ndef piece(c):\n    return None', "has to return a build123d solid"),
    ('from build123d import *\nCLEARANCE = "LID_CLEARANCE"\ndef piece(c):\n    return Box(5, 5, 5)', "same shape for different clearances"),
    ('from build123d import *\nCLEARANCE = "LID_CLEARANCE"\ndef piece(c):\n    return Box(5 + c, 5, 5) + Pos(0, 20, 0) * Box(5, 5, 5)', "do not all join the rail"),
])  # fmt: skip
def test_what_is_wrong_with_the_script_is_said(project, code, reason):
    fitted_designs.write(project)
    written(project, code)
    with pytest.raises(DesignError, match=re.escape(reason)):
        make(project)


def test_a_design_without_a_script_says_so(project):
    fitted_designs.write(project).with_name(fittest.SCRIPT).unlink()
    with pytest.raises(DesignError, match="There is no fit_test.py"):
        make(project)


def test_the_guides_code_makes_a_test_piece(project):
    fitted_designs.write(project)
    written(project, re.search(r"```python\n(.*?)```", fit_guide(), re.S).group(1))
    assert not make(project).failed


def run(monkeypatch, project, *arguments) -> None:
    monkeypatch.chdir(project)
    monkeypatch.setattr(sys, "argv", ["3dpo", *arguments])
    cli.main()


def test_the_command_line_makes_one_and_takes_the_answer(project, monkeypatch, capsys):
    script = fitted_designs.write(project)
    run(monkeypatch, project, "fit-test", "box", "--around", "0.3")
    said = capsys.readouterr().out
    assert "3 dots   LID_CLEARANCE = 0.3 mm" in said and "The design is unchanged" in said
    assert (script.parent / "out/fit-test/box-fit-test.gcode.3mf").is_file()
    assert not (script.parent / "out/box.gcode.3mf").exists()

    run(monkeypatch, project, "send", "box", "--fit-test", "--dry-run")
    link = capsys.readouterr().out
    assert "box-fit-test.gcode.3mf" in link and "name=box-fit-test&" in link

    run(monkeypatch, project, "fit-test", "box", "--fits", "4")
    assert next(p.value for p in extract(script.read_text()) if p.name == "LID_CLEARANCE") == 0.35
    with pytest.raises(SystemExit, match="1 to 5 dots"):
        run(monkeypatch, project, "fit-test", "box", "--fits", "6")


@pytest.mark.skipif(not REAL_STUDIO.exists(), reason="Bambu Studio is not installed")
def test_a_lids_test_piece_really_prints_in_well_under_half_an_hour(tmp_path):
    shutil.copy(Path(__file__).parent.parent / "printer.toml", tmp_path)
    (tmp_path / "designs").mkdir()
    fitted_designs.write(tmp_path)
    made = make(tmp_path)
    sliced = slice_model(load_config(tmp_path), made.stl, made.stl.parent, "box-fit-test")
    assert 5 < sliced.seconds / 60 < 25 and sliced.grams < 10 and not sliced.warning
