"""Spots on a part, each at a place whose distances can be worked out by hand."""

from pathlib import Path

import pytest
import trimesh
from build123d import Box, Cylinder, GeomType, Pos, RegularPolygon, Sphere, Torus, chamfer, extrude, fillet
from test_written_sizes import unexplained

from threedpo import spots
from threedpo.design import run_design

CABLE_CLIP = Path(__file__).parent.parent / "designs" / "cable-clip" / "part.py"

BLOCK = Pos(0, 0, 5) * Box(40, 20, 10)  # x -20..20, y -10..10, z 0..10
DRILLED = BLOCK - Pos(10, 0, 5) * Cylinder(3, 10)


def flat(part, *facing) -> int:
    """The flat face whose normal is this."""
    return next(
        i for i, face in enumerate(part.faces())
        if face.geom_type == GeomType.PLANE and (face.normal_at(face.center()) - facing).length < 1e-6
    )


def round_face(part, kind=GeomType.CYLINDER) -> int:
    return next(i for i, face in enumerate(part.faces()) if face.geom_type == kind)


def said(part, face, point, **more) -> list[str]:
    """What is said about the spot after the lines about its face."""
    text = spots.describe(part, face, point, **more)["text"]
    assert unexplained(text) == []
    lines = text.split("\n")
    assert all(line.startswith("- ") for line in lines)
    return lines[next(i for i, line in enumerate(lines) if line.startswith("- position ")):]


def test_a_spot_on_a_box_by_its_distance_from_two_edges():
    top = flat(BLOCK, 0, 0, 1)

    spot = spots.describe(BLOCK, top, (-8, -1.5, 10))

    assert spot["point"] == [-8, -1.5, 10] and spot["normal"] == [0, 0, 1]
    assert spot["text"].split("\n")[:3] == [
        f"- face #{top} of 6 (index in part.faces())",
        "- type: flat face, outward normal +Z",
        "- center of area (0.0, 0.0, 10.0) mm; area 800.0 mm2",
    ]
    assert said(BLOCK, top, (-8, -1.5, 10)) == [
        "- position (-8.00, -1.50, 10.00) mm, where the surface is facing +Z",
        "- 12.00 mm from the left edge and 8.50 mm from the front edge of this face",
    ]


@pytest.mark.parametrize(("facing", "point", "words"), [
    ((0, 0, -1), (15, 4, 0), "5.00 mm from the right edge and 6.00 mm from the back edge"),
    ((0, -1, 0), (15, -10, 2), "5.00 mm from the right edge and 2.00 mm from the bottom edge"),
    ((0, 1, 0), (-15, 10, 7), "5.00 mm from the left edge and 3.00 mm from the top edge"),
    ((1, 0, 0), (20, -6, 7), "4.00 mm from the front edge and 3.00 mm from the top edge"),
    ((-1, 0, 0), (-20, 6, 2), "4.00 mm from the back edge and 2.00 mm from the bottom edge"),
])
def test_the_edges_of_every_side_are_named_the_same_way(facing, point, words):
    assert said(BLOCK, flat(BLOCK, *facing), point)[1] == f"- {words} of this face"


def test_a_spot_beside_a_hole():
    assert said(DRILLED, flat(DRILLED, 0, 0, 1), (2, 0, 10))[-1] == (
        f"- 5.00 mm from a hole, ⌀6.00 mm (face #{round_face(DRILLED)}), and 8.00 mm from its axis"
    )


def test_a_hole_further_off_than_that_is_not_mentioned():
    assert len(said(DRILLED, flat(DRILLED, 0, 0, 1), (-18, 0, 10))) == 2


def test_a_spot_in_a_hole_by_its_place_along_and_around_the_axis():
    assert said(DRILLED, round_face(DRILLED), (10, 3, 4)) == [
        "- position (10.00, 3.00, 4.00) mm, where the surface is facing -Y",
        "- along its axis: 4.00 mm from the bottom end and 6.00 mm from the top end",
        "- around its axis: 90 degrees, counted from +X toward +Y",
    ]


@pytest.mark.parametrize(("turned", "point", "along", "around"), [
    ((0, 90, 0), (-6, 0, 8), "4.00 mm from the left end and 16.00 mm from the right end", "90 degrees, counted from +Y toward +Z"),
    ((90, 0, 0), (8, 7, 0), "17.00 mm from the front end and 3.00 mm from the back end", "90 degrees, counted from +Z toward +X"),
])
def test_a_cylinder_on_its_side(turned, point, along, around):
    bar = Cylinder(8, 20, rotation=turned)

    assert said(bar, round_face(bar), point)[1:3] == [f"- along its axis: {along}", f"- around its axis: {around}"]


def test_a_click_just_inside_a_round_face_is_moved_onto_it():
    bar = Cylinder(8, 20)

    spot = spots.describe(bar, round_face(bar), (7.97, 0, 2))

    assert spot["point"] == [8, 0, 2] and spot["normal"] == [1, 0, 0]


def test_a_boss_and_a_fillet_are_named():
    knob = BLOCK + Pos(-10, 0, 12) * Cylinder(4, 4)
    rounded = fillet(BLOCK.edges().filter_by(lambda edge: abs(edge.tangent_at(0).Z) > 0.99), 2)

    assert "- 3.00 mm from the outside of a boss or pin, ⌀8.00 mm" in said(knob, flat(knob, 0, 0, 1), (-3, 0, 10))[2]
    # The rounding ends at (18, 10), which is 4 mm across and 5 mm up from the spot.
    assert said(rounded, flat(rounded, 0, 0, 1), (14, 5, 10))[2].startswith("- 6.40 mm from a rounded edge, radius 2.0 mm")


def test_an_edge_without_a_name_is_told_by_the_face_it_meets():
    disc, nut = Pos(0, 0, 5) * Cylinder(8, 10), extrude(RegularPolygon(10, 6), 5)

    assert said(disc, flat(disc, 0, 0, 1), (5, 0, 10))[1] == (
        f"- 3.00 mm from the nearest curved edge of this face, where it meets #{round_face(disc)} cylinder r=8.0 mm convex"
    )
    assert said(nut, flat(nut, 0, 0, 1), (5, 1, 5))[1:3] == [
        "- 7.66 mm from the back edge of this face",
        "- 3.83 mm from the nearest edge of this face, where it meets #0 plane facing (0.866, 0.500, 0.000)",
    ]


def test_an_edge_that_stops_short_of_the_spot_is_not_measured_to():
    ell = Pos(0, 0, 5) * Box(40, 40, 10) - Pos(10, 10, 5) * Box(20, 20, 10)  # the notch is x > 0, y > 0

    # In the front arm the notch's own right-facing edge, at x = 0, is not level with the spot.
    assert said(ell, flat(ell, 0, 0, 1), (4, -15, 10))[1] == "- 16.00 mm from the right edge and 5.00 mm from the front edge of this face"
    # In the back arm it is.
    assert said(ell, flat(ell, 0, 0, 1), (-4, 15, 10))[1] == "- 4.00 mm from the right edge and 5.00 mm from the back edge of this face"


def test_near_a_rounded_corner_the_line_of_an_edge_is_measured_to():
    plate = fillet(BLOCK.edges().filter_by(lambda edge: abs(edge.tangent_at(0).Z) > 0.99), 4)  # its front edge is x -16..16

    assert said(plate, flat(plate, 0, 0, 1), (18, -5, 10))[1] == (
        "- 2.00 mm from the right edge and 5.00 mm from the line of the front edge of this face"
    )


def test_a_sloping_face_has_an_upper_and_a_lower_edge():
    ramp = chamfer(BLOCK.edges().filter_by(lambda edge: abs(edge.center().X - 20) < 1e-6 and abs(edge.center().Z - 10) < 1e-6), 4)
    slope = next(i for i, face in enumerate(ramp.faces()) if 0.1 < face.normal_at(face.center()).X < 0.9)

    assert said(ramp, slope, (19, -8, 7))[1] == "- 2.00 mm from the front edge and 1.41 mm from the lower edge of this face"


def test_what_moves_the_face_and_whose_body_it_is_are_said_when_known():
    top = flat(BLOCK, 0, 0, 1)

    known = spots.describe(BLOCK, top, (0, 0, 10), "belongs to the body “lid”", ["HEIGHT", "BASE"])["text"].split("\n")

    assert "- belongs to the body “lid”" in known
    assert known[-1] == "- parameters that move this face: HEIGHT, BASE"
    assert said(BLOCK, top, (0, 0, 10), moved_by=[])[-1] == "- parameters that move this face: none found"
    assert "parameters" not in spots.describe(BLOCK, top, (0, 0, 10))["text"]


def test_a_point_that_is_not_on_the_face_is_no_spot():
    assert spots.describe(BLOCK, flat(BLOCK, 0, 0, 1), (0, 0, 14)) is None
    assert spots.describe(DRILLED, flat(DRILLED, 0, 0, 1), (10, 0, 10)) is None, "it is over the hole"


@pytest.mark.parametrize("part", [
    Sphere(5), Torus(10, 2), fillet(Box(20, 20, 20).edges(), 3), run_design(CABLE_CLIP)[0],
], ids=["ball", "ring", "rounded cube", "cable clip"])
def test_a_spot_on_any_kind_of_face_can_be_described(part):
    for i, face in enumerate(part.faces()):
        point = face.distance_to_with_closest_points(face.position_at(0.5, 0.5))[1]
        assert said(part, i, tuple(point))[0].startswith("- position (")


def test_a_spot_on_a_mesh_by_the_sides_of_its_bounding_box():
    mesh = trimesh.creation.box((20, 10, 5))

    spot = spots.describe_on_mesh(mesh, [1, 2, 2.5], [0, 0, 2])

    assert unexplained(spot["text"]) == []
    assert spot["text"].split("\n") == [
        "- a point on the surface of an imported mesh, which has no faces of its own to name or measure from",
        "- position (1.00, 2.00, 2.50) mm, where the surface is facing +Z",
        "- from the sides of the model's bounding box: 11.00 mm from the left and 9.00 mm from the right, "
        "7.00 mm from the front and 3.00 mm from the back, 5.00 mm above the bottom and 0.00 mm below the top",
        "- the bounding box is the smallest box around the whole model, so the model's own surface may be nearer than its sides",
    ]
    assert "faces" not in spots.describe_on_mesh(mesh, [1, 2, 2.5], None)["text"].split("\n")[1]


@pytest.mark.parametrize(("front", "words"), [
    (None, "12.00 mm from the left edge and 8.50 mm from the front edge"),
    ("-Y", "12.00 mm from the left edge and 8.50 mm from the front edge"),
    ("+X", "12.00 mm from the back edge and 8.50 mm from the left edge"),
    ("+Y", "12.00 mm from the right edge and 8.50 mm from the back edge"),
    ("-X", "12.00 mm from the front edge and 8.50 mm from the right edge"),
])
def test_the_sides_go_by_the_front_the_design_marks(front, words):
    assert said(BLOCK, flat(BLOCK, 0, 0, 1), (-8, -1.5, 10), front=front)[1] == f"- {words} of this face"


def test_the_sides_of_a_mesh_go_by_its_front_too():
    text = spots.describe_on_mesh(trimesh.creation.box((20, 10, 5)), [1, 2, 2.5], None, "+X")["text"]

    assert "7.00 mm from the left and 3.00 mm from the right, 9.00 mm from the front and 11.00 mm from the back, 5.00 mm above" in text
