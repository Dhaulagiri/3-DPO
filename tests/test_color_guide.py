"""The guide to designing in several colours: its examples are built, so that they stay true."""

import re

import pytest

from threedpo.bodies import Printing
from threedpo.design import build
from threedpo.template import color_guide

SAMPLES = re.findall(r"### ([^\n]+)\n(?:(?!###).)*?```python\n(.*?)```", color_guide(), re.DOTALL)


def test_the_guide_is_short_and_has_a_sample_for_each_pattern():
    assert len(color_guide().splitlines()) < 120
    assert len(SAMPLES) == 5


@pytest.mark.parametrize("code", [code for _, code in SAMPLES], ids=[name for name, _ in SAMPLES])
def test_a_sample_prints_and_costs_what_it_says(tmp_path, code):
    script = tmp_path / "part.py"
    script.write_text("from build123d import *\n\n" + code)

    result, _ = build(script, tmp_path / "out", (256, 256, 256), printing=Printing("Test PLA"))

    undeclared = {"size", "volume"}  # a sample has no EXPECT
    assert {check.name: check.detail for check in result.checks if check.status != "ok" and check.name not in undeclared} == {}
    assert result.colour_cost["changes"] == int(re.search(r"# (\d+) changes?$", code, re.MULTILINE)[1])


def test_the_guide_names_the_check_the_build_reports():
    assert "`colour changes`" in color_guide()
