import json
import re
import shutil
import zipfile
from dataclasses import replace
from pathlib import Path
from xml.etree import ElementTree

import coloured_designs
import model_files
import numpy as np
import pytest
from conftest import REAL_STUDIO, set_mode
from dock import DockWatch

from threedpo.bodies import saved
from threedpo import cli, layers
from threedpo.cli import run_build
from threedpo.config import BodyChoice, load_config
from threedpo.design import build
from threedpo.headless import _place_unturned
from threedpo.slicer import SliceError, _header, _header_number, slice_model

GCODE = """; HEADER_BLOCK_START
; BambuStudio 02.09.02.62
; total layer number: 64
; total filament length [mm] : 678.48
; total filament weight [g] : 2.06
; HEADER_BLOCK_END
; total layer number: 999
G1 X0
"""


def test_header_numbers_come_from_the_header_block_only(tmp_path):
    gcode = tmp_path / "plate_1.gcode"
    gcode.write_text(GCODE)

    header = _header(gcode)

    assert _header_number(header, "total layer number") == 64
    assert _header_number(header, r"total filament length \[mm\]") == 678.48
    assert _header_number(header, "not present") == 0.0


@pytest.fixture
def model(project):
    out = project / "designs" / "widget" / "out"
    out.mkdir(parents=True)
    return model_files.write_stl(out / "part.stl", model_files.triangles(model_files.box(20, 10, 5)))


def test_a_slice_reports_time_filament_and_the_presets_used(project, model):
    sliced = slice_model(load_config(project), model, model.parent, "widget")

    assert sliced.file == model.parent / "widget.gcode.3mf" and sliced.file.is_file()
    assert (sliced.seconds, sliced.grams, sliced.metres, sliced.layers) == (780.5, 2.06, 0.67848, 64)
    assert (sliced.machine, sliced.process, sliced.filament) == ("Test Printer 0.4 nozzle", "0.20mm Standard @Test", "Test PLA @Test")


def test_a_design_in_one_filament_is_sliced_in_the_colour_printer_toml_gives_it(project, model):
    sliced = slice_model(replace(load_config(project), colour="#3A6EA5"), model, model.parent, "widget")
    [preset] = [json.loads(path.read_text()) for path in (model.parent / "presets").glob("filament*.json")]
    assert preset["filament_colour"] == ["#3A6EA5"]
    assert [used.colour for used in sliced.filaments] == ["#3A6EA5"], "the app tells by this which colour a slice is in"
    assert [used.colour for used in slice_model(load_config(project), model, model.parent, "widget").filaments] == [None]


def test_a_slice_that_stops_after_t65535_is_blamed_on_a_sandbox(project, fake_studio, model):
    set_mode(fake_studio, "sandbox")

    with pytest.raises(SliceError) as failure:
        slice_model(load_config(project), model, model.parent, "widget")

    assert "produced no result" in str(failure.value)
    assert "inside a sandbox" in str(failure.value)
    assert "presets are not at fault" in str(failure.value)


def test_an_ordinary_slicer_failure_does_not_mention_a_sandbox(project, fake_studio, model):
    set_mode(fake_studio, "error")

    with pytest.raises(SliceError) as failure:
        slice_model(load_config(project), model, model.parent, "widget")

    assert "Slicing failed: The model is empty." in str(failure.value)
    assert "sandbox" not in str(failure.value)


def test_a_model_is_sliced_in_a_project_that_holds_its_pictures(project, model):
    sliced = slice_model(load_config(project), model, model.parent, "widget")

    with zipfile.ZipFile(sliced.file) as archive:
        assert set(archive.namelist()) == {"Metadata/plate_1.gcode", *(f"Metadata/{name}_1.png" for name in ("pick", "plate", "plate_no_light", "top"))}
    assert "icon" not in (model.parent / "slicer.log").read_text()


def test_a_slicer_that_refuses_the_project_gets_the_model_by_itself(project, fake_studio, model):
    set_mode(fake_studio, "refuses")

    sliced = slice_model(load_config(project), model, model.parent, "widget")

    assert sliced.layers == 64 and sliced.file.is_file()
    assert "its icon may show in the Dock: in a project it failed (Unsupported 3MF version.)" in (model.parent / "slicer.log").read_text()


def test_the_log_says_when_the_slicer_drew_its_own_pictures(project, fake_studio, model):
    set_mode(fake_studio, "draws")

    assert slice_model(load_config(project), model, model.parent, "widget").file.is_file()
    assert "drew its own, so its icon was in the Dock" in (model.parent / "slicer.log").read_text()


def test_a_model_that_cannot_be_read_is_left_to_the_slicer(project, model):
    model.write_text("solid widget\nendsolid widget\n")

    assert slice_model(load_config(project), model, model.parent, "widget").file.is_file()
    assert "the model could not be read" in (model.parent / "slicer.log").read_text()


def test_the_project_holds_the_model_where_the_slicer_placed_it(project, model):
    soup = model_files.triangles(model_files.box(20, 10, 5).translate((100, 50, 0)))
    model_files.write_stl(model, soup)

    slice_model(load_config(project), model, model.parent, "widget")

    with zipfile.ZipFile(model.parent / "presets" / "model.3mf") as archive:
        assert 'transform="1 0 0 0 1 0 0 0 1 100.0 50.0 0.0"' in archive.read("3D/3dmodel.model").decode()
        assert json.loads(archive.read("Metadata/project_settings.config"))["layer_height"] == "0.2"


@pytest.mark.parametrize(
    ("across", "found", "auto_orient", "place", "size"),
    [
        (20, (100, 50), False, "100.0 50.0", (20, 10)),
        (20, (100, 50), True, "100.0 50.0", (10, 20)),
        # Turned back, it would reach over the edge of the bed there.
        (200, (30, 128), False, "128.0 128.0", (200, 10)),
    ],
    ids=["as modeled", "asked to be turned", "moved to where there is room"],
)
def test_a_model_the_slicer_turned_is_printed_as_it_was_modeled(project, fake_studio, model, across, found, auto_orient, place, size):
    set_mode(fake_studio, "turns")
    # The quarter turn takes its middle to where it is found a place.
    model_files.write_stl(model, model_files.triangles(model_files.box(across, 10, 5).translate((found[1], -found[0], 0))))

    slice_model(load_config(project), model, model.parent, "widget", auto_orient=auto_orient)

    with zipfile.ZipFile(model.parent / "presets" / "model.3mf") as archive:
        written = archive.read("3D/3dmodel.model").decode()
    assert f'transform="1 0 0 0 1 0 0 0 1 {place} 0.0"' in written
    corners = [[float(v) for v in corner] for corner in re.findall(r'<vertex x="(.+?)" y="(.+?)"', written)]
    assert tuple(max(side) - min(side) for side in zip(*corners)) == pytest.approx(size)


def test_a_model_that_only_fits_turned_stays_turned():
    machine = {"printable_area": ["0x0", "256x0", "256x256", "0x256"], "bed_exclude_area": ["0x0", "18x0", "18x28", "0x28"]}
    middle = np.array([128.0, 128.0, 0.0])
    assert _place_unturned(np.array([245.0, 232.0, 5.0]), middle, machine) is None
    assert _place_unturned(np.array([232.0, 245.0, 5.0]), middle, machine) is not None


@pytest.mark.skipif(not REAL_STUDIO.exists(), reason="Bambu Studio is not installed")
def test_the_real_slicer_does_not_turn_an_oval(tmp_path):
    """It turns this one by itself, and the app would show its layers turned from the object."""
    (tmp_path / "printer.toml").write_text((Path(__file__).parent.parent / "printer.toml").read_text())
    oval = model_files.m3d.Manifold.cylinder(4, 1, quality=model_files.SEGMENTS).scale((15, 30, 1)).rotate((0, 0, 30))
    soup = model_files.triangles(oval)
    model = tmp_path / "oval.stl"
    model_files.write_stl(model, soup)

    sliced = slice_model(load_config(tmp_path), model, tmp_path, "oval")

    lines = layers.read(layers.blocks_of(sliced.file)).lines
    walls = lines.ends[lines.kind == layers.WALL]
    printed = np.ptp(np.concatenate([walls[:, :2], walls[:, 2:]]), axis=0) + 0.42  # the width of a line
    assert printed == pytest.approx(np.ptp(soup.reshape(-1, 3), axis=0)[:2], abs=0.3)


def process_given(out) -> dict:
    """The process preset the slicer was started with, and the project it was given agrees with."""
    given = json.loads((out / "presets" / "process.json").read_text())
    with zipfile.ZipFile(out / "presets" / "model.3mf") as archive:
        project = json.loads(archive.read("Metadata/project_settings.config"))
    assert {key: project.get(key) for key in ("enable_support", "support_type")} == {key: given.get(key) for key in ("enable_support", "support_type")}
    return given


@pytest.mark.parametrize(("supports", "enabled", "kind"), [("none", "0", None), ("tree", "1", "tree(auto)"), ("normal", "1", "normal(auto)")])
def test_the_supports_chosen_reach_the_slicer(project, model, supports, enabled, kind):
    sliced = slice_model(replace(load_config(project), supports=supports), model, model.parent, "widget")

    given = process_given(model.parent)
    assert (given["enable_support"], given.get("support_type")) == (enabled, kind)
    assert sliced.supports == supports


def test_a_setting_given_by_hand_wins_over_the_supports_chosen(project, model):
    config = load_config(project)

    on = slice_model(config, model, model.parent, "widget", overrides={"enable_support": "1"})
    assert process_given(model.parent)["enable_support"] == "1" and on.supports == "tree"

    off = slice_model(replace(config, supports="normal"), model, model.parent, "widget", overrides={"enable_support": "0"})
    assert process_given(model.parent)["enable_support"] == "0" and off.supports == "none"


# ---------------------------------------------------------------- several colours


@pytest.fixture
def coloured(project):
    """A block with a dot in it, as a build leaves them. Returns (part.stl, the bodies)."""
    out = project / "designs" / "widget" / "out"
    build(write_coloured(project, "widget"), out, (256, 256, 256))
    return out / "part.stl", saved(out)


def write_coloured(project, name, source=coloured_designs.DOT):
    script = project / "designs" / name / "part.py"
    script.parent.mkdir()
    script.write_text(source)
    return script


def test_the_command_line_writes_color(project, capsys):
    run_build(load_config(project), write_coloured(project, "widget").parent)

    said = capsys.readouterr().out
    assert "  colors: " in said and "  color changes: " in said and "print in its color" in said and "colour" not in said


@pytest.mark.parametrize(("changes", "said"), [(1, "1 change of filament, 1.0 g wasted on it"), (2, "2 changes of filament, 1.0 g wasted on them")])
def test_the_command_line_counts_the_changes_of_a_slice(project, capsys, monkeypatch, changes, said):
    write_coloured(project, "widget")
    monkeypatch.setattr(cli, "slice_model", lambda *given: replace(slice_model(*given), filament_changes=changes))
    monkeypatch.setattr("sys.argv", ["3dpo", "slice", "widget"])
    monkeypatch.chdir(project)

    cli.main()

    assert f"  changes:  {said}\n" in capsys.readouterr().out


def test_each_body_is_a_part_of_one_object_in_its_own_filament(project, coloured):
    model, bodies = coloured

    sliced = slice_model(load_config(project), model, model.parent, "widget", bodies=bodies)

    with zipfile.ZipFile(model.parent / "presets" / "model.3mf") as archive:
        placed = ElementTree.fromstring(archive.read("Metadata/model_settings.config"))
        settings = json.loads(archive.read("Metadata/project_settings.config"))
        shape = archive.read("3D/3dmodel.model").decode()
    [whole] = placed.findall("object")
    parts = [{value.get("key"): value.get("value") for value in part.findall("metadata")} for part in whole.findall("part")]
    assert [(part["name"], part["extruder"]) for part in parts] == [("block", "1"), ("dot", "2")]
    assert shape.count("<item ") == 1 and shape.count("<component ") == 2
    assert 'transform="1 0 0 0 1 0 0 0 1 128.0 128.0 0.0"' in shape
    assert settings["filament_colour"] == ["#FFFFFF", "#E4572E"] and settings["filament_settings_id"] == ["Test PLA @Test"] * 2
    assert (settings["wipe_tower_x"], settings["wipe_tower_y"]) == (["165"], ["217.5"])  # where the slicer found room for it
    assert "icon" not in (model.parent / "slicer.log").read_text()
    assert sliced.bodies == [
        {"label": "block", "colour": "#FFFFFF", "design_colour": "#FFFFFF", "slot": 1},
        {"label": "dot", "colour": "#E4572E", "design_colour": "#E4572E", "slot": 2},
    ]


def test_a_slice_in_several_filaments_purges_into_the_infill(project, coloured):
    model, bodies = coloured
    config = load_config(project)

    def given(**choices):
        slice_model(config, model, model.parent, "widget", **choices)
        with zipfile.ZipFile(model.parent / "presets" / "model.3mf") as archive:
            in_project = json.loads(archive.read("Metadata/project_settings.config")).get("flush_into_infill")
        in_preset = json.loads((model.parent / "presets" / "process.json").read_text()).get("flush_into_infill")
        assert in_project == in_preset
        return in_preset

    assert given(bodies=bodies) == "1"
    assert given(bodies=bodies, overrides={"flush_into_infill": "0"}) == "0", "a setting given by hand wins"
    assert given() is None, "a slice in one filament is as it was"
    config = replace(config, bodies={"dot": BodyChoice("#FFFFFF")})
    assert given(bodies=bodies) is None, "and so is one of several bodies in one filament"


def test_the_use_and_the_waste_are_told_for_each_filament(project, coloured):
    model, bodies = coloured

    sliced = slice_model(load_config(project), model, model.parent, "widget", bodies=bodies)

    assert [(used.slot, used.colour, used.grams, used.wasted_grams) for used in sliced.filaments] == [(1, "#FFFFFF", 2.06, 0.5), (2, "#E4572E", 2.06, 0.5)]
    assert (sliced.grams, sliced.filament_changes, sliced.wasted_grams, sliced.warning) == (4.12, 2, 1.0, "")


def test_the_colours_chosen_in_printer_toml_are_sliced(project, coloured):
    model, bodies = coloured
    config = load_config(project)

    other = slice_model(replace(config, bodies={"dot": BodyChoice("#00FF00")}), model, model.parent, "widget", bodies=bodies)
    assert [used.colour for used in other.filaments] == ["#FFFFFF", "#00FF00"]

    same = slice_model(replace(config, bodies={"dot": BodyChoice("#FFFFFF")}), model, model.parent, "widget", bodies=bodies)
    assert [used.colour for used in same.filaments] == ["#FFFFFF"] and [body["slot"] for body in same.bodies] == [1, 1]


def test_more_filaments_than_the_printer_has_now_are_not_sliced(project, coloured):
    model, [block, dot] = coloured
    config = load_config(project)
    five = [replace(dot, label=f"dot {number}", colour=f"#00000{number}") for number in range(5)]

    for slots, bodies, problem in (
        (0, [block, dot], "needs 2 filaments, and the printer has no AMS to change between them; use one color"),
        (4, five, "needs 5 filaments, and the printer can change between 4; use fewer colors"),
    ):
        with pytest.raises(SliceError, match=problem):
            slice_model(replace(config, ams_slots=slots), model, model.parent, "widget", bodies=bodies)
        assert not (model.parent / "widget.gcode.3mf").exists()

    assert slice_model(replace(config, ams_slots=0), model, model.parent, "widget").file.is_file()


def test_a_part_that_leaves_no_room_for_the_tower_is_explained(project, fake_studio, coloured):
    model, bodies = coloured
    set_mode(fake_studio, "too big")

    with pytest.raises(SliceError, match="The part and the prime tower do not both fit on the Test Printer"):
        slice_model(load_config(project), model, model.parent, "widget", bodies=bodies)


def test_a_slicer_that_refuses_the_bodies_does_not_get_the_part_in_one_colour(project, fake_studio, coloured):
    model, bodies = coloured
    set_mode(fake_studio, "refuses")

    with pytest.raises(SliceError, match="Unsupported 3MF version"):
        slice_model(load_config(project), model, model.parent, "widget", bodies=bodies)


def test_a_coloured_design_is_not_turned(project, coloured):
    model, bodies = coloured

    with pytest.raises(SliceError, match="the way up it was modeled"):
        slice_model(load_config(project), model, model.parent, "widget", auto_orient=True, bodies=bodies)


def printed_by(gcode: str) -> dict[int, list[float]]:
    """Where each filament prints the part itself: the left, front, right and back ends of its lines, in mm."""
    tool, x, y, of_part = 0, 0.0, 0.0, False
    found: dict[int, list[float]] = {}
    for line in gcode[gcode.index("; CHANGE_LAYER") :].splitlines():
        if change := re.match(r"T(\d)$", line.split(";")[0].strip()):
            tool = int(change[1])
        elif line.startswith("; FEATURE:"):
            of_part = "tower" not in line and "Custom" not in line
        elif re.match(r"G[123] ", line):
            to = {axis: float(value) for axis, value in re.findall(r"([XYE])(-?[\d.]+)", line.split(";")[0])}
            before, (x, y) = (x, y), (to.get("X", x), to.get("Y", y))
            if of_part and to.get("E", 0) > 0 and ("X" in to or "Y" in to):
                low = found.setdefault(tool, [1e9, 1e9, -1e9, -1e9])
                found[tool] = [min(low[0], x, before[0]), min(low[1], y, before[1]), max(low[2], x, before[0]), max(low[3], y, before[1])]
    return found


@pytest.mark.skipif(not REAL_STUDIO.exists(), reason="Bambu Studio is not installed")
def test_each_body_is_really_printed_in_its_own_filament(tmp_path):
    shutil.copy(Path(__file__).parent.parent / "printer.toml", tmp_path)
    out = tmp_path / "out"
    script = tmp_path / "part.py"
    script.write_text(coloured_designs.DOT)
    result, _ = build(script, out, (256, 256, 256))

    with DockWatch() as dock:
        sliced = slice_model(load_config(tmp_path), out / "part.stl", out, "dot", bodies=saved(out))

    assert dock.shown(out / "slicer.log") == set(), "Bambu Studio's icon was in the Dock"
    assert "drew its own" not in (out / "slicer.log").read_text()
    with zipfile.ZipFile(sliced.file) as archive:
        gcode = archive.read("Metadata/plate_1.gcode").decode()
        info = ElementTree.fromstring(archive.read("Metadata/slice_info.config"))
    assert [used.get("color") for used in info.iter("filament")] == ["#FFFFFF", "#E4572E"] == [used.colour for used in sliced.filaments]
    # The dot goes through the top 4 of the 25 layers, and its line runs half its width inside the edge.
    sizes = {tool: (right - left, back - front) for tool, (left, front, right, back) in printed_by(gcode).items()}
    assert sizes[0] == pytest.approx((40, 20), abs=0.6) and sizes[1] == pytest.approx((10, 10), abs=0.6)
    assert sliced.filament_changes == 4 == result.colour_cost["changes"] and "; FEATURE: Prime tower" in gcode
    assert "\n; flush_into_infill = 1\n" in gcode, "Bambu Studio took the setting by this name"
    assert 60 < sliced.change_seconds / 4 < 180
    assert all(0 < used.wasted_grams < used.grams for used in sliced.filaments)
    assert sliced.wasted_grams < sliced.grams and sliced.warning == ""


@pytest.mark.skipif(not REAL_STUDIO.exists(), reason="Bambu Studio is not installed")
def test_tree_supports_are_really_printed(tmp_path):
    """A T, whose arms reach 0.6 in out from its stem with nothing under them."""
    shutil.copy(Path(__file__).parent.parent / "printer.toml", tmp_path)
    config = load_config(tmp_path)
    shape = model_files.box(10, 10, 12) + model_files.box(40, 10, 3).translate((0, 0, 12))
    model = model_files.write_stl(tmp_path / "tee.stl", model_files.triangles(shape))

    with DockWatch() as dock:
        without, with_tree = (
            slice_model(replace(config, supports=supports), model, tmp_path / supports, "tee") for supports in ("none", "tree")
        )

    logs = [tmp_path / supports / "slicer.log" for supports in ("none", "tree")]
    assert all(dock.shown(log) == set() for log in logs), "Bambu Studio's icon was in the Dock"
    assert (without.supports, with_tree.supports) == ("none", "tree")
    assert with_tree.grams > without.grams * 1.05, (without.grams, with_tree.grams)
    assert with_tree.seconds > without.seconds
    support = ["; FEATURE: Support" in (tmp_path / supports / "plate_1.gcode").read_text() for supports in ("none", "tree")]
    assert support == [False, True]
