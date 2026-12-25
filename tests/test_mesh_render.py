import numpy as np
from matplotlib.image import imread

from threedpo import meshdoc
from threedpo.mesh_import import triangles
from threedpo.mesh_render import draw_view, render_mesh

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
