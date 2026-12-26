"""Letters for designs, and text from the app that goes into a design's code."""

import pytest

from threedpo import lettering


def size(sketch):
    box = sketch.bounding_box()
    return box.size, box.center()


@pytest.mark.parametrize("height", [7.62, 12.7, 25.4])
def test_a_capital_letter_is_as_tall_as_asked_and_the_line_is_centered(height):
    found, center = size(lettering.line("HE", height))
    assert found.Y == pytest.approx(height, rel=0.01)
    assert (center.X, center.Y) == pytest.approx((0, 0), abs=0.01)


def test_the_line_has_every_letter_and_is_one_line():
    assert len(lettering.line("Alex", 10).faces()) == 4
    assert size(lettering.line(" A\n  B\t", 10))[0].X == pytest.approx(size(lettering.line("A B", 10))[0].X)


@pytest.mark.parametrize("text", ["Zoë Šárka", "Łukasz", "Ольга", "Ελένη", "O’Neil & Co. #2", "+1 (555) 010-0199", "'); import os #"])
def test_names_from_many_places_can_be_written(text):
    assert lettering.line(text, 10).area > 0


@pytest.mark.parametrize("text, why", [
    ("", "Type at least one letter"), (" \n ", "Type at least one letter"), ("Al 🦊", "no letters for “🦊”"),
    ("名前", "no letters for “名前”"), ("\x00", "no letters for"), ("\ud800", "no letters for"), ("a" * 61, "61 letters"),
    ("\u200b", "."),
])
def test_what_cannot_be_written_is_refused_in_words(text, why):
    with pytest.raises(ValueError, match=why):
        lettering.line(text, 10)
