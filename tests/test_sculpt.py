import math

import numpy as np
import pytest
import trimesh

from threedpo import meshdoc
from threedpo import sculpt as s
from threedpo.design import build
from threedpo.template import sculpt_guide

BED = (256, 256, 256)


def closed(solid):
    mesh = solid.to_mesh()
    return trimesh.Trimesh(np.asarray(mesh.vert_properties)[:, :3], np.asarray(mesh.tri_verts), process=True).is_watertight


def test_a_ball_has_a_balls_size_and_volume():
    ball = s.ball((3, -2, 20), 10).mesh()

    assert meshdoc.size(ball) == pytest.approx((20, 20, 20), abs=0.1)
    assert ball.volume() == pytest.approx(4 / 3 * math.pi * 10**3, rel=0.01)
    assert closed(ball)


def test_what_is_below_the_bed_is_cut_off_flat():
    half = s.ball((0, 0, 0), 10).mesh()

    assert meshdoc.bounds(half)[0][2] == pytest.approx(0, abs=1e-3)
    assert half.trim_by_plane((0, 0, 1), 0.01).volume() == pytest.approx(2 / 3 * math.pi * 10**3, rel=0.01)
    assert meshdoc.footprint(half).area() == pytest.approx(math.pi * 10**2, rel=0.03)
    assert meshdoc.bounds(s.ball((0, 0, 0), 10).mesh(bed=None))[0][2] == pytest.approx(-10, abs=0.1)


def test_a_blend_fills_the_seam_and_a_sharp_join_does_not():
    left, right = s.ball((-6, 0, 20), 8), s.ball((6, 0, 20), 8)
    sharp, soft = s.blend(left, right, k=0).mesh(), s.blend(left, right, k=4).mesh()

    assert soft.volume() > 1.01 * sharp.volume()
    assert meshdoc.size(soft)[0] == pytest.approx(meshdoc.size(sharp)[0], abs=0.1)


def test_forms_far_apart_stay_two_bodies_that_both_close():
    both = s.ball((0, 12, 8), 5).both_sides().mesh()

    assert len(both.decompose()) == 2 and closed(both)


def test_a_limb_passes_through_its_points_and_takes_their_radii():
    limb = s.limb([(0, 0, 10, 4), (20, 0, 14, 3), (40, 0, 10, 1)], wide=1.5)

    assert limb.mesh().volume() > 0
    assert limb.at((20, 0, 14), (0, 0, 1)) == pytest.approx((20, 0, 17), abs=0.1)
    assert limb.at((20, 0, 14), (0, 1, 0)) == pytest.approx((20, 4.5, 14), abs=0.1)


def test_a_turned_form_goes_the_way_a_right_hand_turns():
    arm = s.limb([(0, 0, 0, 1), (10, 0, 0, 1)]).turn("Z", 90)

    assert arm.at((0, 5, 0), (0, 1, 0)) == pytest.approx((0, 11, 0), abs=0.1)
    assert arm.high[1] == pytest.approx(11, abs=0.01)


def test_an_engraving_goes_only_as_deep_as_asked():
    ball = s.ball((0, 0, 20), 10)
    engraved = ball.engrave(s.sheet([(-20, 0, 20), (20, 0, 20)], 2), 1)

    assert engraved.at((0, 0, 20), (1, 0, 0))[0] == pytest.approx(9, abs=0.1)
    assert engraved.at((0, 0, 20), (0, 0, 1))[2] == pytest.approx(30, abs=0.1)
    assert len(engraved.mesh().decompose()) == 1


def test_length_is_the_finished_longest_side():
    assert max(meshdoc.size(s.ball((0, 0, 9), (10, 5, 5)).mesh(length=42))) == pytest.approx(42)


def test_thin_and_touching_forms_still_close():
    spikes = [s.limb([(x, 0, 2, 1.5), (x, 0, 9, 0.05)]) for x in range(0, 30, 3)]

    assert closed(s.blend(s.ball((13, 0, 2), (18, 4, 2.5)), *spikes, k=0.3).mesh())


@pytest.mark.parametrize("make", [
    lambda: s.limb([(0, 0, 0, 1)]), lambda: s.limb([(0, 0, 0), (1, 0, 0)]), lambda: s.blend(),
    lambda: s.ball((0, 0, -20), 5).mesh(), lambda: s.ball((0, 0, 9), 9).at((50, 0, 0), (0, 0, 1)),
    lambda: s.ball((0, 0, 9), 9).turn("up", 9), lambda: s.ball((0, 0, 9), 9).mesh(detail=0.01),
])
def test_what_cannot_be_made_is_said(make):
    with pytest.raises(ValueError):
        make()


def test_the_guides_example_passes_its_checks_at_any_size(tmp_path):
    code = sculpt_guide().split("## An example")[1].split("```python\n")[1].split("```")[0]
    script = tmp_path / "elephant" / "part.py"
    script.parent.mkdir()
    script.write_text(code)

    for number, overrides in enumerate((None, {"LENGTH": 120, "EYE_SIZE": 2})):
        result, _ = build(script, tmp_path / str(number), BED, overrides=overrides)
        assert not result.failed, [check for check in result.checks if check.status == "fail"]
