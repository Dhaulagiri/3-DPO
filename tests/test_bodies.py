"""Designs in several colours: which bodies a design has, the checks that make them printable, and
what is left for the slicer."""

import json
import shutil
from pathlib import Path

import coloured_designs
import pytest
import trimesh
from matplotlib.image import imread

from threedpo import pkvm
from threedpo.bodies import Printing, SavedBody, assign, bodies_of, saved
from threedpo.config import BodyChoice
from threedpo.design import build, run_design
from threedpo.render import render

REPO = Path(__file__).parent.parent
BED = (256, 256, 256)
PLA = Printing("Test PLA")
BLOCK = "block = Pos(0, 0, 2.5) * Box(40, 20, 5)\nblock.label, block.color = 'block', Color('white')\n"


def write(tmp_path, source):
    script = tmp_path / "widget" / "part.py"
    script.parent.mkdir(exist_ok=True)
    script.write_text(source if source.startswith('"""') else "from build123d import *\n" + source)
    return script


def built(tmp_path, source, printing=PLA):
    return build(write(tmp_path, source), tmp_path / "out", BED, printing=printing)[0]


def bodies(tmp_path, source):
    return [(body.label, body.colour) for body in bodies_of(run_design(write(tmp_path, source))[0])]


def said(result):
    return {check.name: (check.status, check.detail) for check in result.checks}


# ---------------------------------------------------------------- what a design's bodies are


def test_each_labelled_and_coloured_child_is_a_body(tmp_path):
    assert bodies(tmp_path, coloured_designs.DOT) == [("block", "#FFFFFF"), ("dot", "#E4572E")]
    assert bodies(tmp_path, coloured_designs.NAME_TAG) == [("tag", "#F7F3E8"), ("name", "#1A1A1A"), ("rim", "#FFA500")]


def test_a_body_can_be_a_group_or_have_its_colour_from_one(tmp_path):
    source = """
left, right = Pos(-10, 0, 0) * Box(5, 5, 5), Pos(10, 0, 0) * Box(5, 5, 5)
eyes = Compound(label="eyes", children=[left, right])
eyes.color = Color("black")
nose, mouth = Box(2, 2, 2), Pos(0, 5, 0) * Box(2, 2, 2)
nose.label, mouth.label = "nose", "mouth"
face = Compound(children=[nose, mouth])
face.color = Color("red")
part = Compound(children=[eyes, face])
"""
    assert bodies(tmp_path, source) == [("eyes", "#000000"), ("nose", "#FF0000"), ("mouth", "#FF0000")]


def test_a_body_without_a_name_gets_one(tmp_path):
    source = "a, b = Box(5, 5, 5), Pos(5, 0, 0) * Box(5, 5, 5)\na.color = Color('red')\npart = Compound(children=[a, b])\n"

    assert bodies(tmp_path, source) == [("Body 1", "#FF0000"), ("Body 2", None)]


@pytest.mark.parametrize(
    "source",
    [
        "part = Box(20, 10, 5)\n",
        "part = Box(20, 10, 5)\npart.label, part.color = 'block', Color('red')\n",
        "a = Box(20, 10, 5)\na.label, a.color = 'block', Color('red')\npart = Compound(children=[a])\n",
        "part = Compound(children=[Box(5, 5, 5), Pos(20, 0, 0) * Box(5, 5, 5)])\n",
        "part = Box(5, 5, 5) + Pos(20, 0, 0) * Box(5, 5, 5)\n",
        "with BuildPart() as part:\n    Box(20, 10, 5)\n",
    ],
)
def test_a_part_that_is_not_in_several_named_or_coloured_bodies_is_in_one_filament(tmp_path, source):
    result = built(tmp_path, source)

    assert result.bodies == [] and result.filaments == [{"slot": 1, "name": "Test PLA", "colour": None}]
    assert [check.name for check in result.checks] == [
        "valid solid", "solid count", "size", "volume", "fits printer", "watertight mesh", "mesh volume", "overhangs", "bed contact",
    ]  # fmt: skip
    assert not (tmp_path / "out" / "bodies").exists()


# ---------------------------------------------------------------- filaments


def test_bodies_in_the_same_filament_and_colour_share_a_slot(tmp_path):
    found = bodies_of(run_design(write(tmp_path, coloured_designs.NAME_TAG))[0])
    choices = {"rim": BodyChoice("#1A1A1A"), "tag": BodyChoice(filament="Test PETG")}

    listed, filaments = assign(found, Printing("Test PLA", choices))

    assert [(body["label"], body["colour"], body["design_colour"], body["slot"]) for body in listed] == [
        ("tag", "#F7F3E8", "#F7F3E8", 1),
        ("name", "#1A1A1A", "#1A1A1A", 2),
        ("rim", "#1A1A1A", "#FFA500", 2),
    ]
    assert filaments == [{"slot": 1, "name": "Test PETG", "colour": "#F7F3E8"}, {"slot": 2, "name": "Test PLA", "colour": "#1A1A1A"}]


# ---------------------------------------------------------------- checks


@pytest.mark.parametrize("source", [coloured_designs.DOT, coloured_designs.NAME_TAG])
def test_the_example_designs_pass_every_check(tmp_path, source):
    result = built(tmp_path, source)

    assert {check.name: check.detail for check in result.checks if check.status != "ok"} == {}
    assert ["bodies apart", "bodies held", "colours", "colour detail", "colour changes"] == [check.name for check in result.checks][2:7]


def test_the_bumblebee_passes_every_check_but_the_one_on_changes(tmp_path):
    result, _ = build(REPO / "designs" / "bumblebee" / "part.py", tmp_path / "out", BED, printing=PLA)

    assert {check.name: check.status for check in result.checks if check.status != "ok"} == {"colour changes": "warn"}, "its face takes it to 23"
    assert [(body["label"], body["slot"]) for body in result.bodies] == [
        ("head", 1), ("yellow stripes", 1), ("black stripes", 2), ("collar and wings", 3), ("face", 2), ("feeler tips", 2),
    ]
    assert result.colour_cost["changes"] == 23, "as Bambu Studio made of it"


def test_size_volume_and_overhangs_are_of_the_whole_part(tmp_path):
    result = built(tmp_path, coloured_designs.DOT)

    assert result.size == (40, 20, 5) and result.volume_mm3 == 4000
    assert said(result)["overhangs"] == ("ok", "0 mm2 of steep overhang")  # the hole under the dot is no overhang
    assert trimesh.load_mesh(result.stl).body_count == 1


def test_bodies_that_overlap_fail(tmp_path):
    source = BLOCK + "dot = Pos(0, 0, 4.5) * Box(4, 4, 1)\ndot.label, dot.color = 'dot', Color('red')\npart = Compound(children=[block, dot])\n"

    status, detail = said(built(tmp_path, source))["bodies apart"]

    assert status == "fail" and detail == "“block” and “dot” share 16.00 mm3; cut one out of the other"


@pytest.mark.parametrize("place", ["Pos(0, 0, 8)", "Pos(22, 12, 7)"])  # above the block, and touching it at one corner
def test_a_body_that_is_joined_to_nothing_fails(tmp_path, place):
    source = BLOCK + f"dot = {place} * Box(4, 4, 4)\ndot.label, dot.color = 'dot', Color('red')\npart = Compound(children=[block, dot])\n"

    status, detail = said(built(tmp_path, source))["bodies held"]

    assert status == "fail" and detail.startswith("“dot” neither rests on the bed nor touches")


def test_bodies_that_stand_apart_on_the_bed_are_a_warning(tmp_path):
    source = BLOCK + "dot = Pos(40, 0, 2.5) * Box(5, 5, 5)\ndot.label, dot.color = 'dot', Color('red')\npart = Compound(children=[block, dot])\n"

    assert said(built(tmp_path, source))["bodies held"] == ("warn", "the bodies come off the bed as 2 separate pieces")


def test_more_colours_than_the_ams_holds_fail(tmp_path):
    stack = "bodies = [Pos(0, 0, 2 * i + 1) * Box(20, 20, 2) for i in range(5)]\nfor i, body in enumerate(bodies):\n    body.label, body.color = f'layer {i}', Color(i / 5, 0, 0)\npart = Compound(children=bodies)\n"

    assert said(built(tmp_path, stack))["colours"] == ("fail", "5 filaments, and the printer can change between 4; use fewer colors")
    assert said(built(tmp_path, stack, Printing("Test PLA", slots=8)))["colours"][0] == "ok"


@pytest.mark.parametrize("slots", [0, 1])
def test_a_printer_without_an_ams_prints_in_one_colour(tmp_path, slots):
    result = said(built(tmp_path, coloured_designs.DOT, Printing("Test PLA", slots=slots)))
    assert result["colours"] == ("fail", "2 filaments, and the printer has no AMS to change between them; use one color")

    same = Printing("Test PLA", {"dot": BodyChoice("#FFFFFF")}, slots=slots)
    assert said(built(tmp_path, coloured_designs.DOT, same))["colours"][0] == "ok"


def test_a_body_without_a_colour_and_two_of_one_name_are_warnings(tmp_path):
    plain = BLOCK + "dot = Pos(0, 0, 6) * Box(4, 4, 2)\ndot.label = 'dot'\npart = Compound(children=[block, dot])\n"
    twice = BLOCK + "dot = Pos(0, 0, 6) * Box(4, 4, 2)\ndot.label, dot.color = 'block', Color('red')\npart = Compound(children=[block, dot])\n"

    assert said(built(tmp_path, plain))["colours"] == ("warn", "“dot” has no color; give it one")
    assert said(built(tmp_path, twice))["colours"][0] == "warn"


@pytest.mark.parametrize(
    ("shape", "status", "words"),
    [
        ("Pos(0, 0, 4.9) * Box(6, 6, 0.2)", "warn", "less than 2 layers deep, so what is under it may show; make it at least 0.4 mm deep"),
        ("Pos(0, 0, 4.7) * Box(12, 0.3, 0.6)", "warn", "narrower than the 0.4 mm nozzle in places"),
        ("Pos(0, 0, 4.8) * Box(6, 6, 0.4)", "ok", "every body is deep and wide enough"),
        ("Pos(0, 0, 4.7) * Box(12, 0.5, 0.6)", "ok", "every body is deep and wide enough"),
    ],
)
def test_a_colour_too_shallow_or_too_narrow_is_a_warning(tmp_path, shape, status, words):
    source = BLOCK + f"dot = {shape}\nblock = block - dot\nblock.label, block.color = 'block', Color('white')\ndot.label, dot.color = 'dot', Color('red')\npart = Compound(children=[block, dot])\n"

    found, detail = said(built(tmp_path, source))["colour detail"]

    assert found == status and words in detail


def test_a_body_with_a_hole_in_its_mesh_fails(tmp_path, monkeypatch):
    whole = SavedBody.mesh
    monkeypatch.setattr(SavedBody, "mesh", lambda body: (whole(body)[0], whole(body)[1][body.label == "dot" :]))

    assert said(built(tmp_path, coloured_designs.DOT))["watertight mesh"] == ("fail", "the exported mesh of “dot” has open edges")


def test_a_ball_whose_pole_lies_on_the_surface_leaves_no_hole(tmp_path):
    """The kernel writes triangles without area there."""
    source = BLOCK + """
ball = Plane((0, 0, 5), z_dir=(1, 0, 0)) * Sphere(6) & Pos(0, 0, 10) * Box(40, 20, 10)
ball.label, ball.color = 'ball', Color('red')
part = Compound(children=[block, ball])
"""
    assert said(built(tmp_path, source))["watertight mesh"] == ("ok", "the exported mesh of every body is closed")


# ---------------------------------------------------------------- files


def test_the_bodies_are_left_for_the_slicer_standing_on_the_bed(tmp_path):
    # build123d moves a compound without its children.
    raised = coloured_designs.DOT.replace("part = Compound(", "part = Pos(0, 0, 10) * Compound(")
    result = built(tmp_path, raised)

    block, dot = saved(tmp_path / "out")
    meshes = [trimesh.load_mesh(body.stl) for body in (block, dot)]

    assert [(body.label, body.colour) for body in (block, dot)] == [("block", "#FFFFFF"), ("dot", "#E4572E")]
    assert all(mesh.is_watertight for mesh in meshes)
    assert meshes[0].bounds[:, 2].tolist() == [0, 5]
    assert meshes[1].bounds[:, 2] == pytest.approx([4.2, 5], abs=1e-5)
    report = json.loads((tmp_path / "out" / "report.json").read_text())
    assert report["bodies"] == result.bodies and report["filaments"] == result.filaments


def test_a_design_that_becomes_one_colour_leaves_no_bodies_behind(tmp_path):
    built(tmp_path, coloured_designs.DOT)
    built(tmp_path, "part = Box(20, 10, 5)\n")

    assert saved(tmp_path / "out") == []


def test_the_viewport_mesh_says_which_body_each_face_is_of(tmp_path):
    built(tmp_path, coloured_designs.DOT, Printing("Test PLA", {"dot": BodyChoice("#00FF00")}))
    header, _ = pkvm.read(tmp_path / "out" / "part.pkvm")

    assert header["bodies"] == [{"label": "block", "colour": "#FFFFFF"}, {"label": "dot", "colour": "#00FF00"}]
    tops = [face["body"] for face in header["faces"] if face["type"] == "plane"]
    assert sorted(tops) == [0] * 7 + [1]  # the dot's underside is the floor of its hole, which is the block's
    assert all("body" in face for face in header["faces"])


def test_the_viewport_mesh_of_one_solid_says_nothing_of_bodies(tmp_path):
    built(tmp_path, "part = Box(20, 10, 5)\n")
    header, _ = pkvm.read(tmp_path / "out" / "part.pkvm")

    assert "bodies" not in header and not any("body" in face for face in header["faces"])


def test_the_preview_shows_the_colours(tmp_path):
    script = write(tmp_path, coloured_designs.DOT)
    result, part = build(script, tmp_path / "out", BED, printing=PLA)

    sheet = imread(render(part, "dot", tmp_path / "preview.png", result.bodies))

    assert ((sheet[:, :, 0] > 0.7) & (sheet[:, :, 2] < 0.3)).sum() > 1000
    shutil.rmtree(script.parent)


# ---------------------------------------------------------------- a mesh design in several colours

# A block with two domes on top, as a design made from an imported model has it: meshes, not CAD.
MESH_EYES = '''from build123d import *
from manifold3d import Manifold
from threedpo import meshdoc

EXPECT = {"size": (40, 20, 14), "volume": (0.98 * 8268, 1.02 * 8268)}  # the block and two half balls
part = meshdoc.box(40, 20, 10) + Manifold.sphere(4, 64).translate((-8, 0, 10)) + Manifold.sphere(4, 64).translate((8, 0, 10))
eyes = part ^ meshdoc.box(60, 30, 10, z0=10.5)
part = meshdoc.bodies(meshdoc.Body("body", "#6FA36B", part - eyes), meshdoc.Body("eyes", "black", eyes))
'''


def test_a_mesh_design_in_several_colours_is_checked_sliced_and_drawn_by_its_bodies(tmp_path):
    result = built(tmp_path, MESH_EYES)

    assert said(result)["bodies apart"][0] == "ok" and said(result)["bodies held"][0] == "ok"
    assert all(check.status == "ok" for check in result.checks), said(result)
    assert [(body["label"], body["colour"], body["slot"]) for body in result.bodies] == [("body", "#6FA36B", 1), ("eyes", "#000000", 2)]
    assert result.colour_cost["changes"] == 1 and result.colour_cost["main"] == "body"
    body, eyes = saved(tmp_path / "out")
    assert trimesh.load_mesh(body.stl).bounds[:, 2] == pytest.approx([0, 10.5], abs=1e-4)
    assert trimesh.load_mesh(eyes.stl).bounds[:, 2] == pytest.approx([10.5, 14], abs=1e-4)
    header, _ = pkvm.read(tmp_path / "out" / "part.pkvm")
    assert header["bodies"] == [{"label": "body", "colour": "#6FA36B"}, {"label": "eyes", "colour": "#000000"}]
    assert [face["body"] for face in header["faces"]] == [0, 1] and not header["cad"]


def test_a_mesh_design_in_one_body_is_in_one_filament(tmp_path):
    source = MESH_EYES.replace(', meshdoc.Body("eyes", "black", eyes))', ")")

    assert built(tmp_path, source).bodies == [] and saved(tmp_path / "out") == []


def test_a_mesh_design_s_bodies_that_overlap_fail(tmp_path):
    status, detail = said(built(tmp_path, MESH_EYES.replace("part - eyes", "part")))["bodies apart"]

    assert status == "fail" and "“body” and “eyes” share" in detail


def test_a_mesh_design_s_body_joined_to_nothing_fails(tmp_path):
    status, detail = said(built(tmp_path, MESH_EYES.replace('"black", eyes)', '"black", eyes.translate((0, 0, 5)))')))["bodies held"]

    assert status == "fail" and "“eyes” neither rests on the bed" in detail


def test_the_preview_of_a_mesh_design_shows_its_colours(tmp_path):
    script = write(tmp_path, MESH_EYES.replace('"black"', '"red"'))
    result, part = build(script, tmp_path / "out", BED, printing=PLA)

    sheet = imread(render(part, "eyes", tmp_path / "preview.png", result.bodies))

    assert ((sheet[:, :, 0] > 0.7) & (sheet[:, :, 2] < 0.3)).sum() > 1000
