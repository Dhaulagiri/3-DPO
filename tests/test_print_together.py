"""Different objects printed together on one bed: where they stand, what they are printed in, and that all of them or none are sliced."""

from itertools import combinations

import numpy as np
import pytest

from threedpo.copies import GAP_MM, Footprint, Room, does_not_fit, lay_out, lay_out_pieces

BED = Room((3, 3, 253, 253))
A_CORNER_TAKEN = Room((3, 3, 253, 253), ((-2, -2, 20, 30),))
TRAY, LID, CLIP = Footprint((100, 60, 25)), Footprint((104, 64, 3), 2), Footprint((20, 12, 8), 6)


def rects(standing, pieces) -> list[tuple[float, float, float, float]]:
    return [
        (*(place - np.array(piece.size[:2]) / 2).tolist(), *(place + np.array(piece.size[:2]) / 2).tolist())
        for piece, places in zip(pieces, standing.places)
        for place in places
    ]


def apart(a, b) -> float:
    return max(b[0] - a[2], a[0] - b[2], b[1] - a[3], a[1] - b[3])


@pytest.mark.parametrize("room", [BED, A_CORNER_TAKEN])
@pytest.mark.parametrize("filaments", [1, 2, 4])
@pytest.mark.parametrize(
    "pieces",
    [[TRAY, LID], [TRAY, LID, CLIP], [Footprint((5, 5, 5), 40), Footprint((120, 120, 50))], [Footprint((200, 50, 10), 3), Footprint((18, 90, 250))], [CLIP, TRAY, CLIP, LID]],
)
def test_pieces_keep_clear_of_one_another_the_edges_and_the_tower(room, filaments, pieces):
    standing = lay_out_pieces(room, pieces, filaments)

    assert standing.left_out == (0,) * len(pieces) and [len(places) for places in standing.places] == [piece.count for piece in pieces]
    found = rects(standing, pieces)
    assert all(apart(a, b) >= GAP_MM - 0.001 for a, b in combinations(found, 2))
    for left, front, right, back in found:
        assert left >= 2.999 and front >= 2.999 and right <= 253.001 and back <= 253.001
        assert all(apart((left, front, right, back), area) >= -0.001 for area in room.off_limits)
    assert (standing.tower is not None) == (filaments > 1)
    if standing.tower:
        x, y = standing.tower  # the tower itself was measured to reach at least this far from there
        assert all(apart(rect, (x - 3, y - 5, x + 26, y + 26)) >= GAP_MM - 0.001 for rect in found)


def test_the_first_piece_is_at_the_front_right_and_the_others_are_told_from_it():
    standing = lay_out_pieces(BED, [TRAY, LID])

    (tray,), lids = standing.places
    assert all(tray[0] > lid[0] or tray[1] < lid[1] for lid in lids), "the others are to its left or behind it"
    assert standing.offsets[0] == [[0, 0]] and standing.offsets[1] == np.round(lids - tray, 4).tolist()
    found = np.array(rects(standing, [TRAY, LID]))
    assert np.allclose([found[:, 0].min() + found[:, 2].max(), found[:, 1].min() + found[:, 3].max()], 256), "all of them are in the middle of the bed"


def test_one_piece_stands_as_its_copies_do():
    standing, layout = lay_out_pieces(BED, [Footprint((40, 20, 10), 4)], 2), lay_out(BED, (40, 20, 10), 4, 2)
    assert np.array_equal(standing.places[0], layout.places) and standing.tower == layout.tower and standing.fits == layout.fits
    assert lay_out_pieces(BED, [Footprint((120, 120, 10), 9)]).left_out == (5,)


def test_what_finds_no_room_is_named_and_the_rest_stand_as_they_would_without_it():
    pieces = [Footprint((200, 200, 10)), Footprint((100, 100, 10)), Footprint((30, 200, 10)), Footprint((120, 30, 10), 3)]
    standing = lay_out_pieces(BED, pieces)

    assert standing.left_out == (0, 1, 0, 1)
    assert does_not_fit(["tray", "lid", "rail", "clip"], pieces, standing.left_out) == (
        "“lid” does not fit on the bed with the rest. Only 2 of the 3 copies of “clip” fit on the bed with the rest."
    )
    assert does_not_fit(["tray", "lid"], [TRAY, LID], (0, 2)) == "None of the 2 copies of “lid” fit on the bed with the rest."
    assert does_not_fit(["tray", "lid"], [TRAY, LID], (0, 0)) == ""


def test_the_deepest_go_first_when_that_is_what_makes_them_fit():
    low, high = Footprint((100, 40, 10)), Footprint((100, 200, 10))
    standing = lay_out_pieces(BED, [low, high, low, high])
    assert standing.left_out == (0, 0, 0, 0)
    assert all(apart(a, b) >= GAP_MM - 0.001 for a, b in combinations(rects(standing, [low, high, low, high]), 2))


def test_a_first_piece_too_big_for_the_bed_is_still_given_a_place():
    standing = lay_out_pieces(BED, [Footprint((300, 300, 10)), TRAY])
    assert standing.left_out == (1, 0) and standing.places[0].tolist() == [[128, 128]]


# ---------------------------------------------------------------- slicing

import json  # noqa: E402
import re  # noqa: E402
import shutil  # noqa: E402
import zipfile  # noqa: E402
from dataclasses import replace  # noqa: E402
from pathlib import Path  # noqa: E402
from xml.etree import ElementTree  # noqa: E402

import coloured_designs  # noqa: E402
import model_files  # noqa: E402
from conftest import MACHINE, REAL_STUDIO, set_mode  # noqa: E402
from dock import DockWatch  # noqa: E402

from threedpo import cli, worker  # noqa: E402
from threedpo.bodies import Printing, saved  # noqa: E402
from threedpo.config import load_config  # noqa: E402
from threedpo.design import build  # noqa: E402
from threedpo.slicer import Piece, SliceError, slice_model, slice_pieces  # noqa: E402

USUAL = "#00AE42"  # what Bambu Studio colours a filament that has no colour


def box(folder: Path, name: str, size) -> Path:
    folder.mkdir(parents=True, exist_ok=True)
    return model_files.write_stl(folder / name, model_files.triangles(model_files.box(*size)))


@pytest.fixture
def tray(project):
    return box(project / "designs" / "tray" / "out", "part.stl", TRAY.size)


@pytest.fixture
def lid(project):
    return Piece("lid", box(project / "kept" / "lid", "part.stl", LID.size), printing=Printing("Test PLA", colour="#2F5FD0"), copies=2)


@pytest.fixture
def dot(project):
    """A design in two colours, as the app keeps it for another design's print."""
    folder, script = project / "kept" / "dot", project / "dot.py"
    script.write_text(coloured_designs.DOT)
    build(script, folder, (256, 256, 256))
    kept = {"name": "dot", "filament": "Test PLA", "colour": None, "bodies": [{"label": "block", "colour": "#FFFFFF"}, {"label": "dot", "colour": "#E4572E", "filament": "Test PLA"}]}
    (folder / "piece.json").write_text(json.dumps(kept))
    return folder


def made(project: Path) -> tuple[dict[str, list[list[float]]], ElementTree.Element, dict]:
    """Where each object of a project stands, by its name, with the project's own settings."""
    with zipfile.ZipFile(project) as archive:
        shape = archive.read("3D/3dmodel.model").decode()
        placed = ElementTree.fromstring(archive.read("Metadata/model_settings.config"))
        settings = json.loads(archive.read("Metadata/project_settings.config"))
    names = {item.get("id"): item.find("metadata[@key='name']").get("value") for item in placed.findall("object")}
    places: dict[str, list[list[float]]] = {}
    for number, transform in re.findall(r'<item objectid="(\d+)" transform="([^"]+)"', shape):
        places.setdefault(names[number], []).append([float(v) for v in transform.split()[9:11]])
    return places, placed, settings


def test_different_designs_are_sliced_together_where_the_layout_has_them(project, tray, lid):
    sliced = slice_model(replace(load_config(project), colour="#FFFFFF"), tray, tray.parent, "tray", others=[lid])

    places, placed, settings = made(tray.parent / "presets" / "model.3mf")
    standing = lay_out_pieces(BED, [TRAY, LID], 2)
    assert places == {"tray": standing.places[0].tolist(), "lid": standing.places[1].tolist()}
    assert [item.find("metadata[@key='extruder']").get("value") for item in placed.findall("object")] == ["1", "2"], "each in its own filament"
    assert settings["filament_colour"] == ["#FFFFFF", "#2F5FD0"]
    assert [float(settings[key][0]) for key in ("wipe_tower_x", "wipe_tower_y")] == list(standing.tower)
    numbers = [item.get("value") for item in placed.iter("metadata") if item.get("key") == "identify_id"]
    assert numbers == ["1", "2", "3"], "the printer can skip each by itself"
    assert sliced.copies == 1 and sliced.others == [{"name": "lid", "copies": 2, "slot": 2, "bodies": []}]
    assert [used.colour for used in sliced.filaments] == ["#FFFFFF", "#2F5FD0"]
    assert json.loads((tray.parent / "slice.json").read_text())["others"] == sliced.others
    assert (tray.parent / "slicer.log").read_text().count("runs as process") == 1


def test_the_same_filament_and_colour_share_a_slot_however_each_design_says_it(project, tray, lid, dot):
    plain = Piece("plain", lid.model, printing=Printing("Test PLA @Test", colour=USUAL.lower()))
    sliced = slice_model(load_config(project), tray, tray.parent, "tray", copies=2, others=[lid, Piece.read(dot), plain])

    _, placed, settings = made(tray.parent / "presets" / "model.3mf")
    assert settings["filament_colour"] == [USUAL, "#2F5FD0", "#FFFFFF", "#E4572E"]
    assert [item.find("metadata[@key='extruder']").get("value") for item in placed.findall("object")] == ["1", "2", "3", "1"]
    assert [part.find("metadata[@key='extruder']").get("value") for part in placed.findall("object")[2].findall("part")] == ["3", "4"]
    assert sliced.copies == 2 and [other["slot"] for other in sliced.others] == [2, 3, 1]
    assert [body["slot"] for body in sliced.others[1]["bodies"]] == [3, 4]


def test_more_filaments_together_than_the_printer_changes_between_are_refused_before_slicing(project, tray, lid, dot):
    config = replace(load_config(project), ams_slots=3)
    with pytest.raises(SliceError, match="Together, what is on the bed needs 4 filaments, and the printer can change between 3; use fewer colors, or print them separately"):
        slice_model(config, tray, tray.parent, "tray", others=[lid, Piece.read(dot)])
    assert not (tray.parent / "slicer.log").exists(), "Bambu Studio was not started"
    slice_model(config, tray, tray.parent, "tray", others=[Piece.read(dot)])


def test_materials_that_cannot_share_a_plate_are_refused_before_slicing(project, fake_studio, tray, lid):
    resources = fake_studio / "Contents/Resources"
    (resources / "info").mkdir()
    (resources / "info/filament_info.json").write_text(json.dumps({"high_temp_filament": ["ABS"], "low_temp_filament": ["PLA"], "high_low_compatible_filament": ["PP"]}))
    for name, kind in (("Test ABS", "ABS"), ("Test PP", "PP")):
        preset = {"name": f"{name} @Test", "filament_type": [kind], "instantiation": "true", "compatible_printers": [MACHINE]}
        (resources / "profiles/BBL/filament" / f"{name}.json").write_text(json.dumps(preset))

    hot = replace(lid, printing=Printing("Test ABS"))
    with pytest.raises(SliceError, match="Test ABS and Test PLA cannot be printed on one plate: ABS prints much hotter than PLA. Print them separately"):
        slice_model(load_config(project), tray, tray.parent, "tray", others=[hot])
    assert not (tray.parent / "slicer.log").exists(), "Bambu Studio was not started"
    slice_model(load_config(project), tray, tray.parent, "tray", others=[replace(lid, printing=Printing("Test PP"))])
    with pytest.raises(SliceError, match="No filament preset 'Test PETG' for Test Printer 0.4 nozzle.*Something on the bed is to be printed in it"):
        slice_model(load_config(project), tray, tray.parent, "tray", others=[replace(lid, printing=Printing("Test PETG"))])


def test_what_does_not_all_fit_is_not_sliced_and_says_what_does_not(project, tray, lid):
    with pytest.raises(SliceError, match="Only 4 of the 5 copies of “lid” fit on the bed with the rest. Nothing was sliced. Print fewer, or print them separately"):
        slice_model(load_config(project), tray, tray.parent, "tray", copies=2, others=[replace(lid, copies=5)], title="Tray")
    assert not (tray.parent / "tray.gcode.3mf").exists()
    with pytest.raises(SliceError, match="“big” does not fit on the bed with the rest"):
        slice_model(load_config(project), tray, tray.parent, "tray", others=[Piece("big", box(tray.parent, "big.stl", (240, 240, 5)), printing=Printing("Test PLA"))])


@pytest.mark.parametrize("mode", ["refuses", "error"])
def test_one_is_never_sliced_in_place_of_all(project, fake_studio, tray, lid, mode):
    set_mode(fake_studio, mode)
    with pytest.raises(SliceError):
        slice_model(load_config(project), tray, tray.parent, "tray", others=[lid])
    assert not (tray.parent / "tray.gcode.3mf").exists()


def test_what_cannot_be_printed_together_is_refused(project, tray, lid, dot):
    config = load_config(project)
    with pytest.raises(SliceError, match="Objects printed together are printed the way up they were modeled"):
        slice_model(config, tray, tray.parent, "tray", auto_orient=True, others=[lid])
    with pytest.raises(SliceError, match="more than can be printed at once"):
        slice_model(config, tray, tray.parent, "tray", copies=150, others=[replace(lid, copies=51)])
    (dot / "bodies" / "2.stl").unlink()
    with pytest.raises(SliceError, match="What is kept of “dot” is incomplete. Remove it from the print and add it again"):
        Piece.read(dot)
    with pytest.raises(SliceError, match="cannot be read"):
        Piece.read(tray.parent)


def test_the_pieces_of_one_design_are_sliced_together_without_the_design_itself(project, tray):
    """What the next feature needs: an object too big for the bed, cut into pieces that share one."""
    out = tray.parent
    halves = [Piece(f"tray, piece {number}", box(out / "pieces", f"{number}.stl", size), printing=Printing("Test PLA")) for number, size in enumerate([(120, 60, 25), (80, 60, 25)], 1)]

    sliced = slice_pieces(load_config(project), halves, out, "tray")

    places, _, settings = made(out / "presets" / "model.3mf")
    standing = lay_out_pieces(BED, [Footprint((120, 60, 25)), Footprint((80, 60, 25))])
    assert places == {"tray, piece 1": standing.places[0].tolist(), "tray, piece 2": standing.places[1].tolist()}
    assert len(sliced.filaments) == 1 and "wipe_tower_x" not in settings, "one filament, so no tower"
    assert sliced.file == out / "tray.gcode.3mf" and [other["name"] for other in sliced.others] == ["tray, piece 2"]


def test_the_command_line_prints_designs_together(project, capsys, monkeypatch):
    for name, source in (("tray", coloured_designs.DOT), ("lid", coloured_designs.DOT.replace("LENGTH = 40", "LENGTH = 60"))):
        script = project / "designs" / name / "part.py"
        script.parent.mkdir()
        script.write_text(source)
    monkeypatch.setattr("sys.argv", ["3dpo", "slice", "tray", "--with", "lid:3"])
    monkeypatch.chdir(project)

    cli.main()

    said = capsys.readouterr().out
    assert "  with:     lid, 3 copies\n            one printer, plate, quality and supports for all of them; each keeps its own colors\n" in said
    places, _, settings = made(project / "designs" / "tray" / "out" / "presets" / "model.3mf")
    assert [len(places[name]) for name in ("tray", "lid")] == [1, 3] and len(settings["filament_colour"]) == 2
    monkeypatch.setattr("sys.argv", ["3dpo", "slice", "tray", "--with", "lid:many"])
    with pytest.raises(SystemExit, match="--with expects DESIGN or DESIGN:N"):
        cli.main()


# ---------------------------------------------------------------- with the real program


def outer_walls(gcode: str) -> np.ndarray:
    """The middle of every line of an object's outside, in mm on the bed, and the filament it is printed in, from 0."""
    tool, x, y, outside, started, found = 0, 0.0, 0.0, False, False, []
    for line in gcode.splitlines():
        if change := re.match(r"T(\d)$", line.split(";")[0].strip()):
            tool = int(change[1])  # the first is loaded before the first layer
        elif not started:
            started = line.startswith("; CHANGE_LAYER")
        elif line.startswith("; FEATURE:"):
            outside = "Outer wall" in line
        elif re.match(r"G[123] ", line):
            to = {axis: float(value) for axis, value in re.findall(r"([XYE])(-?[\d.]+)", line.split(";")[0])}
            before, (x, y) = (x, y), (to.get("X", x), to.get("Y", y))
            if outside and to.get("E", 0) > 0 and ("X" in to or "Y" in to):
                found.append([(x + before[0]) / 2, (y + before[1]) / 2, tool])
    return np.array(found)


def printed_at(walls: np.ndarray, pieces: list[Footprint], standing) -> list[list[set[int]]]:
    """Checks that one object is printed at each place the layout has, and nothing anywhere else. The
    filaments the outside of each is printed in, by piece."""
    claimed, tools = np.zeros(len(walls), dtype=int), []
    for piece, places in zip(pieces, standing.places):
        tools.append([])
        for place in places:
            inside = (np.abs(walls[:, :2] - place) <= np.array(piece.size[:2]) / 2 + 0.1).all(axis=1)
            near = walls[inside, :2]
            assert len(near) and np.allclose((near.min(axis=0) + near.max(axis=0)) / 2, place, atol=0.5), "one stands at each place"
            assert np.allclose(np.ptp(near, axis=0), np.array(piece.size[:2]) - 0.42, atol=0.3), "and it is as big as it was modeled"
            claimed += inside
            tools[-1].append({int(tool) for tool in walls[inside, 2]})
    assert (claimed == 1).all(), "nothing is printed anywhere else, and no two share any of the bed"
    return tools


@pytest.mark.skipif(not REAL_STUDIO.exists(), reason="Bambu Studio is not installed")
def test_different_designs_are_really_printed_where_the_app_shows_them_each_in_its_own_colours(tmp_path):
    """A tray, two of its lid in another colour, and a design in two colours of which one is the tray's.
    Then a bed with as many tiles beside the tray as the layout says fit."""
    shutil.copy(Path(__file__).parent.parent / "printer.toml", tmp_path)
    config = replace(load_config(tmp_path), colour="#FFFFFF")
    room = worker._printer(tmp_path)[2]
    tray, lid, tile = Footprint((60, 40, 10)), Footprint((64, 44, 3), 2), Footprint((30, 30, 2))
    model = box(tmp_path, "tray.stl", tray.size)
    blue = Printing("Bambu PLA Basic", colour="#2F5FD0")
    dot, script = tmp_path / "dot", tmp_path / "part.py"
    script.write_text(coloured_designs.DOT)
    build(script, dot, (256, 256, 256))
    others = [Piece("lid", box(tmp_path, "lid.stl", lid.size), printing=blue, copies=2), Piece("dot", bodies=saved(dot), printing=Printing("Bambu PLA Basic"))]

    with DockWatch() as shown:
        sliced = slice_model(config, model, tmp_path / "three", "tray", others=others)

    assert shown.shown(tmp_path / "three" / "slicer.log") == set(), "Bambu Studio's icon was in the Dock"
    assert sliced.warning == "" and [used.colour for used in sliced.filaments] == ["#FFFFFF", "#2F5FD0", "#E4572E"]
    with zipfile.ZipFile(sliced.file) as archive:
        gcode = archive.read("Metadata/plate_1.gcode").decode()
        info = ElementTree.fromstring(archive.read("Metadata/slice_info.config"))
    assert [used.get("color") for used in info.iter("filament")] == ["#FFFFFF", "#2F5FD0", "#E4572E"]
    assert len(info.findall("plate/object")) == 4 and "; FEATURE: Prime tower" in gcode
    pieces = [tray, lid, Footprint((40, 20, 5))]
    tools = printed_at(outer_walls(gcode), pieces, lay_out_pieces(room, pieces, 3))
    assert tools == [[{0}], [{1}, {1}], [{0, 2}]], "each in its own filaments, and the white ones share a slot"

    count = next(n for n in range(1, 200) if any(lay_out_pieces(room, [tray, replace(tile, count=n + 1)], 2).left_out))
    tiles = Piece("tile", box(tmp_path, "tile.stl", tile.size), printing=blue, copies=count)
    with pytest.raises(SliceError, match=f"Only {count} of the {count + 1} copies of “tile” fit on the bed with the rest. Nothing was sliced"):
        slice_model(config, model, tmp_path / "over", "tray", others=[replace(tiles, copies=count + 1)])
    assert "runs as process" not in (tmp_path / "over" / "slicer.log").read_text(), "Bambu Studio was not started"

    full = slice_model(config, model, tmp_path / "full", "tray", others=[tiles])

    assert count > 30 and full.warning == "" and len(full.filaments) == 2
    with zipfile.ZipFile(full.file) as archive:
        walls = outer_walls(archive.read("Metadata/plate_1.gcode").decode())
    pieces = [tray, replace(tile, count=count)]
    assert printed_at(walls, pieces, lay_out_pieces(room, pieces, 2)) == [[{0}], [{1}] * count]
