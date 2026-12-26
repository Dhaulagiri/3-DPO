"""Several copies of one object at once: where they stand, and that all of them or none are sliced."""

import json
import re
import shutil
import zipfile
from dataclasses import replace
from itertools import combinations
from pathlib import Path
from xml.etree import ElementTree

import coloured_designs
import model_files
import numpy as np
import pytest
from conftest import REAL_STUDIO, set_mode
from dock import DockWatch

from threedpo import cli
from threedpo.bodies import saved
from threedpo.config import load_config
from threedpo.copies import GAP_MM, MOST, TREE_GAP_MM, Room, lay_out
from threedpo.design import build
from threedpo.slicer import SliceError, slice_model

BED = Room((3, 3, 253, 253))
A_CORNER_TAKEN = Room((3, 3, 253, 253), ((-2, -2, 20, 30),))


def rects(places, size) -> list[tuple[float, float, float, float]]:
    half = np.array(size[:2]) / 2
    return [(*(place - half).tolist(), *(place + half).tolist()) for place in places]


def apart(a, b) -> float:
    return max(b[0] - a[2], a[0] - b[2], b[1] - a[3], a[1] - b[3])


@pytest.mark.parametrize("room", [BED, A_CORNER_TAKEN])
@pytest.mark.parametrize("size", [(40, 20, 10), (5, 5, 5), (120, 120, 50), (200, 50, 10), (18, 90, 250)])
@pytest.mark.parametrize("filaments", [1, 2, 4])
@pytest.mark.parametrize("count", [2, 7, 30])
def test_copies_keep_clear_of_one_another_the_edges_and_the_tower(room, size, filaments, count):
    layout = lay_out(room, size, count, filaments)

    assert len(layout.places) == min(count, layout.fits)
    standing = rects(layout.places, size)
    assert all(apart(a, b) >= GAP_MM - 0.001 for a, b in combinations(standing, 2))
    for left, front, right, back in standing:
        assert left >= 2.999 and front >= 2.999 and right <= 253.001 and back <= 253.001
        assert all(apart((left, front, right, back), area) >= -0.001 for area in room.off_limits)
    assert (layout.tower is not None) == (filaments > 1)
    if layout.tower:
        x, y = layout.tower  # the tower itself was measured to reach at least this far from there
        assert all(apart(rect, (x - 3, y - 5, x + 26, y + 26)) >= GAP_MM - 0.001 for rect in standing)


def test_the_object_itself_is_at_the_front_right_and_the_copies_are_told_from_it():
    layout = lay_out(BED, (40, 20, 10), 4)
    assert layout.offsets == [[0, 0], [-46, 0], [0, 26], [-46, 26]]
    assert np.allclose(layout.places.mean(axis=0), 128), "all of them are in the middle of the bed"


def test_tree_supports_get_more_room():
    assert lay_out(BED, (40, 20, 10), 2, supports="tree").offsets[1] == [0, 20 + TREE_GAP_MM]


def test_what_fits_is_what_can_be_asked_for():
    for size, filaments in (((40, 20, 10), 1), ((100, 100, 20), 2), ((60, 60, 20), 4)):
        fits = lay_out(BED, size, MOST, filaments).fits
        assert lay_out(BED, size, fits, filaments).fits == fits and len(lay_out(BED, size, fits, filaments).places) == fits
    assert lay_out(BED, (120, 120, 10), 9).fits == 4
    assert lay_out(BED, (256, 256, 10), 2).fits == 1, "an object as big as the bed is printed by itself"


def test_only_where_every_nozzle_reaches_is_used():
    machine = {"printable_area": ["0x0", "350x0", "350x320", "0x320"], "extruder_printable_area": ["0x0,325x0,325x320,0x320", "25x0,350x0,350x320,25x320"]}
    assert Room.of(machine) == Room((28, 3, 322, 317))
    assert Room.of({"printable_area": ["0x0", "256x0", "256x256", "0x256"], "bed_exclude_area": ["0x0", "18x0", "18x28", "0x28"]}) == A_CORNER_TAKEN


# ---------------------------------------------------------------- slicing


@pytest.fixture
def model(project):
    out = project / "designs" / "widget" / "out"
    out.mkdir(parents=True)
    return model_files.write_stl(out / "part.stl", model_files.triangles(model_files.box(40, 20, 10).translate((7, 0, 0))))


def standing_in(project: Path) -> tuple[list[list[float]], ElementTree.Element, dict]:
    with zipfile.ZipFile(project) as archive:
        shape = archive.read("3D/3dmodel.model").decode()
        placed = ElementTree.fromstring(archive.read("Metadata/model_settings.config"))
        settings = json.loads(archive.read("Metadata/project_settings.config"))
    assert shape.count("<mesh>") == len(placed.findall("object/part")), "the mesh is there once, however many copies"
    return [[float(v) for v in item.split()[9:]] for item in re.findall(r'<item [^>]*transform="([^"]+)"', shape)], placed, settings


def test_the_copies_are_sliced_where_the_layout_has_them(project, model):
    sliced = slice_model(load_config(project), model, model.parent, "widget", copies=4)

    places, placed, _ = standing_in(model.parent / "presets" / "model.3mf")
    assert places == [[*place, 0] for place in lay_out(BED, (40, 20, 10), 4).places.tolist()]
    numbers = [item.get("value") for item in placed.iter("metadata") if item.get("key") == "identify_id"]
    assert numbers == ["1", "2", "3", "4"], "the printer can skip each by itself"
    assert sliced.copies == 4 == json.loads((model.parent / "slice.json").read_text())["copies"]
    assert (model.parent / "slicer.log").read_text().count("runs as process") == 1


def test_the_copies_of_a_coloured_design_share_a_tower(project):
    out = project / "designs" / "widget" / "out"
    script = out.parent / "part.py"
    out.parent.mkdir()
    script.write_text(coloured_designs.DOT)
    build(script, out, (256, 256, 256))

    slice_model(load_config(project), out / "part.stl", out, "widget", bodies=saved(out), copies=3)

    places, placed, settings = standing_in(out / "presets" / "model.3mf")
    layout = lay_out(BED, (40, 20, 5), 3, 2)
    assert places == [[*place, 0] for place in layout.places.tolist()]
    assert [part.find("metadata[@key='extruder']").get("value") for part in placed.findall("object/part")] == ["1", "2"]
    assert [float(settings[key][0]) for key in ("wipe_tower_x", "wipe_tower_y")] == list(layout.tower)


def test_copies_that_do_not_all_fit_are_not_sliced(project, model):
    with pytest.raises(SliceError, match="Only 45 of the 46 copies fit on the bed. Nothing was sliced"):
        slice_model(load_config(project), model, model.parent, "widget", copies=46)
    assert not (model.parent / "widget.gcode.3mf").exists()


@pytest.mark.parametrize("mode", ["refuses", "error"])
def test_one_is_never_sliced_in_place_of_several(project, fake_studio, model, mode):
    set_mode(fake_studio, mode)
    with pytest.raises(SliceError):
        slice_model(load_config(project), model, model.parent, "widget", copies=2)
    assert not (model.parent / "widget.gcode.3mf").exists()


def test_what_cannot_be_done_with_copies_is_refused(project, model):
    config = load_config(project)
    for count, given, problem in (
        (0, {}, "It can be 1 to 200"), (MOST + 1, {}, "It can be 1 to 200"), (2, {"auto_orient": True}, "the way up the object was modeled"),
    ):
        with pytest.raises(SliceError, match=problem):
            slice_model(config, model, model.parent, "widget", copies=count, **given)


def test_the_command_line_takes_copies(project, capsys, monkeypatch):
    script = project / "designs" / "widget" / "part.py"
    script.parent.mkdir()
    script.write_text(coloured_designs.DOT)
    monkeypatch.setattr("sys.argv", ["3dpo", "slice", "widget", "--copies", "3"])
    monkeypatch.chdir(project)

    cli.main()

    assert "  copies:   3, and the time and filament are for all of them\n" in capsys.readouterr().out


# ---------------------------------------------------------------- with the real program


def outer_walls(gcode: str) -> np.ndarray:
    """The middle of every line of the object's outside, in mm on the bed."""
    x, y, outside, found = 0.0, 0.0, False, []
    for line in gcode[gcode.index("; CHANGE_LAYER") :].splitlines():
        if line.startswith("; FEATURE:"):
            outside = "Outer wall" in line
        elif re.match(r"G[123] ", line):
            to = {axis: float(value) for axis, value in re.findall(r"([XYE])(-?[\d.]+)", line.split(";")[0])}
            before, (x, y) = (x, y), (to.get("X", x), to.get("Y", y))
            if outside and to.get("E", 0) > 0 and ("X" in to or "Y" in to):
                found.append([(x + before[0]) / 2, (y + before[1]) / 2])
    return np.array(found)


@pytest.mark.skipif(not REAL_STUDIO.exists(), reason="Bambu Studio is not installed")
def test_four_copies_are_really_printed_where_the_app_shows_them(tmp_path):
    """In one filament with tree supports, and in two filaments. Of each, four use four times what one does."""
    shutil.copy(Path(__file__).parent.parent / "printer.toml", tmp_path)
    config = load_config(tmp_path)
    tee = model_files.box(10, 10, 12) + model_files.box(40, 10, 3).translate((0, 0, 12))
    plain = model_files.write_stl(tmp_path / "tee.stl", model_files.triangles(tee))
    dot, script = tmp_path / "dot", tmp_path / "part.py"
    script.write_text(coloured_designs.DOT)
    build(script, dot, (256, 256, 256))

    for name, model, bodies, size, supports in (("tee", plain, None, (40, 10, 15), "tree"), ("dot", dot / "part.stl", saved(dot), (40, 20, 5), "none")):
        given = replace(config, supports=supports)
        one = slice_model(given, model, tmp_path / f"{name}-1", name, bodies=bodies)
        with DockWatch() as shown:
            four = slice_model(given, model, tmp_path / f"{name}-4", name, bodies=bodies, copies=4)

        assert shown.shown(tmp_path / f"{name}-4" / "slicer.log") == set(), "Bambu Studio's icon was in the Dock"
        assert four.warning == one.warning and four.layers == one.layers and four.filament_changes == one.filament_changes
        own = [sliced.grams - sliced.wasted_grams for sliced in (one, four)]
        assert own[1] == pytest.approx(4 * own[0], rel=0.05)
        assert four.wasted_grams < 1.5 * one.wasted_grams + 0.01, "the copies share the changes of filament"
        assert four.seconds > one.seconds

        with zipfile.ZipFile(four.file) as archive:
            walls = outer_walls(archive.read("Metadata/plate_1.gcode").decode())
        layout = lay_out(Room((3, 3, 253, 253)), size, 4, len(four.filaments), supports)
        for place in layout.places:
            near = walls[(np.abs(walls - place) <= np.array(size[:2]) / 2 + 0.1).all(axis=1)]
            assert len(near) and np.allclose((near.min(axis=0) + near.max(axis=0)) / 2, place, atol=1), "one stands at each place"
        assert (np.abs(walls[:, None] - layout.places) <= np.array(size[:2]) / 2 + 0.1).all(axis=2).any(axis=1).all(), "and nothing elsewhere"
