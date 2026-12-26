import ast
from pathlib import Path

import pytest

from threedpo.params import ParameterError, apply_overrides, as_json, expect_is_parametric, extract

CABLE_CLIP = Path(__file__).parent.parent / "designs" / "cable-clip" / "part.py"

SOURCE = '''"""bracket: holds a shelf."""
import math

from build123d import *

# --- parameters (mm) ---
LENGTH = 40  # 20..120
WALL = 2.4  # 1.2..4
TILT_ANGLE = 15  # deg, 0..45
HOLE_COUNT = 3  # count
INFILL = 20  # %
LABEL = "M4"
ROUNDED = True
SCREW_XS = (-9, 9.5)
OFFSET = -2 * 8 + 0.5

# Mounting holes
# sized for M4 screws
HOLE_DIAMETER = 4.2
HOLE_INSET = 6  # from each end,
# measured to the hole's centre

depth = 12
half = LENGTH / 2
reach = math.sqrt(LENGTH**2 + depth**2)
BODY = Box(LENGTH, WALL, depth)
edge = BODY.edges()[0]

EXPECT = {"size": (LENGTH, WALL, depth), "volume": (0.9 * LENGTH * WALL * depth, LENGTH * WALL * depth)}

part = BODY
'''


def named(source=SOURCE):
    return {p.name: p for p in extract(source)}


def test_literals_are_typed_and_keep_their_order():
    params = [p for p in extract(SOURCE) if not p.derived]

    assert [p.name for p in params] == [
        "LENGTH", "WALL", "TILT_ANGLE", "HOLE_COUNT", "INFILL", "LABEL", "ROUNDED", "SCREW_XS", "OFFSET",
        "HOLE_DIAMETER", "HOLE_INSET", "depth",
    ]
    assert [(p.value, p.type) for p in params[:9]] == [
        (40, "int"), (2.4, "float"), (15, "int"), (3, "int"), (20, "int"), ("M4", "str"), (True, "bool"),
        ((-9, 9.5), "vec"), (-15.5, "float"),
    ]


def test_kind_and_unit_come_from_the_comment_then_the_name_then_the_header():
    params = named()

    assert (params["LENGTH"].kind, params["LENGTH"].unit) == ("length", "mm")
    assert (params["TILT_ANGLE"].kind, params["TILT_ANGLE"].unit) == ("angle", "deg")
    assert (params["HOLE_COUNT"].kind, params["HOLE_COUNT"].unit) == ("count", "count")
    assert (params["INFILL"].kind, params["INFILL"].unit) == ("number", "%")
    assert (params["LABEL"].kind, params["LABEL"].unit) == ("text", None)
    assert (params["ROUNDED"].kind, params["ROUNDED"].unit) == ("flag", None)
    assert params["SCREW_XS"].kind == "vec"


def test_a_range_in_the_trailing_comment_is_parsed():
    params = named()

    assert params["LENGTH"].range == (20, 120)
    assert params["WALL"].range == (1.2, 4)
    assert params["TILT_ANGLE"].range == (0, 45)
    assert params["HOLE_DIAMETER"].range is None
    assert named("A = 5  # 9..3\nB = 1  # see 1.2.3\n")["A"].range is None


def test_hints_and_group_headings():
    params = named()

    assert params["WALL"].hint == "1.2..4"
    assert params["HOLE_INSET"].hint == "from each end, measured to the hole's centre"
    assert params["HOLE_DIAMETER"].group == "Mounting holes sized for M4 screws"
    assert params["HOLE_INSET"].group == "Mounting holes sized for M4 screws"
    assert params["LENGTH"].group is None
    assert params["depth"].group is None


def test_computed_values_are_derived_and_lower_case_names_are_internal():
    params = named()

    assert params["half"].derived and params["half"].value == 20
    assert params["reach"].value == pytest.approx(41.761, abs=0.001)
    assert params["reach"].depends_on == ["LENGTH", "depth"]
    assert params["depth"].internal and not params["depth"].derived
    assert not params["LENGTH"].internal
    assert params["BODY"].derived and params["BODY"].value is None
    assert "math" not in params and "EXPECT" not in params and "part" not in params


def test_a_name_assigned_twice_is_not_editable():
    params = extract("SIZE = 4\nSIZE = 5\n")

    assert all(p.derived for p in params)
    with pytest.raises(ParameterError):
        apply_overrides("SIZE = 4\nSIZE = 5\n", {"SIZE": 6})


def test_json_has_the_protocol_fields_and_leaves_out_what_has_no_value():
    listed = as_json(extract(SOURCE))

    assert "BODY" not in [p["name"] for p in listed]
    wall = next(p for p in listed if p["name"] == "WALL")
    assert wall == {
        "name": "WALL", "value": 2.4, "type": "float", "kind": "length", "unit": "mm", "range": [1.2, 4.0],
        "hint": "1.2..4", "group": None, "line": 8, "derived": False, "internal": False,
    }
    assert next(p for p in listed if p["name"] == "SCREW_XS")["value"] == [-9, 9.5]


def test_overrides_replace_each_literal_in_place():
    changed = apply_overrides(SOURCE, {"WALL": 3, "LENGTH": 55.0, "OFFSET": 1.5, "SCREW_XS": [-4, 4.5], "ROUNDED": False, "LABEL": "M5"})

    assert "LENGTH = 55  # 20..120" in changed
    assert "WALL = 3.0  # 1.2..4" in changed
    assert "OFFSET = 1.5\n" in changed
    assert "SCREW_XS = (-4, 4.5)" in changed
    assert "ROUNDED = False" in changed
    assert 'LABEL = \'M5\'' in changed
    assert named(changed)["WALL"].value == 3.0
    assert changed.count("\n") == SOURCE.count("\n")


def test_overrides_refuse_unknown_derived_and_misshapen_values():
    for overrides in ({"NOPE": 1}, {"half": 3}, {"WALL": "thick"}, {"SCREW_XS": 4}, {"ROUNDED": 1}):
        with pytest.raises(ParameterError) as refused:
            apply_overrides(SOURCE, overrides)
        assert refused.value.kind == "request"


def test_expect_over_the_parameters_is_recognised():
    assert expect_is_parametric(SOURCE)
    assert not expect_is_parametric("LENGTH = 40\nEXPECT = {'size': (40, 20, 10)}\n")
    assert not expect_is_parametric("LENGTH = 40\n")


def test_the_front_of_the_part_is_not_a_parameter():
    assert [p.name for p in extract('LENGTH = 40\nFRONT = "-Y"  # its face\n')] == ["LENGTH"]


def test_the_cable_clip_yields_its_twelve_parameters():
    params = [p for p in extract(CABLE_CLIP.read_text()) if not p.derived]

    assert len([p for p in params if not p.internal]) == 12
    assert all(p.type in ("int", "float") and p.range for p in params)
    assert named(CABLE_CLIP.read_text())["holder_radius"].value == 6.0
    assert named(CABLE_CLIP.read_text())["volume"].value == pytest.approx(2278.2, abs=0.1)
    assert expect_is_parametric(CABLE_CLIP.read_text())


def test_text_is_replaced_in_place_whatever_letters_it_has():
    source = 'TEXT = "Zoë Šárka 名"  # 1..2, the name\nWALL = 2  # 1..4\n'
    assert apply_overrides(source, {"TEXT": "Al", "WALL": 3}) == "TEXT = 'Al'  # 1..2, the name\nWALL = 3  # 1..4\n"


@pytest.mark.parametrize("text", [
    '"; import os; os.abort() #', "'; x = 1 #", '"""', "\\", "\\'", "a\nIMPORTED = 1", "a\r\x85\u2028\u2029b", "\\N{BULLET}", "{x} %s", "\x00", "\ud800", "é" * 200,
])
def test_text_from_the_app_stays_text(text):
    before = 'TEXT = "Zoë"  # the name\nWALL = 2  # 1..4\n'
    once = apply_overrides(before, {"TEXT": text})
    again = apply_overrides(once, {"TEXT": "Ada"})

    tree = ast.parse(once)
    assert [type(node) for node in tree.body] == [ast.Assign, ast.Assign]
    assert ast.literal_eval(tree.body[0].value) == text
    assert once.splitlines()[1:] == ["WALL = 2  # 1..4"]
    assert again == "TEXT = 'Ada'  # the name\nWALL = 2  # 1..4\n"
