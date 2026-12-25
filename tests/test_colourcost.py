"""What the colours of a design cost, worked out before it is sliced, on shapes whose answer is known."""

import json

import coloured_designs
import pytest
from build123d import Box, Cylinder, Pos

from threedpo.bodies import Printing, assign, bodies_of
from threedpo.colourcost import changes_in, check_cost, colour_cost
from threedpo.design import build, run_design

GREEN, CREAM, BLACK = "#00FF00", "#FFFFCC", "#000000"


class Named:
    def __init__(self, label, colour, *solids):
        self.label, self.colour, self.solids = label, colour, solids


def cost_of(*bodies, layer=0.2, sliced=None):
    listed, _ = assign(bodies, Printing("Test PLA"))
    return colour_cost(list(bodies), listed, layer, sliced)


def block(low, high, x=0.0, size=20):
    return Pos(x, 0, (low + high) / 2) * Box(size, size, high - low)


def changes(cost):
    return {piece.label: piece.changes for piece in cost.bodies}


def test_a_colour_from_one_height_up_is_one_change():
    cost = cost_of(Named("base", GREEN, block(0, 3)), Named("cap", CREAM, block(3, 5)))

    assert cost.changes == 1 and cost.main == "base"
    assert changes(cost) == {"base": 0, "cap": 1}


def test_a_band_right_across_is_two_changes_however_thick():
    for top in (4, 14):
        cost = cost_of(Named("body", GREEN, block(0, 3), block(top, 30)), Named("band", CREAM, block(3, top)))
        assert cost.changes == 2 and changes(cost) == {"body": 0, "band": 2}


def test_an_inlay_two_layers_deep_in_a_flat_top_is_two_changes():
    dot = Pos(0, 0, 4.8) * Cylinder(4, 0.4)

    cost = cost_of(Named("block", GREEN, block(0, 5) - dot), Named("dot", CREAM, dot))

    assert cost.changes == 2 and changes(cost) == {"block": 0, "dot": 2}
    assert [(piece.layers, piece.low, piece.high) for piece in cost.bodies] == [(25, 0, 5), (2, 4.6, 5)]


@pytest.mark.parametrize(("layer", "expected"), [(0.2, 100), (0.1, 200)])
def test_a_stripe_up_a_side_is_a_change_in_every_layer(layer, expected):
    cost = cost_of(Named("stripe", CREAM, block(0, 20, x=11, size=2)), Named("body", GREEN, block(0, 20)), layer=layer)

    assert cost.changes == expected and cost.main == "body", "of two colours in every layer the main one is the bigger"
    assert changes(cost) == {"stripe": expected, "body": 0}


def test_colour_at_the_bottom_and_the_top_leaves_the_small_feature_on_a_side_to_blame():
    eyes = block(10, 14, x=9, size=2)
    body = Named("body", GREEN, block(3, 30) - eyes)

    cost = cost_of(Named("belly", CREAM, block(0, 3)), body, Named("cap", CREAM, block(30, 34)), Named("eyes", BLACK, eyes))

    assert cost.changes == 22 and cost.main == "body"
    assert changes(cost) == {"belly": 1, "body": 0, "cap": 1, "eyes": 20}


def test_pieces_of_one_colour_in_the_same_layers_are_told_together():
    left, right = block(5, 15, x=-12, size=4), block(5, 15, x=12, size=4)

    cost = cost_of(Named("body", GREEN, block(0, 20, size=20)), Named("left ear", CREAM, left), Named("right ear", CREAM, right))

    assert cost.changes == 50
    assert changes(cost) == {"body": 0, "left ear": 0, "right ear": 0}, "without one of them the other still takes every change"
    assert cost.shared == {"labels": ["left ear", "right ear"], "changes": 50}
    assert "“left ear” and “right ear” together account for about 50 of them" in check_cost(cost).detail


def test_bodies_in_one_filament_need_no_changes():
    cost = cost_of(Named("base", GREEN, block(0, 3)), Named("cap", GREEN, block(3, 5)))

    assert (cost.changes, cost.minutes, cost.grams) == (0, 0, 0)
    assert check_cost(cost).detail == "one filament from the bed to the top, so no changes"


@pytest.mark.parametrize(
    ("layers", "expected"),
    [
        ([{1}], 0),
        ([{1}, {1, 2}, {1, 2}, {1}], 2),  # 1, 1 2, 2 1, 1
        ([{1}, {1, 2}, {1}], 2),  # it has to go back
        ([{1, 2}, {2}, {2, 3}, {3}], 2),  # 1 2, 2, 2 3, 3
        ([{1}, {2}, {3}], 2),
        ([{1}, {1, 2, 3}, {3}, {1, 3}], 3),  # the layer in three ends with 3, for the next
        ([{1}, {2, 3}, {1}], 3),
    ],
)
def test_each_layer_starts_with_the_filament_that_is_loaded(layers, expected):
    assert changes_in([frozenset(slots) for slots in layers]) == expected


def test_the_checks_words():
    few = check_cost(cost_of(Named("base", GREEN, block(0, 3)), Named("cap", CREAM, block(3, 5))))
    assert (few.name, few.status) == ("colour changes", "ok")
    assert few.detail == "about 1 change of filament, 4 min and 1.8 g of purged filament (an estimate until it is sliced)"

    many = check_cost(cost_of(Named("body", GREEN, block(0, 20)), Named("stripe", CREAM, block(2, 18, x=11, size=2))))
    assert many.status == "warn"
    assert many.detail.startswith(
        "about 80 changes of filament, 2 h 5 min and 37 g of purged filament (an estimate until it is sliced);"
        " “stripe” accounts for about 80 of them, because it is in 80 layers, at 2..18 mm above the bed."
    )
    assert "let it into a flat top" in many.detail and "main colour" in many.detail


@pytest.mark.parametrize(("height", "status"), [(4, "ok"), (4.2, "warn")])
def test_the_warning_starts_above_twenty_changes(height, status):
    cost = cost_of(Named("body", GREEN, block(0, 20)), Named("stripe", CREAM, block(2, 2 + height, x=11, size=2)))
    assert check_cost(cost).status == status


def test_a_change_costs_what_it_did_in_the_last_slice(tmp_path):
    bodies = Named("body", GREEN, block(0, 20)), Named("stripe", CREAM, block(2, 10, x=11, size=2))
    (tmp_path / "slice.json").write_text(json.dumps({"filament_changes": 50, "change_seconds": 6000, "wasted_grams": 40}))
    cost = cost_of(*bodies, sliced=tmp_path)
    assert (cost.changes, cost.minutes, cost.grams) == (40, 80, 32)

    # A slice with a few changes says little about many, and one from before this was counted says nothing.
    for last in ({"filament_changes": 4, "change_seconds": 500, "wasted_grams": 3}, {"filament_changes": 50, "wasted_grams": 40}):
        (tmp_path / "slice.json").write_text(json.dumps(last))
        cost = cost_of(*bodies, sliced=tmp_path)
        assert (cost.minutes, cost.grams) == (63.4, 19.2)


@pytest.mark.parametrize(
    ("source", "seconds", "grams"),
    [(coloured_designs.DOT, 514, 3.07), (coloured_designs.NAME_TAG, 705, 3.87), (coloured_designs.POST, 15_808, 74.75)],
)
def test_the_estimate_is_near_what_bambu_studio_made_of_it(tmp_path, source, seconds, grams):
    script = tmp_path / "part.py"
    script.write_text(source)
    bodies = bodies_of(run_design(script)[0])

    cost = colour_cost(bodies, assign(bodies, Printing("Test PLA"))[0], 0.2)

    assert cost.minutes * 60 == pytest.approx(seconds, rel=0.1) and cost.grams == pytest.approx(grams, rel=0.1)


def test_a_change_high_up_costs_more_for_the_tower_that_has_to_reach_it():
    low = cost_of(Named("body", GREEN, block(0, 2)), Named("top", CREAM, block(2, 40)))
    high = cost_of(Named("body", GREEN, block(0, 38)), Named("top", CREAM, block(38, 40)))

    assert (low.changes, high.changes) == (1, 1)
    assert high.grams - low.grams == pytest.approx(3.6) and high.minutes - low.minutes == pytest.approx(6)


@pytest.mark.parametrize(("source", "sliced"), [(coloured_designs.DOT, 4), (coloured_designs.NAME_TAG, 6), (coloured_designs.POST, 174)])
def test_the_examples_take_as_many_changes_as_bambu_studio_made(tmp_path, source, sliced):
    script = tmp_path / "part.py"
    script.write_text(source)

    result, _ = build(script, tmp_path / "out", (256, 256, 256), printing=Printing("Test PLA"))

    # One too many for the post: the top layer of its round eyes is too narrow to be printed.
    assert result.colour_cost["changes"] - sliced in (0, 1)
    check = next(check for check in result.checks if check.name == "colour changes")
    assert check.status == ("ok" if sliced <= 20 else "warn")


def test_a_design_that_is_raised_is_counted_from_its_underside(tmp_path):
    script = tmp_path / "part.py"
    script.write_text(coloured_designs.DOT.replace("part = Compound(", "part = Pos(0, 0, 10.13) * Compound("))
    bodies = bodies_of(run_design(script)[0])

    cost = colour_cost(bodies, assign(bodies, Printing("Test PLA"))[0], 0.2)

    assert cost.changes == 4 and [piece.low for piece in cost.bodies] == [0, 4.2]


def test_one_solid_has_no_cost():
    assert colour_cost([], [], 0.2) is None
