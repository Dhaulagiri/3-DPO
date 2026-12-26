"""Sizes in text that a person may read keep to the forms in docs/worker-protocol.md, "Sizes in text".

The app finds them by those forms to show them in inches, so a size written any other way would
stay in millimetres, or lose its meaning beside one that did not.
"""

import re
from pathlib import Path

import coloured_designs
import model_files
import pytest
from PIL import Image, ImageDraw

from threedpo import faces, mesh_edit, outlines
from threedpo.design import DesignError, build, run_design
from threedpo.mesh_import import import_mesh

BED = (256, 256, 256)
CABLE_CLIP = Path(__file__).parent.parent / "designs" / "cable-clip" / "part.py"

NUMBER = r"[+-]?\d+(?:\.\d+)?(?:e[+-]?\d+)?"
SIZE = re.compile(
    rf"(?<![\w.])(?:\({NUMBER}(?:, {NUMBER})+\)|{NUMBER}(?: x {NUMBER})+|{NUMBER}(?:\.\.|-){NUMBER}|{NUMBER}) mm[23]?(?![\w/])"
)
# Every other number the toolkit writes, each with the words that say what it is.
NOT_A_SIZE = re.compile(
    rf"#\d+(?![0-9A-F])(?: of \d+)?|{NUMBER} degrees|{NUMBER}%|\d+ solid\(s\)(?:, expected \d+)?"
    r"|“[^”]*”|#[0-9A-F]{6}|\d+ (?:layers deep|bodies|pieces?|holes?|filament\(s\)|filaments|separate pieces|more)|change between \d+"
    rf"|\d+ changes? of filament|\d+ (?:h|min|layers,)|{NUMBER} g of purged filament|about \d+ of them"
    rf"|(?:normal|facing|along) \({NUMBER}(?:, {NUMBER})+\)|There is no opening \d+\. The part has \d+, counted from 0|3-DPO's"
)


def unexplained(text: str) -> list[str]:
    """The numbers in a text that neither are written as sizes nor say what else they are."""
    return re.findall(r"\S*\d\S*", NOT_A_SIZE.sub("", SIZE.sub("", text)))


def test_the_rule_itself():
    assert not unexplained("100.00 x 60.00 x 25.00 mm, expected 1e-05..3 mm at (1.00, -2.00) mm; 900-1100 mm3 #3 of 22")
    assert unexplained("Point at (12.00, -8.00, 30.00)")
    assert unexplained("x -50.0..50.0, y -30.0..30.0 mm") == ["-50.0..50.0,"]
    assert unexplained("a 2mm wall") == ["2mm"]


PARTS = {
    "as expected": "EXPECT = {'size': (40, 20, 5), 'volume': (3900, 4100)}\npart = Pos(0, 0, 2.5) * Box(40, 20, 5)\n",
    "wrong": "EXPECT = {'size': (40, 20, 6), 'volume': (10, 20), 'solids': 2}\npart = Pos(0, 0, 2.5) * Box(40, 20, 5)\n",
    "undeclared, overhanging": "part = Pos(0, 0, 5) * Box(5, 5, 10) + Pos(0, 0, 12) * Box(40, 40, 4)\n",
    "tall": "part = Pos(0, 0, 50) * Box(2, 2, 100)\n",
    "on a point": "part = Pos(0, 0, 100) * Sphere(100)\n",
    "too big for the plate": "part = Pos(0, 0, 5) * Box(400, 40, 10)\n",
    "in colours": coloured_designs.DOT,
    "in colours that do not print": """
block, inside = Pos(0, 0, 5) * Box(20, 20, 10), Pos(0, 0, 9) * Box(5, 5, 2)
skin, line = Pos(0, 0, 10.05) * Box(8, 8, 0.1), Pos(30, 0, 1) * Box(10, 0.2, 2)
floating, sixth = Pos(0, 0, 30) * Box(5, 5, 5), Pos(-30, 0, 1) * Box(5, 5, 2)
for number, body in enumerate(bodies := [block, inside, skin, line, floating, sixth]):
    body.label, body.color = f"body {number}", Color(number / 5, 0, 0)
part = Compound(children=bodies)
""",
}


@pytest.mark.parametrize("code", PARTS.values(), ids=PARTS)
def test_the_checks_of_a_build(tmp_path, code):
    script = tmp_path / "part.py"
    script.write_text("from build123d import *\n" + code)

    result, _ = build(script, tmp_path / "out", BED)

    assert {check.name: unexplained(check.detail) for check in result.checks if unexplained(check.detail)} == {}
    # nor do they name anything from the command line or the code
    assert [check.detail for check in result.checks if re.search(r"--|EXPECT|\w_\w|\w=|\.py", check.detail)] == []


def test_why_a_part_too_big_for_the_plate_is_not_built(tmp_path):
    script = tmp_path / "part.py"
    script.write_text("from build123d import *\npart = Pos(0, 0, 2000) * Sphere(2000.04)\n")

    with pytest.raises(DesignError) as refused:
        build(script, tmp_path / "out", BED)

    assert str(refused.value).startswith("The part would be 4000.1 x 4000.1 x 4000.1 mm, too big")
    assert unexplained(str(refused.value)) == []


def test_every_face_of_a_real_part():
    clip, _ = run_design(CABLE_CLIP)

    for i in range(len(clip.faces())):
        assert unexplained(faces.describe(clip, i)) == []
        assert unexplained(faces.label(clip, i)) == []
    assert [entry["place"] for entry in faces.listing(clip) if unexplained(entry["place"])] == []


def test_what_a_parameter_does(tmp_path):
    script = tmp_path / "part.py"
    script.write_text("from build123d import *\n# --- parameters (mm) ---\nWIDTH = 20\nBORE = 6\npart = Box(WIDTH, 20, 5) - Cylinder(BORE / 2, 5)\n")

    notes = {row["parameter"]: row["note"] for row in faces.parameter_faces(script, run_design(script)[0])}

    assert notes["BORE"] == "radius +0.06 mm per +0.12 mm"
    assert [unexplained(note) for note in notes.values()] == [[], []]


def test_an_imported_mesh_and_what_is_done_to_it(tmp_path):
    import_mesh(model_files.knob_3mf(tmp_path), tmp_path, "knob")
    design = tmp_path / "designs" / "knob" / "part.py"
    result, part = build(design, tmp_path / "out", BED)

    said = [check.detail for check in result.checks]
    said += faces.describe_point(part, [12, -8, 20], [0, 0, 1])
    with pytest.raises(mesh_edit.MeshEditError) as closed:
        mesh_edit.fit_to(design, 0, 20)
    with pytest.raises(mesh_edit.MeshEditError) as missing:
        mesh_edit.fit_to(design, 7, 0.2)
    said += [str(closed.value), str(missing.value)]
    said += [mesh_edit.scale(design, longest_mm=50), mesh_edit.scale(design, factor=0.6), mesh_edit.scale(design, side="z", length_mm=30), mesh_edit.add_base(design, 2, 1.5)]
    said += [mesh_edit.fit_to(design, 0, 0.3)]

    assert {text: unexplained(text) for text in said if unexplained(text)} == {}


def test_what_a_trace_says(tmp_path):
    image = Image.new("RGB", (200, 100), "white")
    ImageDraw.Draw(image).ellipse((20, 20, 80, 80), fill="black")
    ImageDraw.Draw(image).ellipse((120, 20, 180, 80), fill="black")
    image.save(tmp_path / "dots.png")

    _, summary = outlines.trace(tmp_path / "dots.png", width=30)

    assert summary.startswith("Traced the dark parts of dots.png: 2 pieces with 0 holes")
    assert unexplained(summary) == []


def test_an_overhang_says_what_a_person_can_do(tmp_path):
    script = tmp_path / "part.py"
    script.write_text("from build123d import *\n" + PARTS["undeclared, overhanging"])

    result, _ = build(script, tmp_path / "out", BED)

    details = {check.name: check.detail for check in result.checks}
    assert details["overhangs"].endswith("; turn the part another way up, chamfer the underside, or turn on supports")
    assert details["size"] == "the design gives no expected size, so it is unchecked"


@pytest.mark.parametrize("supports", ["tree", "normal"])
def test_an_overhang_that_supports_will_hold_up_is_no_warning(tmp_path, supports):
    script = tmp_path / "part.py"
    script.write_text("from build123d import *\n" + PARTS["undeclared, overhanging"])

    result, _ = build(script, tmp_path / "out", BED, supports=supports)

    overhangs = next(check for check in result.checks if check.name == "overhangs")
    assert overhangs.status == "ok"
    assert overhangs.detail.endswith(" overhangs more than 45 degrees; supports are on and will hold it up")
    assert unexplained(overhangs.detail) == []


@pytest.mark.parametrize(
    "supports, status, ending",
    [
        ("tree", "ok", "; the designer's supports will hold it up"),
        ("none", "warn", "; the designer's settings print it without supports; to add them, slice with 3-DPO's own settings under Print Settings"),
    ],
)
def test_an_overhang_on_the_designers_settings_says_what_they_do(tmp_path, supports, status, ending):
    script = tmp_path / "part.py"
    script.write_text("from build123d import *\n" + PARTS["undeclared, overhanging"])

    result, _ = build(script, tmp_path / "out", BED, supports=supports, designers=True)

    overhangs = next(check for check in result.checks if check.name == "overhangs")
    assert (overhangs.status, overhangs.detail.endswith(ending)) == (status, True)
    assert unexplained(overhangs.detail) == []
