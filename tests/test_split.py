"""An object too big for the printer, cut into pieces that print separately and go back together with pegs."""

import json
import re
from itertools import combinations

import manifold3d as m3d
import numpy as np
import pytest
from build123d import Box, Color, Compound, Cylinder, Pos, Sphere

from test_print_together import made
from threedpo import cli
from threedpo.bodies import Printing
from threedpo.config import BodyChoice
from threedpo.copies import Room
from threedpo.design import DesignError, as_trimesh
from threedpo.meshdoc import load_mesh, solid
from threedpo.modelfile import stl_triangles, weld
from threedpo.pkvm import read as read_pkvm
from threedpo.split import FOLDER, REPORT, Cut, _hole, bed_folder, clearance_for, peg, pieces_on, sliced_name, split

BED, ROOM = (256, 256, 256), Room((3, 3, 253, 253))
ONE, FOUR = Printing("Test PLA"), Printing("Test PLA", slots=4)


def shelf():
    return Pos(0, 0, 10) * Box(400, 120, 20)


def slab():
    return Pos(0, 0, 15) * Box(400, 300, 30)


def thin_box():
    return Pos(0, 0, 60) * Box(300, 150, 120) - Pos(0, 0, 62) * Box(296, 146, 120)


def sign():
    plate, letters = Pos(0, 0, 10) * Box(400, 60, 20), Pos(0, 0, 19) * Box(380, 30, 2)
    plate -= letters
    plate.label, plate.color = "plate", Color("white")
    letters.label, letters.color = "letters", Color("#E4572E")
    return Compound(children=[plate, letters])


def post():
    return Pos(0, 0, 250) * Cylinder(40, 500)


def cut(part, tmp_path, cuts=None, **options):
    return split(part, tmp_path, BED, ROOM, cuts, **({"printing": ONE} | options))


def mesh_in(folder) -> m3d.Manifold:
    if (folder / "part.stl").is_file():
        return load_mesh(folder / "part.stl")
    return m3d.Manifold.batch_boolean([load_mesh(file) for file in sorted((folder / "bodies").glob("*.stl"))], m3d.OpType.Add)


def holes_of(found) -> float:
    """The volume of every hole, worked out from the sizes of the pegs and not from the pieces."""
    total = 0.0
    for joint in found.joints:
        axis = "xyz".index(found.cuts[joint.cut - 1].axis)
        for across in joint.pegs:
            for number, way in zip(joint.pieces, (-1, 1)):
                assert not found.pieces[number - 1].turned
                tool = _hole(across, found.clearance, np.zeros(2), axis, 0.0, way, np.array([0, 0, 1.0])).mesh
                total += tool.trim_by_plane(tuple(way * np.eye(3)[axis]), 0).volume()
    return total


@pytest.mark.parametrize("make, cuts, pieces, beds", [(shelf, 1, 2, 1), (slab, 2, 4, 4), (thin_box, 1, 2, 2), (sign, 1, 2, 1), (post, 1, 2, 1)])
def test_the_fewest_cuts_make_pieces_that_fit_pass_and_add_up(make, cuts, pieces, beds, tmp_path):
    part = make()
    found = cut(part, tmp_path, printing=FOUR)

    assert (len(found.cuts), len(found.pieces), found.beds, found.problem) == (cuts, pieces, beds, "")
    for piece in found.pieces:
        assert piece.size[0] <= 250 and piece.size[1] <= 250 and piece.size[2] <= 256
        assert [check.name for check in piece.checks if check.status != "ok"] == []
        mesh = mesh_in(tmp_path / FOLDER / f"piece-{piece.number}")
        assert mesh.volume() == pytest.approx(piece.volume_mm3, rel=0.002)
        assert np.allclose(np.reshape(mesh.bounding_box(), (2, 3)), [[-piece.size[0] / 2, -piece.size[1] / 2, 0], [piece.size[0] / 2, piece.size[1] / 2, piece.size[2]]], atol=0.02)
    assert sum(piece.volume_mm3 for piece in found.pieces) + holes_of(found) == pytest.approx(part.volume, rel=1e-3)
    assert {piece.bed for piece in found.pieces} == set(range(1, beds + 1))


def test_a_joint_has_two_pegs_of_different_sizes_well_apart_inside_the_walls(tmp_path):
    found = cut(shelf(), tmp_path)

    assert [(joint.pieces, joint.pegs) for joint in found.joints] == [((1, 2), [10.0, 8.0])]
    assert [(peg.across, peg.count) for peg in found.pegs] == [(10.0, 1), (8.0, 1)]
    left = mesh_in(tmp_path / FOLDER / "piece-1").transform([[0, 1, 0, 0], [0, 0, 1, 0], [1, 0, 0, 0]])
    holes = [ring for ring in left.slice(95).to_polygons() if np.ptp(ring[:, 0]) < 20]
    middles = sorted((ring.min(axis=0) + ring.max(axis=0))[0] / 2 for ring in holes)
    assert len(holes) == 2 and middles[1] - middles[0] > 80
    assert all(ring[:, 1].min() > 1.2 and ring[:, 1].max() < 20 - 1.2 for ring in holes)


@pytest.mark.parametrize("across", [10, 6, 3])
@pytest.mark.parametrize("axis, up", [(0, (0, 0, 1)), (1, (0, 0, 1)), (2, (0, 0, 1)), (0, (1, 0, 0)), (1, (0, 0, -1))])
def test_a_peg_fits_its_hole_with_the_clearance(across, axis, up):
    """The peg pushed into a block with the hole: as far from its sides as was asked for, all the way round."""
    clearance, way = 0.15, 1
    block = m3d.Manifold.cube((60, 60, 60), True).translate(tuple(30.0 * way * np.eye(3)[axis]))
    hole = _hole(across, clearance, np.zeros(2), axis, 0.0, way, np.array(up, dtype=float))
    lying = solid(Pos(0, 0, -across / 2) * peg(across))
    upright = lying.transform(np.column_stack([np.eye(3)[[(i - axis) % 3 for i in range(3)]], np.zeros(3)]))
    left = block - hole.mesh

    assert (left ^ upright).volume() < 1e-6
    assert left.min_gap(upright, 2) == pytest.approx(clearance, abs=0.01)
    assert (left ^ upright.scale((1.1, 1.1, 1.1))).volume() > 0, "and it is no looser than that"
    assert sum(one.volume for one in hole.solids) >= hole.mesh.volume() - 1e-6


def test_a_joint_does_not_go_together_the_wrong_way_round(tmp_path):
    """Turned half round, the large peg meets the small hole."""
    found = cut(shelf(), tmp_path)
    right = mesh_in(tmp_path / FOLDER / "piece-2")
    x = -found.pieces[1].size[0] / 2
    rings = right.transform([[0, 1, 0, 0], [0, 0, 1, 0], [1, 0, 0, 0]]).slice(x + 3).to_polygons()
    small, large = sorted(np.ptp(ring[:, 0]) for ring in rings if np.ptp(ring[:, 0]) < 20)
    assert small == pytest.approx(8.3, abs=0.01) and large == pytest.approx(10.3, abs=0.01), "a 10 mm peg does not go into the hole of an 8 mm one"


def test_walls_too_thin_for_a_hole_get_no_pegs_and_it_says_so(tmp_path):
    found = cut(thin_box(), tmp_path)
    assert found.pegs == [] and [joint.pegs for joint in found.joints] == [[]]
    assert found.notes == ["No pegs between pieces 1 and 2: the walls there are too thin for a hole. Line up the edges by hand and glue them."]


def test_colors_stay_on_their_pieces_and_share_their_slots(tmp_path):
    found = cut(sign(), tmp_path, printing=Printing("Test PLA", {"letters": BodyChoice(colour="#112233")}, 4))
    for piece in found.pieces:
        assert [(body["label"], body["colour"]) for body in piece.bodies] == [("plate", "#FFFFFF"), ("letters", "#112233")]
        assert len(read_pkvm(tmp_path / FOLDER / f"piece-{piece.number}.pkvm")[0]["bodies"]) == 2
    assert {peg.bodies[0]["label"] for peg in found.pegs} == {"plate"}, "pegs are in the color of the most of it"
    letters = [np.ptp(weld(stl_triangles(tmp_path / FOLDER / f"piece-{n}" / "bodies" / "2.stl"))[0], axis=0) for n in (1, 2)]
    assert np.allclose(letters, [[190, 30, 2]] * 2, atol=0.01)


def test_a_mesh_design_is_cut_like_a_solid(tmp_path):
    part = as_trimesh(solid(shelf()))
    found = cut(part, tmp_path)
    assert (len(found.pieces), found.problem, [joint.pegs for joint in found.joints]) == (2, "", [[10.0, 8.0]])
    assert sum(piece.volume_mm3 for piece in found.pieces) + holes_of(found) == pytest.approx(part.volume, rel=1e-3)
    part.faces = part.faces[1:]
    with pytest.raises(DesignError, match="not closed"):
        cut(part, tmp_path)


def test_a_piece_is_turned_onto_its_cut_only_when_that_is_what_lets_it_stand(tmp_path):
    ball = Pos(0, 0, 150) * Sphere(150) - Pos(0, 0, -10) * Box(400, 400, 60)
    found = cut(ball, tmp_path)
    assert found.problem == "" and any(piece.turned for piece in found.pieces)
    assert all("stand on a cut face" in note for note in found.notes)
    assert not any(piece.turned for piece in cut(shelf(), tmp_path).pieces)


def test_pieces_are_named_by_where_they_are_from_the_front(tmp_path):
    assert [piece.name for piece in cut(slab(), tmp_path).pieces] == ["left, front", "right, front", "left, back", "right, back"]
    assert [piece.name for piece in cut(slab(), tmp_path, front="+Y").pieces] == ["right, back", "left, back", "right, front", "left, front"]
    assert [piece.name for piece in cut(post(), tmp_path).pieces] == ["bottom", "top"]
    long = Pos(0, 0, 5) * Box(900, 40, 10)
    assert [piece.name for piece in cut(long, tmp_path).pieces] == ["left", "second from the left", "third from the left", "right"]


def test_the_cuts_someone_chose_are_the_ones_made_or_it_says_what_is_wrong(tmp_path):
    found = cut(shelf(), tmp_path, [Cut("x", 60.0), Cut("x", -60.0)])
    assert [piece.size[0] for piece in found.pieces] == [140, 120, 140] and found.problem == ""

    big = cut(shelf(), tmp_path, [Cut("x", 100.0)])
    assert big.problem == "Piece 1 is still too big for the bed, which holds up to 250 x 250 x 256 mm. Move a cut, or add one."
    with pytest.raises(DesignError, match="still too big"):
        pieces_on(tmp_path, 1, ONE)

    for cuts, said in [
        ([Cut("x", 250)], "Cut 1 no longer goes through the object"),
        ([Cut("z", 2)], "within 5 mm of its end"),
        ([Cut("x", 0), Cut("x", 3)], "Cuts 1 and 2 are less than 5 mm apart"),
        ([], "1 to 12 cuts"),
        ([Cut("x", at) for at in range(-190, 190, 30)], "1 to 12 cuts"),
        ([Cut("x", at) for at in range(-150, 151, 50)] + [Cut("y", at) for at in (-30, 0, 30)], "These cuts make 32 pieces. It can be up to 24"),
    ]:
        with pytest.raises(DesignError, match=re.escape(said)):
            cut(shelf(), tmp_path, cuts)


def test_an_object_that_fits_is_cut_once_across_its_longest_side(tmp_path):
    found = cut(Pos(0, 0, 10) * Box(60, 100, 20), tmp_path)
    assert [cut.axis for cut in found.cuts] == ["y"] and len(found.pieces) == 2 and found.problem == ""


def test_a_cut_keeps_away_from_a_wall_that_lies_along_it(tmp_path):
    """A partition in the very middle, where the even cut would be: thick enough for pegs only beside it."""
    tray = Pos(0, 0, 20) * Box(400, 100, 40) - Pos(-100, 0, 25) * Box(190, 90, 40) - Pos(100, 0, 25) * Box(196, 90, 40)
    [one] = cut(tray, tmp_path).cuts
    assert one.axis == "x" and not -8 < one.at < 4


def test_two_colors_leave_room_for_the_tower(tmp_path):
    part = Pos(0, 0, 10) * Box(248, 480, 20)
    assert len(cut(part, tmp_path).pieces) == 2
    top = Pos(0, 0, 19) * Box(200, 400, 2)
    part -= top
    part.label, part.color, top.label, top.color = "base", Color("white"), "top", Color("black")
    found = cut(Compound(children=[part, top]), tmp_path, printing=FOUR)
    assert found.problem == "" and len(found.pieces) == 3


def test_parts_that_were_separate_stay_separate(tmp_path):
    found = cut(Compound([*shelf().solids(), *(Pos(-100, 100, 5) * Box(40, 40, 10)).solids()]), tmp_path)
    assert [piece.size for piece in found.pieces] == [(200, 120, 20), (40, 40, 10), (200, 120, 20)] or len(found.pieces) == 3
    assert [piece.name for piece in found.pieces].count("left, part 1") == 1


def test_the_beds_say_what_is_on_each_and_everything_is_on_one(tmp_path):
    found = cut(slab(), tmp_path)
    assert json.loads((tmp_path / FOLDER / REPORT).read_text())["order"] == found.order
    assert sorted(name for bed in found.order for name in bed) == sorted([f"piece-{n}" for n in (1, 2, 3, 4)] + ["peg-1", "peg-2"])
    pieces = [piece for bed in (1, 2, 3, 4) for piece in pieces_on(tmp_path, bed, ONE)]
    assert sum(piece.copies for piece in pieces) == 4 + sum(peg.count for peg in found.pegs) == 12
    for bed in range(1, found.beds + 1):
        rects = [(p.place, p.size) for p in found.pieces if p.bed == bed] + [(place, peg.size) for peg in found.pegs if peg.bed == bed for place in peg.places]
        for (a, one), (b, other) in combinations(rects, 2):
            assert max(abs(a[i] - b[i]) - (one[i] + other[i]) / 2 for i in (0, 1)) >= 5.99
    with pytest.raises(DesignError, match="has 4 beds, not 5"):
        pieces_on(tmp_path, 5, ONE)
    assert sliced_name("slab", 2) == "slab-bed-2"


def test_the_marks_of_the_cuts_go_round_the_object_where_it_is_cut(tmp_path):
    found = cut(slab(), tmp_path)
    for number, one in enumerate(found.cuts, 1):
        low, high = np.array(read_pkvm(tmp_path / FOLDER / f"cut-{number}.pkvm")[0]["bounds"])
        axis = "xyz".index(one.axis)
        assert low[axis] < one.at < high[axis] and high[axis] - low[axis] < 3
        assert all(high[i] - low[i] > (400, 300, 30)[i] for i in range(3) if i != axis)


def test_the_gap_suits_the_nozzle_and_how_tight_it_should_be():
    assert [clearance_for(nozzle) for nozzle in (0.2, 0.4, 0.6, 0.8)] == [0.1, 0.15, 0.2, 0.25]
    assert [clearance_for(0.4, fit) for fit in ("tight", "normal", "loose")] == [0.1, 0.15, 0.25]


# ---------------------------------------------------------------- slicing


def plank(project, name="plank", size="400, 230, 10"):
    script = project / "designs" / name / "part.py"
    script.parent.mkdir()
    script.write_text(f"from build123d import *\nEXPECT = {{'size': ({size}), 'volume': (1, 1e8)}}\npart = Pos(0, 0, 5) * Box({size})\n")
    return script.parent / "out"


def run(monkeypatch, project, *arguments):
    monkeypatch.setattr("sys.argv", ["3dpo", *arguments])
    monkeypatch.chdir(project)
    cli.main()


def test_the_command_line_slices_each_bed_into_a_file_of_its_own(project, capsys, monkeypatch):
    out = plank(project)
    with pytest.raises(SystemExit, match="too big for the printer, so it was not sliced. Add --split"):
        run(monkeypatch, project, "slice", "plank")
    capsys.readouterr()

    run(monkeypatch, project, "slice", "plank", "--split")

    said = capsys.readouterr().out
    assert "split into 2 pieces on 2 beds. The design is unchanged." in said and "as 2 separate prints" in said
    files = [bed_folder(out, bed) / f"plank-bed-{bed}.gcode.3mf" for bed in (1, 2)]
    assert all(file.is_file() for file in files) and not (out / "plank.gcode.3mf").exists()
    order = json.loads((out / FOLDER / REPORT).read_text())
    for bed, names in enumerate(order["order"], 1):
        places, _, _ = made(bed_folder(out, bed) / "presets" / "model.3mf")
        stood = {f"piece-{n}": [piece["place"]] for n, piece in enumerate(order["pieces"], 1)} | {f"peg-{n}": peg["places"] for n, peg in enumerate(order["pegs"], 1)}
        assert places == {name.replace("-", " ").capitalize(): stood[name] for name in names}

    run(monkeypatch, project, "send", "plank", "--bed", "2", "--dry-run")
    assert "plank-bed-2.gcode.3mf" in capsys.readouterr().out
    with pytest.raises(SystemExit, match="split over 2 beds, each a print of its own. Say which with --bed 1 to --bed 2"):
        run(monkeypatch, project, "send", "plank", "--dry-run")


def test_the_command_line_takes_cuts_and_refuses_what_does_not_go_with_a_split(project, capsys, monkeypatch):
    plank(project)
    run(monkeypatch, project, "slice", "plank", "--split", "--cut", "x=50", "--cut", "x=-50", "--pegs", "loose")
    said = capsys.readouterr().out
    assert "cut 1:    x = -50 mm" in said and "0.25 mm of room on each side" in said
    for arguments, why in [
        (["--split", "--copies", "2"], "printed once and by itself"), (["--cut", "x=0"], "go with --split"),
        (["--split", "--cut", "w=0"], "expects x, y or z"), (["--split", "--cut", "x=nan"], "expects x, y or z"),
        (["--split", "--cut", "x=150"], "still too big"),
    ]:  # fmt: skip
        with pytest.raises(SystemExit, match=why):
            run(monkeypatch, project, "slice", "plank", *arguments)
