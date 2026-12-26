"""The guide to designing in several colours: its examples are built, so that they stay true."""

import re

import pytest

from threedpo.bodies import Printing
from threedpo.design import build
from threedpo.template import color_guide

SAMPLES = re.findall(r"### ([^\n]+)\n(?:(?!###).)*?```python\n(.*?)```", color_guide(), re.DOTALL)


def test_the_guide_is_short_and_has_a_sample_for_each_pattern():
    assert len(color_guide().splitlines()) < 150
    assert len(SAMPLES) == 6


@pytest.mark.parametrize("code", [code for _, code in SAMPLES], ids=[name for name, _ in SAMPLES])
def test_a_sample_prints_and_costs_what_it_says(tmp_path, code):
    script = tmp_path / "part.py"
    script.write_text("from build123d import *\n\n" + code)

    result, _ = build(script, tmp_path / "out", (256, 256, 256), printing=Printing("Test PLA"))

    undeclared = {"size", "volume"}  # a sample has no EXPECT
    assert {check.name: check.detail for check in result.checks if check.status != "ok" and check.name not in undeclared} == {}
    assert result.colour_cost["changes"] == int(re.search(r"# (\d+) changes?$", code, re.MULTILINE)[1])


def test_the_eyes_in_the_guide_cost_what_it_says(tmp_path):
    def cost(width, height, xs=(-6, 6), stripe=False):
        """Of black eyes in a yellow head, and of a stripe across its back at their height."""
        code = f"""from build123d import *
head = Pos(0, 0, 15) * Box(30, 30, 30)
eyes = [Pos(x, -14.6, 20) * Box({width}, 0.8, {height}) for x in {xs}]
black = Compound(eyes + [Pos(0, 14.6, 20) * Box(30, 0.8, {height})] * {stripe})
head = head - black
head.label, head.color = "head", Color("#F6B820")
black.label, black.color = "black", Color("#1C1C1E")
part = Compound(children=[head, black])
"""
        script = tmp_path / "part.py"
        script.write_text(code)
        return build(script, tmp_path / "out", (256, 256, 256), printing=Printing("Test PLA"))[0].colour_cost

    tall = cost(3, 4.8)
    assert tall["changes"] == 24 and tall["minutes"] == pytest.approx(40, abs=3) and tall["grams"] == pytest.approx(14, abs=1)
    assert [cost(3, 4.8, xs=(0,))["changes"], cost(1.5, 4.8)["changes"], cost(3, 4.8, stripe=True)["changes"]] == [24, 24, 24]
    assert (cost(3, 2.4)["changes"], cost(3, 0.8)["changes"]) == (12, 4)


def test_the_guide_names_the_check_the_build_reports():
    assert "`colour changes`" in color_guide()
