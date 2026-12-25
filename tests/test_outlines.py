"""Tracing a picture into outlines. Every picture here is drawn by the test."""

import json
import math

import numpy as np
import pytest
from PIL import Image, ImageDraw, ImageFont

from threedpo import outlines, worker
from threedpo.design import run_design


def picture(path, size=(400, 300), background="white", mode="RGB"):
    image = Image.new(mode, size, background)
    return image, ImageDraw.Draw(image), path


def test_a_filled_square_comes_out_the_size_asked_for(tmp_path):
    image, draw, path = picture(tmp_path / "square.png")
    draw.rectangle((100, 50, 299, 249), fill="black")
    image.save(path)
    outline, summary = outlines.trace(path, width=40)
    assert len(outline.shapes) == 1 and outline.holes == 0
    assert outline.width == pytest.approx(40) and outline.height == pytest.approx(40, abs=0.2)
    assert outline.area == pytest.approx(1600, rel=0.02)
    assert summary.startswith("Traced the dark parts of square.png: 1 piece with 0 holes, 40.00 x ")
    low, high = outline._low, outline._high
    assert np.allclose(low + high, 0, atol=1e-6)  # centred


def test_a_ring_keeps_its_hole(tmp_path):
    image, draw, path = picture(tmp_path / "ring.png")
    draw.ellipse((100, 50, 300, 250), fill="black")
    draw.ellipse((150, 100, 250, 200), fill="white")
    image.save(path)
    outline, _ = outlines.trace(path, height=20)
    [shape] = outline.shapes
    assert len(shape.holes) == 1
    assert outline.width == pytest.approx(20, abs=0.1)
    assert outline.area == pytest.approx(math.pi * (10**2 - 5**2), rel=0.03)
    assert outlines._area(shape.outer) > 0 > outlines._area(shape.holes[0])


def test_a_letter_has_its_counter_and_a_smooth_edge(tmp_path):
    image, draw, path = picture(tmp_path / "letter.png", size=(300, 300))
    draw.text((150, 150), "B", fill="black", font=ImageFont.load_default(size=240), anchor="mm")
    image.save(path)
    outline, _ = outlines.trace(path, height=30)
    [letter] = outline.shapes
    assert len(letter.holes) == 2
    assert outline.height == pytest.approx(30)
    # Simplified: far fewer points than the edge has pixels, and no step finer than the tolerance.
    assert len(letter.outer) < 400


def test_light_on_dark_is_traced_as_the_light_part(tmp_path):
    image, draw, path = picture(tmp_path / "night.png", background="#101010")
    draw.ellipse((100, 50, 300, 250), fill="#f0f0f0")
    image.save(path)
    outline, summary = outlines.trace(path, width=20)
    assert "the light parts" in summary
    assert len(outline.shapes) == 1 and outline.holes == 0
    assert outline.area == pytest.approx(math.pi * 100, rel=0.03)


def test_invert_traces_the_background_around_the_shape(tmp_path):
    image, draw, path = picture(tmp_path / "dot.png")
    draw.ellipse((150, 100, 250, 200), fill="black")
    image.save(path)
    outline, summary = outlines.trace(path, width=40, invert=True)
    assert "the light parts" in summary
    [plate] = outline.shapes
    assert len(plate.holes) == 1
    assert outline.width == pytest.approx(40)


def test_a_noisy_photo_like_picture_gives_one_clean_shape(tmp_path):
    rows, columns = np.mgrid[0:480, 0:640]
    rng = np.random.default_rng(3)
    grey = 170 + 50 * columns / 640 + rng.normal(0, 18, (480, 640))  # uneven light and grain
    inside = ((columns - 320) / 180) ** 2 + ((rows - 240) / 120) ** 2 <= 1
    grey[inside] = 60 + rng.normal(0, 18, inside.sum())
    speckle = rng.random((480, 640)) < 0.002
    grey[speckle] = 0
    image = Image.fromarray(np.clip(grey, 0, 255).astype(np.uint8), "L").convert("RGB")
    path = tmp_path / "photo.jpg"
    image.save(path, quality=80)
    outline, _ = outlines.trace(path, width=36)
    assert len(outline.shapes) == 1 and outline.holes == 0
    assert outline.area == pytest.approx(math.pi * 18 * 12, rel=0.04)


def test_transparency_is_the_shape_whatever_its_colour(tmp_path):
    image, draw, path = picture(tmp_path / "logo.png", background=(255, 255, 255, 0), mode="RGBA")
    draw.rectangle((50, 50, 150, 250), fill=(255, 255, 255, 255))  # white on clear
    draw.rectangle((250, 50, 350, 250), fill=(20, 20, 20, 255))
    image.save(path)
    outline, summary = outlines.trace(path, width=30)
    assert "the opaque parts" in summary
    assert len(outline.shapes) == 2
    ignored, _ = outlines.trace(path, width=30, transparency="ignore")
    assert len(ignored.shapes) == 1  # on white, only the dark one shows


def test_a_threshold_chooses_which_greys_count(tmp_path):
    image, draw, path = picture(tmp_path / "greys.png")
    draw.rectangle((50, 100, 150, 200), fill="#404040")
    draw.rectangle((250, 100, 350, 200), fill="#b0b0b0")
    image.save(path)
    both, _ = outlines.trace(path, width=30, threshold=0.9)
    dark, _ = outlines.trace(path, width=10, threshold=0.5)
    assert len(both.shapes) == 2 and len(dark.shapes) == 1


def test_specks_and_pinholes_are_dropped(tmp_path):
    image, draw, path = picture(tmp_path / "specks.png")
    draw.rectangle((100, 50, 300, 250), fill="black")
    draw.point([(200, 150), (20, 20), (380, 280)], fill="white")
    draw.point([(20, 20), (380, 280)], fill="black")
    image.save(path)
    outline, _ = outlines.trace(path, width=40)
    assert len(outline.shapes) == 1 and outline.holes == 0
    assert outline.width == pytest.approx(40)


def test_what_is_not_a_picture_is_refused(tmp_path):
    (tmp_path / "logo.png").write_text("#!/bin/sh\necho no\n")
    with pytest.raises(outlines.TraceError, match="could not be read as a picture"):
        outlines.trace(tmp_path / "logo.png", width=10)
    image, _, path = picture(tmp_path / "blank.png")
    image.save(path)
    with pytest.raises(outlines.TraceError, match="Nothing was found"):
        outlines.trace(path, width=10)
    with pytest.raises(outlines.TraceError, match="width or its height"):
        outlines.trace(path, width=10, height=10)


def test_a_picture_of_too_many_pixels_is_not_decoded(tmp_path, monkeypatch):
    image, _, path = picture(tmp_path / "big.png")
    image.save(path)
    monkeypatch.setattr(outlines, "MAX_PIXELS", 1000)
    with pytest.raises(outlines.TraceError, match="more than the 1,000"):
        outlines.read_picture(path)


def test_an_outline_file_is_never_replaced_by_another(tmp_path):
    image, draw, path = picture(tmp_path / "square.png")
    draw.rectangle((100, 50, 299, 249), fill="black")
    image.save(path)
    small, _ = outlines.trace(path, width=10)
    large, _ = outlines.trace(path, width=20)
    first = outlines.save(small, tmp_path, "My Logo")
    assert first.name == "my-logo.outline.json"
    assert outlines.save(small, tmp_path, "My Logo") == first
    second = outlines.save(large, tmp_path, "My Logo")
    assert second.name == "my-logo-2.outline.json"
    assert outlines.load(first).width == pytest.approx(10) and outlines.load(second).width == pytest.approx(20)


def test_a_design_extrudes_an_outline_in_a_few_lines(tmp_path):
    image, draw, path = picture(tmp_path / "ring.png")
    draw.ellipse((100, 50, 300, 250), fill="black")
    draw.ellipse((150, 100, 250, 200), fill="white")
    image.save(path)
    outline, _ = outlines.trace(path, width=20)
    outlines.save(outline, tmp_path, "ring")
    script = tmp_path / "part.py"
    script.write_text(
        "from build123d import *\nfrom threedpo import outlines\n\nWIDTH = 30\nTHICKNESS = 3\n\n"
        'logo = outlines.load("ring.outline.json").scaled(width=WIDTH)\n'
        "with BuildPart() as model:\n    with BuildSketch():\n        insert(logo.faces())\n    extrude(amount=THICKNESS)\n"
        "part = model.part\n"
    )
    part, namespace = run_design(script)
    assert part.volume == pytest.approx(namespace["logo"].area * 3, rel=1e-3)
    assert part.bounding_box().size.X == pytest.approx(30, abs=0.01)


def test_a_mirrored_outline_is_the_same_size_turned_over(tmp_path):
    image, draw, path = picture(tmp_path / "corner.png")
    draw.polygon([(100, 50), (300, 50), (100, 250)], fill="black")
    image.save(path)
    outline, _ = outlines.trace(path, width=20)
    mirrored = outline.mirrored()
    assert mirrored.area == pytest.approx(outline.area)
    assert outlines._area(mirrored.shapes[0].outer) > 0
    assert outline.shapes[0].outer[:, 0].mean() < 0 < mirrored.shapes[0].outer[:, 0].mean()
    assert mirrored.faces()[0].area == pytest.approx(outline.area, rel=1e-3)


def test_a_damaged_outline_file_says_so(tmp_path):
    (tmp_path / "bad.outline.json").write_text(json.dumps({"format": 1, "shapes": [{"outer": [[0, 0], [1]]}]}))
    with pytest.raises(outlines.TraceError, match="damaged"):
        outlines.load(tmp_path / "bad.outline.json")


def test_the_worker_traces_a_picture_in_the_working_folder(tmp_path):
    (tmp_path / "designs" / "badge").mkdir(parents=True)
    (tmp_path / "attachments").mkdir()
    image, draw, path = picture(tmp_path / "attachments" / "Logo.png")
    draw.rectangle((100, 50, 299, 249), fill="black")
    image.save(path)
    reply = worker.answer(json.dumps({"id": 1, "op": "trace", "workdir": str(tmp_path), "name": "badge", "picture": "./attachments/Logo.png", "width": 25}))
    assert reply["ok"], reply
    assert reply["file"] == "logo.outline.json" and reply["pieces"] == 1
    assert (tmp_path / "designs" / "badge" / "logo.outline.json").is_file()
    elsewhere = worker.answer(json.dumps({"id": 2, "op": "trace", "workdir": str(tmp_path / "designs"), "name": "badge", "picture": "../attachments/Logo.png", "width": 25}))
    assert not elsewhere["ok"] and elsewhere["kind"] == "request"


def test_a_large_picture_is_traced_at_a_size_that_fits(tmp_path):
    image, draw, path = picture(tmp_path / "wide.png", size=(6000, 1500))
    draw.rectangle((1000, 250, 4999, 1249), fill="black")
    image.save(path)
    outline, _ = outlines.trace(path, width=80)
    assert outline.height == pytest.approx(20, abs=0.1)


def test_a_size_of_nothing_is_refused(tmp_path):
    with pytest.raises(outlines.TraceError, match="more than 0 mm"):
        outlines.trace(tmp_path / "any.png", width=0)
