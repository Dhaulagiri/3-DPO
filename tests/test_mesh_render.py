import numpy as np
import pytest
from matplotlib.image import imread

from threedpo import meshdoc
from threedpo.front import ROUND, along, first_seen_from, sheet_views, side_named
from threedpo.mesh_import import triangles
from threedpo.mesh_render import draw_view, render_mesh, render_triangles

PLATE = meshdoc.box(40, 20, 5) + meshdoc.box(10, 10, 15, center=(-15, 0)) - meshdoc.cylinder(4, 20, center=(10, 0), z0=-5)


def pixel(image, extent, x, y):
    left, right, bottom, top = extent
    rows, columns = image.shape[:2]
    return image[int((y - bottom) / (top - bottom) * rows), int((x - left) / (right - left) * columns)]


def test_a_view_shows_material_holes_and_edges_in_place():
    image, extent = draw_view(triangles(PLATE), (1, 0, 0), (0, 1, 0))

    assert np.allclose(extent, (-20, 20, -10, 10), atol=0.1)
    assert pixel(image, extent, 0, 0)[3] == 1  # the plate
    assert pixel(image, extent, 10, 0)[3] == 0  # through the hole
    around_step = [pixel(image, extent, -10 + d, 0)[0] for d in (-0.1, 0, 0.1)]
    assert min(around_step) < 0.2 < pixel(image, extent, -5, 0)[0]  # a line where the block stands


def test_the_nearest_surface_is_the_one_drawn():
    image, extent = draw_view(triangles(PLATE), (1, 0, 0), (0, 0, 1))

    assert pixel(image, extent, -15, 14)[3] == 1
    assert pixel(image, extent, 10, 14)[3] == 0


def test_the_sheet_is_written(tmp_path):
    path = render_mesh(PLATE, "plate: 40 x 20 x 15 mm", tmp_path / "preview.png")

    sheet = imread(path)
    assert sheet.shape[:2] == (1170, 1430)
    assert (sheet[:, :, 0] < 0.95).mean() > 0.1


@pytest.mark.parametrize("front", [None, *ROUND])
def test_the_sheets_views_go_by_the_front(front):
    top, ahead, right = sheet_views(front)

    assert (top.toward, top.title) == ((0, 0, 1), "Top (X right, Y up)")
    assert ahead.toward == along(front or "-Y") and right.toward == ahead.right
    for view in (top, ahead, right):
        assert tuple(np.cross(view.right, view.up)) == view.toward
        assert view.right["XYZ".index(view.across)] == (-1 if view.is_mirrored else 1)


def test_a_part_with_a_front_is_first_seen_from_a_little_above_and_to_the_right_of_it():
    for front in ROUND:
        toward = np.array(first_seen_from(front))
        assert np.isclose(np.linalg.norm(toward), 1)
        assert toward @ along(front) > 0.85
        assert 0.3 < toward @ along(side_named("right", front)) < 0.4 and 0.3 < toward[2] < 0.4


def test_the_sheet_of_a_part_with_a_front_is_another_picture(tmp_path):
    plain, marked = (imread(render_triangles(triangles(PLATE), "plate", tmp_path / f"{front}.png", front=front)) for front in (None, "+Y"))

    assert plain.shape == marked.shape and (plain != marked).any()
