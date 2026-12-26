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
