"""Tracing an SVG drawing by its own shapes. Every drawing here is written by the test, but for the
repository's own logo and wordmark."""

import json
import math
from pathlib import Path

import numpy as np
import pytest
from PIL import Image, ImageDraw

from threedpo import outlines, svg, worker
from threedpo.design import run_design

DESIGN = Path(__file__).parents[1] / "docs" / "design"
SQUARE = '<rect x="10" y="10" width="80" height="80"/>'


@pytest.fixture
def traced(tmp_path):
    """Traces a drawing of 100 x 100 units, at 1 mm to the unit if what it shows is 80 wide."""

    def trace(body, width=80.0, head='viewBox="0 0 100 100"', **options):
        path = tmp_path / "drawing.svg"
        path.write_text(f'<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" {head}>{body}</svg>')
        return outlines.trace(path, width, **options)

    return trace


# ---------------------------------------------------------------- shapes and sizes


@pytest.mark.parametrize("body, height, area, holes", [
    (SQUARE, 80, 6400, 0),
    ('<rect x="10" y="10" width="80" height="40" rx="20"/>', 40, 40 * 40 + math.pi * 400, 0),
    ('<circle cx="50" cy="50" r="40"/>', 80, math.pi * 1600, 0),
    ('<ellipse cx="50" cy="50" rx="40" ry="20"/>', 40, math.pi * 800, 0),
    ('<polygon points="10,10 90,10 10,90"/>', 80, 3200, 0),
    ('<path d="M10 10h80v80H10zM30 30v40h40v-40z"/>', 80, 4800, 1),  # wound the other way
    ('<path d="M10 10h80v80H10zM30 30h40v40h-40z"/>', 80, 6400, 0),  # wound the same way
    ('<path fill-rule="evenodd" d="M10 10h80v80H10zM30 30h40v40h-40z"/>', 80, 4800, 1),
    ('<path d="M10 50a40 40 0 1180 0a40 40 0 11-80 0z"/>', 80, math.pi * 1600, 0),  # flags run together
    ('<path d="M10 50A40 20 0 0 1 90 50z"/>', 20, math.pi * 400, 0),
    ('<path d="M10 50Q50 -30 90 50z"/>', 40, 2 / 3 * 80 * 40, 0),  # a parabola's segment
    ('<path d="M10,50C10,20 90,20 90,50z"/>', 22.5, 0.6 * 80 * 30, 0),
    ('<path d="M10 50q20 -40 40 0t40 0v20h-80z"/>', 40, 1600, 0),  # up as much as down
    ('<line x1="10" y1="50" x2="90" y2="50" stroke="black" stroke-width="10"/>', 10, 800, 0),
    ('<circle cx="50" cy="50" r="35" fill="none" stroke="black" stroke-width="10"/>', 80, math.pi * (1600 - 900), 1),
    ('<path d="M20 50H80" stroke="black" stroke-width="20" stroke-linecap="round"/>', 20, 1200 + math.pi * 100, 0),
    ('<path d="M20 50H80" stroke="black" stroke-width="20" stroke-linecap="square"/>', 20, 1600, 0),
    ('<rect x="20" y="20" width="60" height="60" fill="none" stroke="black" stroke-width="20"/>', 80, 6400 - 1600, 1),
    ('<rect x="20" y="20" width="60" height="60" stroke="black" stroke-width="20" stroke-linejoin="round"/>', 80, 6000 + 400 + math.pi * 100 - 1600 + 0, 0),
    ('<path d="M10 50H90" stroke="black" stroke-width="10" stroke-dasharray="20 10"/>', 10, 600, 0),
])
def test_a_shape_has_its_own_size_and_area(traced, body, height, area, holes):
    if "round" in body and "rect" in body:
        area = 60 * 60 + 4 * 60 * 10 + math.pi * 100
    outline, _ = traced(body)
    assert outline.width == pytest.approx(80, abs=1e-6)
    assert outline.height == pytest.approx(height, abs=0.02)
    assert outline.area == pytest.approx(area, rel=1e-3)
    assert outline.holes == holes


def test_transforms_groups_and_windows_nest(traced):
    outline, _ = traced("""
        <g transform="translate(50 50) rotate(90)"><g transform="scale(2,1)"><rect x="-10" y="-40" width="20" height="80"/></g></g>""")
    assert (outline.width, outline.height) == pytest.approx((80, 40))
    outline, _ = traced('<svg x="10" y="10" width="80" height="40" viewBox="0 0 10 10" preserveAspectRatio="none"><rect width="10" height="10"/></svg>')
    assert (outline.width, outline.height) == pytest.approx((80, 40))
    outline, _ = traced('<rect width="10" height="10"/>', head='width="20mm" height="10mm" viewBox="0 0 10 10" preserveAspectRatio="none"')
    assert (outline.width, outline.height) == pytest.approx((80, 40)), "the page stretches what is on it"


def test_a_mirrored_part_is_not_lost(traced):
    outline, _ = traced('<path id="half" d="M50 10v80L10 90z"/><use xlink:href="#half" transform="matrix(-1 0 0 1 100 0)"/>')
    assert len(outline.shapes) == 1 and outline.area == pytest.approx(3200)


def test_up_in_the_drawing_is_up_in_the_outline(traced):
    outline, _ = traced('<path d="M10 10h80v20h-60v60h-20z"/>')
    [shape] = outline.shapes
    corner = shape.outer[np.argmin(shape.outer @ [1, -1])]
    assert corner == pytest.approx([-40, 40]) and [40, -40] not in shape.outer.round(3).tolist()


def test_use_draws_a_shape_again_with_its_own_colour(traced):
    outline, _ = traced("""<defs><g id="tile"><rect width="30" height="30"/><rect x="10" y="10" width="10" height="10" fill="white"/></g>
        <symbol id="dot" viewBox="0 0 2 2"><circle cx="1" cy="1" r="1"/></symbol></defs>
        <use href="#tile" x="10" y="10"/><use href="#tile" transform="translate(60 10)"/><use href="#dot" x="40" y="60" width="20" height="20"/>""")
    assert len(outline.shapes) == 3 and outline.holes == 2
    assert outline.area == pytest.approx(2 * 800 + math.pi * 100, rel=1e-3)


# ---------------------------------------------------------------- what is the shape


def test_overlapping_shapes_are_joined_and_white_cuts(traced):
    outline, summary = traced(SQUARE.replace("80", "50", 1) + '<rect x="40" y="10" width="50" height="80" fill="#c00"/><circle cx="50" cy="50" r="20" fill="white"/>')
    assert len(outline.shapes) == 1 and outline.holes == 1
    assert outline.area == pytest.approx(6400 - math.pi * 400, rel=1e-3)
    assert "2 colors are joined" in summary


def test_black_over_a_white_cut_is_there_again(traced):
    outline, _ = traced(SQUARE + '<rect x="20" y="20" width="60" height="60" fill="#fff"/><rect x="40" y="40" width="20" height="20"/>')
    assert len(outline.shapes) == 2 and outline.area == pytest.approx(6400 - 3600 + 400)


def test_a_white_strip_past_the_edge_only_cuts(traced):
    outline, _ = traced(SQUARE + '<rect y="40" width="100" height="20" fill="white"/>')
    assert len(outline.shapes) == 2 and outline.area == pytest.approx(4800)


def test_the_colour_that_fills_the_page_is_the_background(traced):
    dark, summary = traced('<rect width="100%" height="100%" fill="#112"/><circle cx="50" cy="50" r="40" fill="white"/>')
    assert "stands out from the #111122 background" in summary and dark.area == pytest.approx(math.pi * 1600, rel=1e-3)
    light, _ = traced('<rect width="100" height="100" fill="ivory"/><circle cx="50" cy="50" r="40" fill="navy"/>')
    assert light.area == pytest.approx(dark.area)
    only, _ = traced('<rect width="100" height="100" fill="teal"/>')
    assert only.area == pytest.approx(6400)


def test_light_parts_of_a_logo_for_a_dark_page_are_not_lost(traced):
    white, _ = traced('<rect x="10" y="10" width="20" height="80" fill="white"/><rect x="60" y="10" width="30" height="80" fill="white"/>')
    assert len(white.shapes) == 2
    both, _ = traced('<rect x="10" y="10" width="20" height="80" fill="white"/><rect x="60" y="10" width="30" height="80" fill="orange"/>')
    assert len(both.shapes) == 2


def test_a_light_tile_behind_a_dark_mark_is_left_out_with_a_word_about_it(traced):
    tile = '<circle cx="50" cy="50" r="45" fill="white"/>' + SQUARE.replace("80", "40").replace('"10"', '"30"')
    outline, summary = traced(tile)
    assert outline.height == pytest.approx(80) and "left out as the background" in summary
    whole, summary = traced(tile, transparency="shape")
    assert whole.area == pytest.approx(math.pi * 1600, rel=1e-3) and "everything drawn" in summary


def test_a_threshold_cuts_the_lighter_colours(traced):
    body = '<circle cx="50" cy="50" r="40" fill="navy"/><rect x="40" y="40" width="20" height="20" fill="gold"/>'
    assert traced(body)[0].holes == 0
    assert traced(body, threshold=0.5)[0].holes == 1


def test_invert_takes_the_page_around_the_shape(traced):
    outline, summary = traced('<circle cx="50" cy="50" r="20"/>', width=100, invert=True)
    assert outline.holes == 1 and outline.area == pytest.approx(10000 - math.pi * 400, rel=1e-3) and "background" in summary


def test_opacity_counts_as_it_looks(traced):
    faint = SQUARE + '<g opacity=".1"><rect x="20" y="20" width="20" height="20" fill="white"/></g>'
    assert traced(faint)[0].holes == 0
    assert traced(faint.replace(".1", ".95"))[0].holes == 1
    assert traced(SQUARE + '<rect width="100" height="5" opacity="0"/>')[0].height == pytest.approx(80)


def test_parts_that_only_touch_are_faces_that_can_be_built(traced):
    outline, _ = traced('<path fill-rule="evenodd" d="M50 10L74 85L10 38H90L26 85z"/>')
    assert len(outline.shapes) == 5 and all(face.is_valid for face in outline.faces())


def test_a_tiny_dot_is_kept_and_a_dropped_one_is_counted(traced):
    outline, _ = traced(SQUARE.replace("80", "70", 1) + '<circle cx="89.8" cy="50" r=".2"/>')
    assert len(outline.shapes) == 2, "0.13 mm2 is there on purpose"
    _, summary = traced(SQUARE + '<circle cx="50" cy="50" r=".02" fill="white"/>')
    assert "1 piece or hole smaller than 0.01 mm2 was left out" in summary


# ---------------------------------------------------------------- styles


@pytest.mark.parametrize("body", [
    '<style>.cut{fill:#fff}</style>' + SQUARE + '<rect class="a cut" x="30" y="30" width="20" height="20"/>',
    '<style><![CDATA[ /* x */ #b, .none { fill : white !important } rect{fill:red} ]]></style>' + SQUARE + '<rect id="b" style="fill:blue" x="30" y="30" width="20" height="20"/>',
    '<style>g .in{fill:white} .in{fill:black}</style>' + SQUARE + '<g><rect class="in" x="30" y="30" width="20" height="20"/></g>',
    SQUARE + '<g fill="hsl(0 0% 100%)"><rect x="30" y="30" width="20" height="20"/></g>',
    SQUARE + '<g color="rgb(100%,100%,100%)"><rect fill="currentColor" x="30" y="30" width="20" height="20"/></g>',
    '<style>@media (prefers-color-scheme: dark){rect{fill:white}}</style>' + SQUARE + '<rect fill="#FFFF" x="30" y="30" width="20" height="20"/>',
])
def test_a_fill_is_found_wherever_it_is_set(traced, body):
    outline, _ = traced(body)
    assert outline.holes == 1 and outline.area == pytest.approx(6000)


def test_what_is_hidden_is_not_traced(traced):
    hidden = '<g display="none"><text>x</text></g><g style="visibility:hidden"><rect width="100" height="5"/></g><title>x</title><text> </text>'
    assert traced(SQUARE + hidden)[0].area == pytest.approx(6400)


def test_a_clip_path_cuts_exactly(traced):
    clip = '<clipPath id="c"><rect x="10" y="10" width="80" height="20"/></clipPath>'
    outline, _ = traced(clip + f'<g clip-path="url(#c)">{SQUARE}</g>')
    assert (outline.width, outline.height) == pytest.approx((80, 20))
    share = '<clipPath id="c" clipPathUnits="objectBoundingBox"><rect width="1" height=".5"/></clipPath>'
    assert traced(share + SQUARE.replace("/>", ' clip-path="url(#c)"/>'))[0].height == pytest.approx(40)


def test_a_gradient_within_the_shape_is_a_colour_like_any_other(traced):
    stops = '<linearGradient id="g"><stop stop-color="red"/><stop offset="1" style="stop-color:{}"/></linearGradient>'
    body = SQUARE.replace("/>", ' fill="url(#g)"/>')
    assert traced(stops.format("navy") + body)[0].area == pytest.approx(6400)
    with pytest.raises(outlines.TraceError, match="gradient that fades into the background.*transparency"):
        traced(stops.format("white") + body)
    assert traced(stops.format("white") + body, transparency="shape")[0].area == pytest.approx(6400)


# ---------------------------------------------------------------- what is refused


@pytest.mark.parametrize("body, message", [
    ("<text>Hi</text>", "text that is not turned into outlines.*Object to Path.*PNG"),
    ('<image href="data:image/png;base64,AAAA" width="9" height="9"/>', "a picture embedded in it.*PNG"),
    ('<mask id="m"/><g mask="url(#m)"/>', "a mask"),
    ('<filter id="f"><feGaussianBlur stdDeviation="3"/></filter><rect filter="url(#f)" width="9" height="9"/>', "a filter"),
    ('<pattern id="p"/><rect fill="url(#p)" width="9" height="9"/>', "a pattern"),
    ('<path marker-end="url(#m)" d="M0 0h9"/>', "arrowheads"),
    ("<style>g > rect{fill:white}</style>", "a style rule that is not read here"),
    ("<style>rect{transform:scale(2)}</style>" + SQUARE, "its style sets"),
    ('<g style="mix-blend-mode:multiply"/>', "blended"),
    ('<rect fill="oklch(1 0 0)" width="9" height="9"/>', "a color that is not read here"),
    ('<blob/>', "<blob>"),
    ('<use href="other.svg#part"/>', "another file"),
    ('<use href="#gone"/>', "not in the file"),
    ('<style>@import url("http://example.com/a.css");</style>', "another file"),
])
def test_what_has_no_exact_outline_is_refused_not_left_out(traced, body, message):
    with pytest.raises(outlines.TraceError, match=message):
        traced(SQUARE + body)


@pytest.mark.parametrize("body", [
    '<path d="M0 0L10 10 blob"/>', '<path d="L10 10"/>', '<path d="M0 0L1e300 5"/>', '<polygon points="1,2 3"/>', '<g transform="spin(4)"/>',
    '<rect width="wide" height="3"/>', "<g>", '<path d="M0 0L10"/>', '<path d="M0 0a1 1 0 2 0 5 5"/>', '<g transform="scale(1e200) scale(1e200)"/>',
])
def test_a_damaged_drawing_says_so(traced, body):
    with pytest.raises(outlines.TraceError):
        traced(SQUARE + body)


def test_an_empty_drawing_and_one_of_nothing_visible_are_refused(traced):
    for body in ("", '<rect width="0" height="5"/>', '<path d=""/>', '<rect width="5" height="5" fill="none"/>'):
        with pytest.raises(outlines.TraceError, match="Nothing was found"):
            traced(body)


# ---------------------------------------------------------------- untrusted files


def refused(tmp_path, text, message):
    path = tmp_path / "logo.svg"
    path.write_text(text)
    with pytest.raises(outlines.TraceError, match=message):
        outlines.trace(path, width=10)


def test_entities_open_nothing_and_do_not_multiply(tmp_path):
    (tmp_path / "secret").write_text("M0 0h9v9z")
    head = '<!DOCTYPE svg [{}]><svg xmlns="http://www.w3.org/2000/svg"><path d="&a;"/><text>&a;</text></svg>'
    refused(tmp_path, head.format(f'<!ENTITY a SYSTEM "file://{tmp_path}/secret">'), "other files")
    refused(tmp_path, head.format('<!ENTITY b "bbbbbbbb"><!ENTITY a "&b;&b;&b;&b;">'), "expands")
    refused(tmp_path, head.format('<!ENTITY % p SYSTEM "http://example.com/p.dtd"> %p;'), "other files")
    refused(tmp_path, '<!DOCTYPE svg SYSTEM "http://example.com/a.dtd"><svg xmlns="http://www.w3.org/2000/svg"><path d="&a;"/></svg>', "another file")
    # Illustrator writes its namespaces like this.
    (tmp_path / "ok.svg").write_text('<!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN" "http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd" '
                                     '[<!ENTITY ns_svg "http://www.w3.org/2000/svg">]><svg xmlns="&ns_svg;"><rect width="4" height="4"/></svg>')
    assert outlines.trace(tmp_path / "ok.svg", width=10)[0].area == pytest.approx(100)


def test_use_and_nesting_are_bounded(traced):
    doubling = "".join(f'<g id="g{i}"><use href="#g{i - 1}"/><use href="#g{i - 1}"/></g>' for i in range(1, 40))
    with pytest.raises(outlines.TraceError, match="too many to trace"):
        traced(f'<defs><rect id="g0" width="5" height="5"/>{doubling}</defs><use href="#g39"/>')
    with pytest.raises(outlines.TraceError, match="refers to itself"):
        traced('<g id="a"><use href="#a"/></g>')
    with pytest.raises(outlines.TraceError, match="refers to itself"):
        traced('<clipPath id="c" clip-path="url(#c)"><rect width="5" height="5"/></clipPath><rect clip-path="url(#c)" width="5" height="5"/>')
    with pytest.raises(outlines.TraceError, match="levels of groups"):
        traced("<g>" * 5000 + "</g>" * 5000)


def test_size_and_detail_are_bounded(traced, monkeypatch):
    monkeypatch.setattr(svg, "MAX_BYTES", 300)
    with pytest.raises(outlines.TraceError, match="larger than"):
        traced(SQUARE + "<!--" + "x" * 300 + "-->")
    monkeypatch.undo()
    with pytest.raises(outlines.TraceError, match="too many to trace"):
        traced("<g/>" * (svg.MAX_ELEMENTS + 1))
    monkeypatch.setattr(svg, "MAX_POINTS", 1000)
    with pytest.raises(outlines.TraceError, match="too detailed"):
        traced('<path d="M0 0' + "h1v1" * 600 + '"/>')
    monkeypatch.undo()
    with pytest.raises(outlines.TraceError, match="dashes"):
        traced('<path d="M0 0H100" stroke="red" stroke-dasharray=".0001"/>')


def test_a_script_is_not_part_of_the_drawing(traced):
    assert traced(SQUARE + '<script>document.write("x")</script>')[0].area == pytest.approx(6400)


# ---------------------------------------------------------------- against pictures and in designs


def test_the_logo_is_its_bubble_with_the_marks_cut_out():
    outline, summary = outlines.trace(DESIGN / "logo.svg", width=62)
    # The bubble is 620 units wide, from x 202 to 822, and its tail ends near y 837.
    assert outline.height == pytest.approx(62.4, abs=0.1)
    assert len(outline.shapes) == 1 and outline.holes == 2
    assert "drop shadow is left out" in summary and "background" in summary
    bars = 173.2 + 2 * 44  # the lines of one mark, 16 units wide
    bubble = 620 * 500 - (4 - math.pi) * 130**2
    assert bubble < outline.area * 100 + 2 * bars * 16 < bubble + 180 * 125  # and its tail


def test_the_wordmark_is_the_same_on_light_and_on_dark():
    light, _ = outlines.trace(DESIGN / "wordmark.svg", width=100)
    dark, _ = outlines.trace(DESIGN / "wordmark-on-dark.svg", width=100)
    assert len(light.shapes) == 5 and light.holes == 3
    assert dark.area == pytest.approx(light.area) and dark.height == pytest.approx(light.height)
    # The O is a ring 84 units wide round a circle of 188, and nothing in the name is taller.
    ring = max(light.shapes, key=lambda shape: shape.outer[:, 0].max())
    unit = np.ptp(ring.outer[:, 0]) / 460
    assert ring.area / unit**2 == pytest.approx(2 * math.pi * 188 * 84, rel=1e-3)


def test_a_drawing_and_a_picture_of_it_give_the_same_outline(traced, tmp_path):
    image = Image.new("RGB", (2000, 2000), "white")
    draw = ImageDraw.Draw(image)
    draw.ellipse((200, 200, 1800, 1800), fill="black")
    draw.rectangle((800, 800, 1200, 1200), fill="white")
    image.save(tmp_path / "same.png")
    picture, _ = outlines.trace(tmp_path / "same.png", width=80)
    drawing, _ = traced('<circle cx="50" cy="50" r="40"/><rect x="40" y="40" width="20" height="20" fill="white"/>')
    assert drawing.area == pytest.approx(picture.area, rel=0.005) and drawing.holes == picture.holes == 1


def test_a_design_reads_a_drawings_outline_like_any_other(traced, tmp_path):
    outline, _ = traced('<circle cx="50" cy="50" r="40"/><circle cx="50" cy="50" r="20" fill="white"/>')
    outlines.save(outline, tmp_path, "ring")
    script = tmp_path / "part.py"
    script.write_text('from build123d import *\nfrom threedpo import outlines\n\npart = extrude(outlines.load("ring.outline.json").faces()[0], amount=2)\n')
    part, _ = run_design(script)
    assert part.is_valid and part.volume == pytest.approx(math.pi * 1200 * 2, rel=1e-3)


def test_the_worker_traces_a_drawing_and_refuses_one_with_text(tmp_path):
    (tmp_path / "designs" / "badge").mkdir(parents=True)
    request = {"id": 1, "op": "trace", "workdir": str(tmp_path), "name": "badge", "picture": "./logo.svg", "width": 25}
    (tmp_path / "logo.svg").write_text(f'<svg xmlns="http://www.w3.org/2000/svg">{SQUARE}</svg>')
    reply = worker.answer(json.dumps(request))
    assert reply["ok"] and reply["file"] == "logo.outline.json" and reply["area"] == pytest.approx(625)
    (tmp_path / "logo.svg").write_text('<svg xmlns="http://www.w3.org/2000/svg"><text>Hi</text></svg>')
    reply = worker.answer(json.dumps(request))
    assert not reply["ok"] and reply["kind"] == "request" and "text" in reply["error"]
