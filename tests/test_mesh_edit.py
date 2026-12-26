import ast
import math
import runpy

import coloured_designs
import model_files
import pytest
from build123d import Cylinder

from threedpo import faces, mesh_edit, meshdoc
from threedpo.design import build
from threedpo.mesh_import import import_mesh


@pytest.fixture
def knob(tmp_path):
    import_mesh(model_files.knob_3mf(tmp_path), tmp_path, "knob")
    return tmp_path / "designs" / "knob" / "part.py"


def run(design):
    """The part of a mesh design, after checking it against the design's own EXPECT."""
    names = runpy.run_path(str(design))
    part, expect = meshdoc.whole(names["part"]), names["EXPECT"]
    assert meshdoc.size(part) == pytest.approx(expect["size"], abs=0.01)
    assert expect["volume"][0] <= part.volume() <= expect["volume"][1]
    assert expect["volume"][1] < 1.1 * expect["volume"][0]
    assert len(part.decompose()) == expect.get("solids", 1)
    return names["part"]


def tweak(design, old, new):
    text = design.read_text()
    assert old in text
    design.write_text(text.replace(old, new))


# ---------------------------------------------------------------- measuring


def test_measure_reports_the_knob_and_its_bore(knob):
    before = knob.read_text()
    found = mesh_edit.measure(mesh_edit.load_design(knob))

    assert found["size"] == [30, 30, 20] and found["bodies"] == 1
    assert found["flat_bottom_area_mm2"] == pytest.approx(math.pi * 15**2, rel=0.01)
    [bore] = found["openings"]
    assert bore["axis"] == "z" and bore["diameter"] == pytest.approx(8, abs=0.02)
    assert bore["centre"] == pytest.approx([0, 0, 14], abs=0.01)
    assert knob.read_text() == before


def test_openings_are_found_along_every_axis():
    block = meshdoc.box(40, 40, 40)
    hole = meshdoc.cylinder(3, 60, z0=-30)
    part = (
        block
        - hole.translate((12, -5, 20))
        - hole.rotate((0, 90, 0)).translate((0, 6, 30))
        - hole.rotate((90, 0, 0)).translate((-9, 0, 8))
    )

    found = {o["axis"]: o["centre"] for o in mesh_edit.measure(part)["openings"]}

    assert found["x"] == pytest.approx([0, 6, 30], abs=0.05)
    assert found["y"] == pytest.approx([-9, 0, 8], abs=0.05)
    assert found["z"] == pytest.approx([12, -5, 20], abs=0.05)


def test_a_hole_through_a_thin_flange_is_found():
    part = meshdoc.box(40, 40, 2) + meshdoc.box(10, 10, 60) - meshdoc.cylinder(2.5, 10, center=(14, 14), z0=-1)

    assert [o["diameter"] for o in mesh_edit.measure(part)["openings"]] == [pytest.approx(5, abs=0.02)]


def test_a_square_hole_is_not_a_circular_opening():
    assert mesh_edit.measure(meshdoc.box(20, 20, 5) - meshdoc.box(6, 6, 20, z0=-5))["openings"] == []


# ---------------------------------------------------------------- scaling and bases


def test_scale_by_a_factor(knob):
    assert mesh_edit.scale(knob, factor=1.5) == "Scaled to 150%."

    assert meshdoc.size(run(knob)) == pytest.approx((45, 45, 30), abs=0.01)
    tweak(knob, "SCALE_PERCENT = 150.0", "SCALE_PERCENT = 80.0")
    assert meshdoc.size(run(knob)) == pytest.approx((24, 24, 16), abs=0.01)


def test_scale_to_a_longest_side(knob):
    assert mesh_edit.scale(knob, longest_mm=50) == "Scaled to 50 mm on the longest side."
    assert max(meshdoc.size(run(knob))) == pytest.approx(50, abs=0.01)

    code = knob.read_text()
    assert mesh_edit.scale(knob, longest_mm=50) is None
    assert knob.read_text() == code


def test_add_base(knob):
    assert mesh_edit.add_base(knob, 2.0) == "Added a 2 mm base."
    assert meshdoc.size(run(knob)) == pytest.approx((30, 30, 22), abs=0.01)

    tweak(knob, "BASE_THICKNESS = 2.0", "BASE_THICKNESS = 3.5")
    tweak(knob, "BASE_MARGIN = 0.0", "BASE_MARGIN = 4.0")
    assert meshdoc.size(run(knob)) == pytest.approx((38, 38, 23.5), abs=0.05)


def test_a_base_joins_separate_feet_and_a_round_underside(tmp_path):
    feet = meshdoc.box(5, 5, 10, center=(-20, 0)) + meshdoc.box(5, 5, 10, center=(20, 3))
    ball = meshdoc.Manifold.sphere(10, 96).translate((0, 0, 10))
    for name, solid in (("feet", feet), ("ball", ball)):
        import_mesh(model_files.write_stl(tmp_path / f"{name}.stl", model_files.triangles(solid)), tmp_path, name)
        design = tmp_path / "designs" / name / "part.py"
        mesh_edit.add_base(design, 2, margin=1)
        part = run(design)
        assert len(part.decompose()) == 1
        assert mesh_edit.measure(part)["flat_bottom_area_mm2"] > 5


def test_steps_follow_each_other(knob):
    mesh_edit.scale(knob, factor=2)
    mesh_edit.add_base(knob, 2, margin=3)
    mesh_edit.scale(knob, longest_mm=40)
    mesh_edit.add_base(knob, 1)

    names = {n.id for n in ast.walk(ast.parse(knob.read_text())) if isinstance(n, ast.Name)}
    assert {"SCALE_PERCENT", "BASE_THICKNESS", "LONGEST_SIDE", "BASE_THICKNESS_2"} <= names
    run(knob)
    tweak(knob, "SCALE_PERCENT = 200.0", "SCALE_PERCENT = 130.0")
    run(knob)


@pytest.mark.parametrize("values", [{}, {"factor": 2, "longest_mm": 5}, {"factor": 0}, {"factor": -1}, {"factor": "2"}, {"longest_mm": math.nan}, {"side": "x"}, {"length_mm": 5}, {"side": "w", "length_mm": 5}, {"factor": 2, "side": "x", "length_mm": 5}, {"factor": 0.01}])
def test_scale_refuses_nonsense(knob, values):
    code = knob.read_text()

    with pytest.raises(mesh_edit.MeshEditError) as refusal:
        mesh_edit.scale(knob, **values)
    assert refusal.value.kind == "request" and knob.read_text() == code


# ---------------------------------------------------------------- pegs


def test_fit_to_makes_a_peg_for_the_opening(knob):
    assert mesh_edit.fit_to(knob, 0, 0.3) == "Made a 7.70 mm peg, 12.0 mm long, for the 8.00 mm opening."

    names = runpy.run_path(str(knob))
    peg, expect = names["part"], names["EXPECT"]
    size = peg.bounding_box().size
    assert (size.X, size.Y, size.Z) == pytest.approx(expect["size"], abs=0.01)
    assert expect["volume"][0] < peg.volume < expect["volume"][1]
    assert (knob.parent / "source.stl").is_file()

    # It goes into the bore without touching, and one without the clearance and a bit more does not.
    mesh = meshdoc.load_mesh(knob.parent / "source.stl")
    assert (meshdoc.solid(peg).translate((0, 0, 8.05)) ^ mesh).volume() < 1e-3
    assert (meshdoc.solid(Cylinder(4.05, 12)).translate((0, 0, 14.05)) ^ mesh).volume() > 0.1


def import_solid(tmp_path, solid):
    import_mesh(model_files.write_stl(tmp_path / "solid.stl", model_files.triangles(solid)), tmp_path, "solid")
    return tmp_path / "designs" / "solid" / "part.py"


def test_a_closed_cavity_takes_no_peg(tmp_path):
    design = import_solid(tmp_path, meshdoc.box(20, 20, 20) - meshdoc.cylinder(4, 10, z0=5))
    code = design.read_text()

    with pytest.raises(mesh_edit.MeshEditError, match="closed off"):
        mesh_edit.fit_to(design, 0, 0.3)
    assert design.read_text() == code


@pytest.mark.parametrize("opening, clearance", [(1, 0.3), (-1, 0.3), (True, 0.3), (0, 9), (0, -0.1)])
def test_fit_to_refuses_nonsense(knob, opening, clearance):
    with pytest.raises(mesh_edit.MeshEditError) as refusal:
        mesh_edit.fit_to(knob, opening, clearance)
    assert refusal.value.kind == "request"


# ---------------------------------------------------------------- designs that are not as imported


def test_a_peg_is_no_longer_a_mesh_design(knob):
    mesh_edit.fit_to(knob, 0, 0.3)

    with pytest.raises(mesh_edit.MeshEditError, match="not a mesh") as refusal:
        mesh_edit.add_base(knob, 2)
    assert refusal.value.kind == "request"


def test_code_that_does_not_run_is_a_build_failure(knob):
    knob.write_text("part = 1 / 0\n")

    with pytest.raises(mesh_edit.MeshEditError, match="ZeroDivisionError") as failure:
        mesh_edit.measure(mesh_edit.load_design(knob))
    assert failure.value.kind == "build"


def test_a_step_can_follow_an_agents_own_code(knob):
    """No parameters block, no meshdoc import by that name, EXPECT set in two goes."""
    knob.write_text(
        '"""By hand."""\n'
        "from pathlib import Path\n"
        "import threedpo.meshdoc as md\n"
        "BASE_THICKNESS = 5  # taken\n"
        'EXPECT = {"size": (30, 30, 20)}\n'
        "part = md.load_mesh(Path(__file__).parent / 'source.stl')\n"
        'EXPECT["volume"] = (13400, 13650)\n'
    )

    mesh_edit.add_base(knob, 2)

    assert "BASE_THICKNESS_2 = 2.0" in knob.read_text()
    assert meshdoc.size(run(knob)) == pytest.approx((30, 30, 22), abs=0.01)


def test_a_step_is_written_readably():
    source = '"""Doc."""\n\nfrom threedpo import meshdoc\n\n# --- parameters (mm) ---\nWALL = 2  # mm\n\n# Must be.\nEXPECT = {\n    "size": (1, 2, 3),\n}\n\n# --- model ---\npart = make(WALL)\n'

    result = mesh_edit.add_step(
        source, [("GROW", 2.0, "times")], "part = grow(part, {GROW})", ("grown", "{GROW}"), "Grow it."
    )

    assert result == (
        '"""Doc."""\n\nfrom threedpo import meshdoc\n\n# --- parameters (mm) ---\nWALL = 2  # mm\nGROW = 2.0  # times\n\n'
        "# --- model ---\npart = make(WALL)\n\n# Grow it.\npart = grow(part, GROW)\n\n"
        '# Must be.\nEXPECT = grown(\n    {\n        "size": (1, 2, 3),\n    },\n    GROW,\n)\n'
    )


# ---------------------------------------------------------------- resizing by one side

BED = (256, 256, 256)
BRACKET = '''"""bracket"""

from build123d import *

# --- parameters (mm) ---
LENGTH = 40  # 20..80
WALL = 3  # 2..6

width = LENGTH / 2
EXPECT = {"size": (LENGTH, width, 10.08), "volume": (0.9 * LENGTH * width * 10, LENGTH * width * 10)}

width = 5  # a name used again, for the hole
with BuildPart() as part:
    Box(LENGTH, 20, 10, align=(Align.CENTER, Align.CENTER, Align.MIN))
    Hole(width / 2)
'''


def write(tmp_path, source):
    design = tmp_path / "designs" / "thing" / "part.py"
    design.parent.mkdir(parents=True)
    design.write_text(source)
    return design


def test_a_mesh_is_resized_by_one_side_and_again_in_the_same_step(knob):
    assert mesh_edit.scale(knob, side="z", length_mm=30) == "Resized to 45.00 x 45.00 x 30.00 mm."
    assert mesh_edit.scale(knob, side="x", length_mm=60) == "Resized to 60.00 x 60.00 x 40.00 mm."
    assert mesh_edit.scale(knob, side="x", length_mm=60) is None

    assert "SCALE_PERCENT = 200.0" in knob.read_text() and "SCALE_PERCENT_2" not in knob.read_text()
    assert meshdoc.size(run(knob)) == pytest.approx((60, 60, 40), abs=0.01)


def test_a_step_to_a_longest_side_is_resized_in_place(knob):
    mesh_edit.scale(knob, longest_mm=50)
    mesh_edit.scale(knob, factor=0.5)

    assert "LONGEST_SIDE = 25.0" in knob.read_text() and "SCALE_PERCENT" not in knob.read_text()
    assert max(meshdoc.size(run(knob))) == pytest.approx(25, abs=0.01)


def test_a_cad_design_is_resized_with_its_checks_and_its_parameters(tmp_path):
    design = write(tmp_path, BRACKET)
    before, part = build(design, tmp_path / "out", BED)

    assert mesh_edit.scale(design, side="x", length_mm=200) == "Resized to 200.00 x 100.00 x 50.00 mm."
    after, resized = build(design, tmp_path / "out", BED)

    assert after.size == pytest.approx((200, 100, 50), abs=0.01)
    assert [(c.name, c.status) for c in after.checks] == [(c.name, c.status) for c in before.checks]
    assert [faces.kind_of(f) for f in resized.faces()] == [faces.kind_of(f) for f in part.faces()]
    moved = {row["parameter"] for row in faces.parameter_faces(design, resized)}
    assert moved == {"LENGTH"}, "the step moves every face, and says nothing about one"

    # The step is changed, and the parameters go on working underneath it.
    mesh_edit.scale(design, factor=0.4)
    tweak(design, "LENGTH = 40", "LENGTH = 50")
    assert "RESIZE_PERCENT = 200.0" in design.read_text() and design.read_text().count("resize.scaled(") == 1
    again, _ = build(design, tmp_path / "out", BED)
    assert again.size == pytest.approx((100, 40, 20), abs=0.01)


def test_a_step_that_other_code_follows_is_left_as_it_is(tmp_path):
    design = write(tmp_path, BRACKET)
    mesh_edit.scale(design, factor=2)
    design.write_text(design.read_text() + "\npart = part + Pos(0, 0, 20) * Cylinder(4, 10, align=(Align.CENTER, Align.CENTER, Align.MIN))\n")
    mesh_edit.scale(design, factor=2)

    assert "RESIZE_PERCENT = 200.0" in design.read_text() and "RESIZE_PERCENT_2 = 200.0" in design.read_text()
    result, _ = build(design, tmp_path / "out", BED)
    assert result.size == pytest.approx((160, 80, 60), abs=0.05)


@pytest.mark.parametrize("source", [coloured_designs.DOT, coloured_designs.NAME_TAG, coloured_designs.POST])
def test_bodies_keep_their_labels_and_colours_when_resized(tmp_path, source):
    design = write(tmp_path, source)
    before, _ = build(design, tmp_path / "out", BED)
    mesh_edit.scale(design, factor=1.5)
    after, _ = build(design, tmp_path / "out", BED)

    assert after.bodies == before.bodies and after.faces == before.faces and not after.failed
    assert after.size == pytest.approx([1.5 * v for v in before.size], abs=0.01)


SCULPTURE = '''"""egg on a disc"""

from threedpo import sculpt as s

LENGTH = 40  # 20..80
EXPECT = {"size": (LENGTH, 0.77 * LENGTH, 0.5 * LENGTH), "tolerance": 0.05 * LENGTH, "volume": (0.1 * LENGTH**3, 0.4 * LENGTH**3)}

part = s.ball((0, 0, 4), (10, 8, 6)).mesh(length=LENGTH, detail=1)
'''


def test_a_sculpture_is_resized_as_a_cad_design_is_and_keeps_its_tolerance(tmp_path):
    design = write(tmp_path, SCULPTURE)
    before, _ = build(design, tmp_path / "out", BED)
    mesh_edit.scale(design, side="x", length_mm=120)
    after, _ = build(design, tmp_path / "out", BED)

    assert "RESIZE_PERCENT = 300" in design.read_text() and "SCALE_PERCENT" not in design.read_text()
    assert after.size == pytest.approx([3 * v for v in before.size], rel=0.001)
    # The box was meant to be only about right, and still is.
    assert [(c.name, c.status) for c in after.checks if c.name in ("size", "volume")] == [("size", "ok"), ("volume", "ok")]


def test_a_size_too_big_for_the_printer_is_refused_and_nothing_written(tmp_path):
    design = write(tmp_path, BRACKET)

    with pytest.raises(Exception, match="The part would be 9000 x 4500 x 2250 mm, too big for the printer") as refusal:
        mesh_edit.scale(design, side="x", length_mm=9000, bed=BED)
    assert refusal.value.kind == "build" and design.read_text() == BRACKET


# ---------------------------------------------------------------- a design in several colours


def test_a_design_in_several_colours_is_scaled_and_given_a_base_by_its_bodies(knob):
    knob.write_text(knob.read_text() + '\ncap = part ^ meshdoc.box(100, 100, 5, z0=15)\npart = meshdoc.bodies(meshdoc.Body("knob", "white", part - cap), meshdoc.Body("cap", "red", cap))\n')

    assert mesh_edit.measure(mesh_edit.load_design(knob))["size"] == pytest.approx([30, 30, 20], abs=0.01)
    mesh_edit.scale(knob, factor=2)
    mesh_edit.add_base(knob, 2.0)
    part = run(knob)

    assert [body.label for body in part.bodies] == ["knob", "cap"]
    assert meshdoc.size(part.whole) == pytest.approx((60, 60, 42), abs=0.01)
    knob_body, cap = (body.mesh for body in part.bodies)
    assert meshdoc.bounds(knob_body)[0][2] == pytest.approx(0, abs=0.01)  # the base is the first body's
    assert meshdoc.bounds(cap)[0][2] == pytest.approx(32, abs=0.01) and (knob_body ^ cap).volume() < 0.01
