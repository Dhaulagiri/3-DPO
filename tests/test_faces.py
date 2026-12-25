from pathlib import Path

import pytest
import trimesh
from build123d import GeomType

from threedpo import faces
from threedpo.design import run_design

CABLE_CLIP = Path(__file__).parent.parent / "designs" / "cable-clip" / "part.py"

PLATE = """from build123d import *
LENGTH = 40
HOLE_DIAMETER = 4.2
HOLE_X = 10
COUNT = 2  # count
BROKEN = 3  # the part only builds at exactly this value
assert BROKEN == 3
with BuildPart() as model:
    Box(LENGTH, 20, 5)
    with Locations((HOLE_X, 0, 0)):
        Hole(HOLE_DIAMETER / 2)
part = model.part
"""


@pytest.fixture(scope="module")
def clip():
    return run_design(CABLE_CLIP)[0]


@pytest.fixture
def plate(tmp_path):
    script = tmp_path / "part.py"
    script.write_text(PLATE)
    return script, run_design(script)[0]


def index_of(part, kind, radius=None):
    return next(
        i for i, face in enumerate(part.faces())
        if face.geom_type == kind and (radius is None or abs(face.radius - radius) < 1e-6)
    )


def test_a_hole_is_described_by_its_radius_axis_and_neighbours(clip):
    hole = index_of(clip, GeomType.CYLINDER, 2.1)

    text = faces.describe(clip, hole)

    assert text.startswith(f"Selected face #{hole} of 22")
    assert "cylindrical face, concave" in text
    assert "radius 2.1 mm (diameter 4.2 mm), sweeps 360 degrees" in text
    assert "axis: through (-9.0, 0.0," in text and "along" in text
    assert "- borders: " in text
    assert "(30.0 x 16.0 x 12.95 mm)" in text
    assert faces.label(clip, hole) == "Cylindrical face, ⌀4.20 mm hole"


def test_every_face_is_listed_in_the_words_of_its_description(clip):
    listed = faces.listing(clip)

    assert [entry["label"] for entry in listed] == [faces.label(clip, i) for i in range(len(clip.faces()))]
    assert all(f"- {entry['place']}\n" in faces.describe(clip, i) for i, entry in enumerate(listed))
    assert len({tuple(entry.values()) for entry in listed}) == len(listed)


def test_flat_and_conical_faces_are_described(clip):
    bottom = next(i for i, face in enumerate(clip.faces()) if face.geom_type == GeomType.PLANE and face.center().Z < 1e-6)
    cone = index_of(clip, GeomType.CONE)

    assert "flat face, outward normal -Z" in faces.describe(clip, bottom)
    assert faces.label(clip, bottom) == "Flat face facing -Z"
    assert "conical face (a countersink or chamfer), half-angle 41.0 degrees" in faces.describe(clip, cone)
    assert faces.label(clip, cone) == "Conical face"


def test_every_face_of_the_clip_can_be_described(clip):
    for i in range(len(clip.faces())):
        assert faces.describe(clip, i) and faces.label(clip, i)


def test_a_signature_finds_the_same_face_after_a_rebuild_that_reorders_faces(clip):
    hole = index_of(clip, GeomType.CYLINDER, 2.1)
    wanted = faces.signature(clip.faces()[hole])
    moved, _ = run_design(CABLE_CLIP, {"HOLDER_X": 0})  # the findings saw 14 of 22 faces change index

    found, distance = faces.nearest("cylinder", wanted, moved.faces())

    assert moved.faces()[found].radius == pytest.approx(2.1)
    assert distance < 1e-6
    assert faces.nearest("torus", wanted, moved.faces()) == (None, float("inf"))


def test_parameters_map_to_the_faces_they_move(plate):
    script, part = plate
    hole = index_of(part, GeomType.CYLINDER)
    ends = [i for i, face in enumerate(part.faces()) if face.geom_type == GeomType.PLANE and abs(face.normal_at(face.center()).X) > 0.99]

    found = {row["parameter"]: row for row in faces.parameter_faces(script, part)}

    assert found["HOLE_DIAMETER"] == {"parameter": "HOLE_DIAMETER", "faces": [hole], "note": "radius +0.05 mm per +0.1"}
    assert found["HOLE_X"]["faces"] == [hole]
    assert found["HOLE_X"]["note"] == "axis moves by (+0.2, +0, +0) mm per +0.2"
    assert sorted(found["LENGTH"]["faces"]) == sorted(ends)
    assert "moves along its normal" in found["LENGTH"]["note"]


def test_counts_and_parameters_that_do_not_build_are_left_out_of_the_map(plate):
    script, part = plate

    names = [row["parameter"] for row in faces.parameter_faces(script, part)]

    assert names == ["LENGTH", "HOLE_DIAMETER", "HOLE_X"]


def test_a_nudge_stays_inside_the_range_when_it_can():
    from threedpo.params import extract

    low, top = extract("WALL = 2  # 1.2..4\nDEPTH = 4  # 1.2..4\n")

    assert faces._nudges(low) == [0.1, -0.1]
    assert faces._nudges(top) == [-0.1, 0.1]


def test_a_click_on_a_mesh_is_described_as_a_point():
    mesh = trimesh.creation.box((20, 10, 5))

    text, label = faces.describe_point(mesh, [1, 2, 2.5], [0, 0, 1])

    assert "it has no CAD faces" in text
    assert "point (1.00, 2.00, 2.50) mm, outward surface normal (0.00, 0.00, 1.00)" in text
    assert "height above the bed: 5.00 mm of 5.00 mm" in text
    assert label == "Point at (1.00, 2.00, 2.50) mm"
