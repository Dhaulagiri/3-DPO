import base64
import json
import re
import subprocess
import sys

import pytest
from PIL import Image, ImageDraw

from threedpo import outlines, starters
from threedpo.design import build, run_design
from threedpo.params import expect_is_parametric, extract
from threedpo.template import PART_TEMPLATE, app_instructions, color_guide, fit_guide, picture_guide, sculpt_guide

BED = (256, 256, 256)


def new_design(tmp_path):
    script = tmp_path / "widget" / "part.py"
    script.parent.mkdir()
    script.write_text(PART_TEMPLATE.format(name="widget"))
    return script


def test_a_new_design_passes_every_check_as_it_stands(tmp_path):
    result, _ = build(new_design(tmp_path), tmp_path / "out", BED)

    assert {check.status for check in result.checks} == {"ok"}


def test_a_new_design_follows_the_parameter_convention(tmp_path):
    source = new_design(tmp_path).read_text()
    controls = [p for p in extract(source) if not p.derived and not p.internal]

    assert [(p.name, p.value, p.unit, p.range) for p in controls] == [
        ("LENGTH", 40, "mm", (10, 200)), ("WIDTH", 20, "mm", (10, 200)), ("HEIGHT", 10, "mm", (2, 100)),
    ]
    assert expect_is_parametric(source)


def test_a_new_designs_expectations_follow_its_parameters(tmp_path):
    result, _ = build(new_design(tmp_path), tmp_path / "out", BED, overrides={"LENGTH": 75, "HEIGHT": 4})

    assert result.size == (75, 20, 4)
    assert not result.failed


def test_the_apps_instructions_name_the_design_and_the_apps_tools():
    text = app_instructions("tray")

    assert "designs/tray/part.py" in text and "{name}" not in text
    assert all(tool in text for tool in ("3dpo_build", "3dpo_slice", "build123d_help"))
    assert all(tool in text for tool in ("3dpo_measure", "3dpo_scale", "3dpo_add_base", "3dpo_fit_to"))
    assert "Never edit `printer.toml`" in text and "part needs\n     supports" in text
    assert "the part is unsliced or that print time is missing" in text


def test_the_apps_instructions_say_when_to_choose_a_print_quality():
    text = " ".join(app_instructions("tray").split())

    assert "`quality` `strong` for a part that takes load" in text and "Tell the user which and why" in text
    assert "What the user chose stays" in text and "Never state or imply what weight a part holds" in text


def test_the_apps_instructions_say_which_units_the_user_reads():
    imperial, metric = app_instructions("tray"), app_instructions("tray", "metric")

    assert "reads sizes in inches" in imperial and '"3.94 in"' in imperial
    assert "reads sizes in millimetres" in metric and 'not "3.94 in"' in metric
    assert "Give the size in inches alone. Only if the user gave that size in millimetres" in imperial and '"3.94 in (100 mm)"' in imperial
    assert "Give the size in millimetres alone. Only if the user gave that size in inches" in metric and '"100 mm (3.94 in)"' in metric
    for text in (imperial, metric):
        assert "without a unit" in text and "stays in millimetres" in text
        assert "{" not in text


def test_the_apps_instructions_say_what_to_do_with_pins():
    pins = app_instructions("tray").split("## Pins\n")[1].split("\n## ")[0]
    text = " ".join(pins.split())

    assert '"Pin 2" in the message means the block numbered 2' in text
    assert "separate, local change at that spot, unless the message says otherwise" in text
    assert "make every change, then build once" in text
    assert "say what you did for each pin, by its number, and what could not be done" in text
    assert "If a note is unclear, do not guess" in text


def test_the_apps_instructions_say_when_to_sculpt_and_to_spare_the_users_plan():
    text = " ".join(app_instructions("tray").split())

    assert text.count("`SCULPT-GUIDE.md`") == 1 and "is sculpted, not built from CAD solids" in text
    assert "keep a leg or an open jaw that needs supports" in text
    assert "find all that is wrong in one look, fix it in one edit" in text and "Never finish without a look at the last build" in text
    assert "Do not make the part cruder to get past a check" in text
    assert "`SCULPT-GUIDE.md`" in picture_guide()


def test_the_apps_instructions_name_controls_by_their_labels():
    """The app makes a label from a name the same way: `Parameter.label` in AppUI/Formatting.swift."""
    text = app_instructions("tray")
    examples = re.findall(r'`([A-Z][A-Z0-9_]+)` is\s"([^"]+)"', text)

    assert len(examples) == 2
    assert all(label == name.replace("_", " ").capitalize() for name, label in examples)
    assert "never by its name in the code" in text


def test_the_apps_instructions_say_when_to_mark_a_front():
    text = " ".join(app_instructions("tray").split())

    assert 'If the part has a front, such as a creature, a sign or a stand, add `FRONT = "-Y"`' in text
    assert "Else leave it out" in text


def test_the_apps_instructions_say_when_to_read_the_guide_to_colours():
    text = app_instructions("tray")

    assert text.count("`COLOR-GUIDE.md`") == 1 and "in more than one colour, read `COLOR-GUIDE.md`" in text
    assert "`colour changes`" in text and "offer a cheaper layout" in text
    assert "its height sets the cost, not its size" in text
    assert len(text.splitlines()) <= 161, "what does not fit belongs in the guide"


def test_the_app_can_ask_for_its_templates_as_json():
    out = subprocess.run([sys.executable, "-I", "-m", "threedpo.template", "tray"], capture_output=True, text=True, check=True).stdout
    templates = json.loads(out)

    assert templates["part"] == PART_TEMPLATE.format(name="tray")
    assert templates["instructions"] == {"imperial": app_instructions("tray"), "metric": app_instructions("tray", "metric")}
    assert templates["guides"] == {"COLOR-GUIDE.md": color_guide(), "FIT-GUIDE.md": fit_guide(), "PICTURE-GUIDE.md": picture_guide(), "SCULPT-GUIDE.md": sculpt_guide()}
    assert "[printer]" in templates["printer"]
    assert [starter["id"] for starter in templates["starters"]] == list(starters.NAMES)
    for starter in templates["starters"]:
        assert starter["name"] and starter["code"] == starters.script(starter["id"]).read_text()
        assert base64.b64decode(starter["picture"]) == starters.picture(starter["id"]).read_bytes()


def test_the_apps_instructions_send_an_agent_with_a_picture_to_its_guide():
    text = app_instructions("badge")

    assert text.count("`PICTURE-GUIDE.md`") == 1 and "3dpo_trace" in text


def test_the_guide_to_pictures_holds_code_that_builds(tmp_path):
    pictures = picture_guide()
    assert "3dpo_trace" in pictures and "Never redraw it by eye" in pictures
    assert all(kind in pictures for kind in ("**A logo", "**A photo", "**A sketch"))
    assert "{units}" not in pictures and "{name}" not in pictures, "a guide is copied as it is"

    image = Image.new("RGB", (300, 200), "white")
    ImageDraw.Draw(image).ellipse((50, 25, 250, 175), fill="black")
    image.save(tmp_path / "logo.png")
    outline, _ = outlines.trace(tmp_path / "logo.png", width=40)
    outlines.save(outline, tmp_path, "logo")
    script = tmp_path / "part.py"
    script.write_text(re.search(r"```python\n(.*?)```", pictures, re.S).group(1))

    part, namespace = run_design(script)

    assert part.bounding_box().size.X == pytest.approx(50, abs=0.01)
    assert part.volume == pytest.approx(namespace["volume"], rel=1e-3)
