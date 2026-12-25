import io

import matplotlib.image
import model_files
import numpy as np
import pytest

from threedpo.pictures import Shape, draw


def pixels(picture: bytes) -> np.ndarray:
    """Top row first, 0 to 255."""
    return np.round(matplotlib.image.imread(io.BytesIO(picture)) * 255).astype(int)


def block(at, size=(20, 10, 5), **fields) -> Shape:
    return Shape(model_files.triangles(model_files.box(*size).translate((*at, 0))), **fields)


@pytest.fixture(scope="module")
def pictures():
    red = block((64, 192), colour="#FF0000", number=0x0201)  # to the back left
    blue = block((192, 64), colour="#0000FF", number=7, slot=2)  # to the front right
    return {name: pixels(picture) for name, picture in draw([red, blue], (256, 256)).items()}


def test_all_four_are_as_large_as_bambu_studios(pictures):
    assert {picture.shape for picture in pictures.values()} == {(512, 512, 4)} and len(pictures) == 4


def test_from_above_a_place_in_the_picture_is_a_place_on_the_bed(pictures):
    for name in ("top_file", "pick_file"):
        covered = pictures[name][:, :, 3] > 0
        expected = np.zeros((512, 512), dtype=bool)  # two pixels to the millimetre
        expected[118:138, 108:148] = expected[374:394, 364:404] = True
        assert (covered == expected).all()


def test_the_picking_colours_spell_the_objects_numbers(pictures):
    assert pictures["pick_file"][128, 128].tolist() == [1, 2, 0, 255]
    assert pictures["pick_file"][384, 384].tolist() == [7, 0, 0, 255]


def test_the_unshaded_picture_has_the_filaments_own_colours(pictures):
    flat = pictures["thumbnail_no_light_file"]
    assert {tuple(colour) for colour in flat.reshape(-1, 4).tolist()} == {(0, 0, 0, 0), (255, 0, 0, 255), (0, 0, 255, 254)}


def test_a_part_is_seen_from_the_front_right_and_lit(pictures):
    [picture] = [pixels(draw([block((128, 128), size=(20, 20, 20), colour="#000000", number=1)], (256, 256))["thumbnail_file"])]
    covered = picture[:, :, 3] > 0
    assert 0.7 < covered.any(axis=0).mean() < 0.8 or 0.7 < covered.any(axis=1).mean() < 0.8
    top, left, right = picture[150, 256, 0], picture[330, 180, 0], picture[330, 330, 0]
    assert top > left > right > 0  # even a black part's sides can be told apart


def test_what_is_nearer_hides_what_is_behind_it():
    low = block((128, 128), size=(40, 40, 2), colour="#FFFFFF", number=1)
    high = Shape(block((128, 128), size=(10, 10, 9), colour="#FFFFFF", number=2).corners, "#FFFFFF", 2)

    picked = pixels(draw([high, low], (256, 256))["pick_file"])[:, :, 0]

    assert picked[256, 256] == 2 and picked[256, 225] == 1
