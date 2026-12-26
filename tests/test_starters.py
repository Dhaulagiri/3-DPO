"""The ready-made designs the app offers. Whatever a user does with the sliders, each passes every
check without a warning."""

import random

import numpy as np
import pytest
from PIL import Image

from threedpo import starters
from threedpo.checks import DesignError
from threedpo.design import build
from threedpo.params import apply_overrides, expect_is_parametric, extract
from threedpo.starters.draw import draw

BED = (256, 256, 256)
COMBINATIONS = 3


def controls(starter: str) -> list:
    return [p for p in extract(starters.script(starter).read_text()) if not p.derived and not p.internal]


def variations(starter: str) -> list[dict]:
    """Each slider at each end, all of them at either end, and some mixes of ends and middles."""
    ranged = [p for p in controls(starter) if p.range]
    chance = random.Random(starter)

    def value(param, number):
        return round(number) if param.type == "int" else round(number, 3)

    ends = [{p.name: value(p, end)} for p in ranged for end in p.range]
    corners = [{p.name: value(p, p.range[side]) for p in ranged} for side in (0, 1)]
    mixes = [{p.name: value(p, chance.choice([*p.range, chance.uniform(*p.range)])) for p in ranged} for _ in range(COMBINATIONS)]
    return [{}, *ends, *corners, *mixes]


def test_every_starter_is_offered():
    assert {folder.parent.name for folder in starters.FOLDER.glob("*/part.py")} == set(starters.NAMES)


@pytest.mark.parametrize("starter", starters.NAMES)
def test_every_value_is_a_control_with_a_range(starter):
    source = starters.script(starter).read_text()
    assert expect_is_parametric(source)
    for param in controls(starter):
        assert param.type == "str" or param.range[0] <= param.value <= param.range[1], param.name


@pytest.mark.parametrize("starter, values", [(s, v) for s in starters.NAMES for v in variations(s)])
def test_it_passes_every_check_wherever_the_sliders_are(starter, values, tmp_path):
    result, _ = build(starters.script(starter), tmp_path, BED, values)
    assert [f"{check.name}: {check.detail}" for check in result.checks if check.status != "ok"] == []


@pytest.mark.parametrize("text", ["I", "-", "gap", "Zoë Šárka", "Alexandra", "O’Neil & Co.", "');exit()#"])
def test_a_tag_grows_with_its_text(text, tmp_path):
    result, _ = build(starters.script("tag"), tmp_path, BED, {"TEXT": text})
    assert [check.detail for check in result.checks if check.status != "ok"] == []


def test_a_tag_says_why_it_cannot_be_made(tmp_path):
    with pytest.raises(ValueError, match="no letters for “🦊”"):
        build(starters.script("tag"), tmp_path, BED, {"TEXT": "🦊"})
    result, _ = build(starters.script("tag"), tmp_path, BED, {"TEXT": "A name that is far too long for the printer"})
    assert [check.name for check in result.checks if check.status == "fail"] == ["fits printer"]


def test_a_tag_s_text_cannot_become_code(tmp_path):
    source = starters.script("tag").read_text()
    ran = tmp_path / "ran"
    text = f'"; open({str(ran)!r}, "w") #\n\\'
    changed = apply_overrides(source, {"TEXT": text})
    assert len(changed.splitlines()) == len(source.splitlines())
    assert next(p for p in extract(changed) if p.name == "TEXT").value == text
    (tmp_path / "part.py").write_text(changed)
    try:
        build(tmp_path / "part.py", tmp_path / "out", BED)
    except (ValueError, DesignError):
        pass  # too long, perhaps: what matters is that nothing in it ran
    assert not ran.exists()


@pytest.mark.parametrize("starter", starters.NAMES)
def test_its_picture_is_of_the_design_as_it_is(starter):
    kept = np.asarray(Image.open(starters.picture(starter)).convert("RGBa"), dtype=int)
    drawn = np.asarray(draw(starter).convert("RGBa"), dtype=int)
    assert kept.shape == drawn.shape
    # Another Mac's arithmetic can move a line by a pixel here and there.
    different = (np.abs(kept - drawn).max(axis=2) > 40).mean()
    assert different < 0.005, "Draw it again: uv run python -m threedpo.starters.draw"
