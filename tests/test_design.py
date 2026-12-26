import json
import shutil
from pathlib import Path

import numpy as np
import pytest
import trimesh

from threedpo import pkvm, viewport
from threedpo.design import VIEWPORT_NAME, DesignError, bed_size, build, check, is_mesh, run_design

BED = (256, 256, 256)


def design(tmp_path, body):
    script = tmp_path / "widget" / "part.py"
    script.parent.mkdir()
    script.write_text("from build123d import *\n" + body)
    return script


def statuses(result):
    return {check.name: check.status for check in result.checks}


def test_matching_box_passes_every_check(tmp_path):
    script = design(tmp_path, "EXPECT = {'size': (20, 10, 5), 'volume': (900, 1100)}\npart = Box(20, 10, 5)\n")

    result, _ = build(script, tmp_path / "out", BED)

    assert not result.failed
    assert set(statuses(result).values()) == {"ok"}
    assert result.stl.is_file() and result.step.is_file()


def test_wrong_size_and_volume_fail(tmp_path):
    script = design(tmp_path, "EXPECT = {'size': (20, 10, 6), 'volume': (10, 20)}\npart = Box(20, 10, 5)\n")

    result, _ = build(script, tmp_path / "out", BED)

    assert result.failed
    assert statuses(result)["size"] == "fail"
    assert statuses(result)["volume"] == "fail"


def test_missing_expectations_warn_instead_of_passing(tmp_path):
    script = design(tmp_path, "part = Box(20, 10, 5)\n")

    result, _ = build(script, tmp_path / "out", BED)

    assert statuses(result)["size"] == "warn"
    assert statuses(result)["volume"] == "warn"


def test_part_without_a_flat_underside_fails_bed_contact(tmp_path):
    script = design(tmp_path, "part = Sphere(10)\n")

    result, _ = build(script, tmp_path / "out", BED)

    assert statuses(result)["bed contact"] == "fail"
    assert statuses(result)["overhangs"] == "warn"


@pytest.mark.parametrize("size", ["300, 10, 5", "10, 10, 300"])
def test_a_part_too_big_for_the_printer_is_built_and_fails_only_that_check(tmp_path, size):
    script = design(tmp_path, f"EXPECT = {{'size': ({size}), 'volume': (1, 1e9)}}\npart = Box({size})\n")

    result, _ = build(script, tmp_path / "out", BED)

    assert [check.name for check in result.checks if check.status == "fail"] == ["fits printer"] and result.failed
    assert next(check.detail for check in result.checks if check.name == "fits printer").endswith("make it smaller, or split it into pieces")
    assert result.stl.is_file() and (tmp_path / "out" / VIEWPORT_NAME).is_file()


def test_a_part_too_big_for_the_printer_even_in_pieces_is_not_built(tmp_path):
    script = design(tmp_path, "part = Box(8000, 10, 5)\n")

    with pytest.raises(DesignError, match="The part would be 8000 x 10 x 5 mm, too big for the printer’s 256 x 256 x 256 mm build volume even in 24 pieces"):
        build(script, tmp_path / "out", BED)

    assert not (tmp_path / "out").exists()


def test_a_part_as_long_as_the_plate_turned_a_quarter_turn_is_built(tmp_path):
    script = design(tmp_path, "part = Box(10, 250, 5)\n")

    result, _ = build(script, tmp_path / "out", (256, 200, 256))

    assert statuses(result)["fits printer"] == "ok"


def test_bed_size_reads_the_machine_preset():
    machine = {"printable_area": ["0x0", "256x0", "256x256", "0x256"], "printable_height": "256"}

    assert bed_size(machine) == (256, 256, 256)


def test_overrides_build_a_variant_and_leave_the_code_alone(tmp_path):
    body = "LENGTH = 20\nEXPECT = {'size': (LENGTH, 10, 5), 'volume': (45 * LENGTH, 55 * LENGTH)}\npart = Box(LENGTH, 10, 5)\n"
    script = design(tmp_path, body)

    result, _ = build(script, tmp_path / "out", BED, overrides={"LENGTH": 30})

    assert result.size == (30, 10, 5)
    assert not result.failed  # EXPECT is written over the parameter, so it follows the override
    assert script.read_text().endswith(body)


def test_fixed_expectations_fail_under_an_override(tmp_path):
    script = design(tmp_path, "LENGTH = 20\nEXPECT = {'size': (20, 10, 5), 'volume': (900, 1100)}\npart = Box(LENGTH, 10, 5)\n")

    result, _ = build(script, tmp_path / "out", BED, overrides={"LENGTH": 30})

    assert statuses(result)["size"] == "fail"
    assert statuses(result)["volume"] == "fail"


def test_the_build_writes_the_viewport_mesh(tmp_path):
    script = design(tmp_path, "part = Box(20, 10, 5)\n")

    result, part = build(script, tmp_path / "out", BED)
    header, _ = pkvm.read(tmp_path / "out" / VIEWPORT_NAME)

    assert (result.faces, result.viewport_triangles) == (6, 12) == (len(header["faces"]), header["triangleCount"])
    assert header["tolerance"] == viewport.TOLERANCE_MM
    assert "seconds" not in json.loads((tmp_path / "out" / "report.json").read_text())


def test_the_viewport_mesh_is_coarser_than_the_stl(tmp_path):
    script = design(tmp_path, "part = Cylinder(10, 5)\n")

    result, _ = build(script, tmp_path / "out", BED, mesh_out=tmp_path / "view.pkvm")
    header, _ = pkvm.read(tmp_path / "view.pkvm")

    assert not (tmp_path / "out" / VIEWPORT_NAME).exists()
    assert header["triangleCount"] == result.viewport_triangles < result.triangles / 2


def test_a_design_can_say_which_side_is_its_front(tmp_path):
    for body in ("part = Box(20, 10, 5)\n", MESH_DESIGN):
        for front in (None, "+X", "-X", "+Y", "-Y"):
            script = design(tmp_path, body + (f'FRONT = "{front}"\n' if front else ""))

            result, _ = build(script, tmp_path / "out", BED)
            header, _ = pkvm.read(tmp_path / "out" / VIEWPORT_NAME)

            assert result.front == header.get("front") == front
            assert json.loads((tmp_path / "out" / "report.json").read_text())["front"] == front
            shutil.rmtree(script.parent)


@pytest.mark.parametrize("front", ["'left'", "'+Z'", "'Y'", "(0, -1)", "['-Y']", "-90", "None", "''"])
def test_a_front_that_is_no_side_is_an_error(tmp_path, front):
    script = design(tmp_path, f"FRONT = {front}\npart = Box(20, 10, 5)\n")

    with pytest.raises(DesignError, match=r'^FRONT is .*"\+X", "-X", "\+Y" or "-Y"'):
        build(script, tmp_path / "out", BED)


def test_a_design_that_leaves_no_shape_is_an_error(tmp_path):
    for body in ("LENGTH = 20\n", "part = Part()\n"):
        script = design(tmp_path, body)
        with pytest.raises(DesignError):
            run_design(script)
        shutil.rmtree(script.parent)


def test_a_design_runs_in_its_own_folder_and_the_folder_is_restored(tmp_path):
    script = design(tmp_path, "from pathlib import Path\nHERE = Path.cwd().name\npart = Box(1, 1, 1)\n")
    before = Path.cwd()

    _, namespace = run_design(script)

    assert namespace["HERE"] == "widget"
    assert Path.cwd() == before


MESH_DESIGN = """import trimesh
EXPECT = {'size': (20, 10, 5), 'volume': (990, 1010)}
part = trimesh.creation.box((20, 10, 5))
"""


def test_a_mesh_design_is_checked_exported_and_drawn_as_one_face(tmp_path):
    script = design(tmp_path, MESH_DESIGN)

    result, part = build(script, tmp_path / "out", BED)
    header, _ = pkvm.read(tmp_path / "out" / VIEWPORT_NAME)

    assert is_mesh(part)
    assert not result.failed
    assert set(statuses(result).values()) == {"ok"}
    assert result.step is None and result.stl.is_file()
    assert (result.size, result.volume_mm3, result.solids) == ((20, 10, 5), 1000, 1)
    assert not header["cad"] and result.faces == 1
    assert trimesh.load_mesh(result.stl).bounds[0][2] == 0  # the STL stands on the bed


@pytest.mark.parametrize("body", ["part = Sphere(5)\n", "part = Box(10, 10, 4) + Pos(0, 0, 2) * Sphere(4)\n"])
def test_a_rounded_part_has_no_holes_at_its_poles(tmp_path, body):
    result, _ = build(design(tmp_path, body), tmp_path / "out", BED)

    assert statuses(result)["watertight mesh"] == "ok"


def test_checks_accept_a_mesh_in_memory(tmp_path):
    mesh = trimesh.creation.icosphere(radius=10)

    checks = {c.name: c.status for c in check(mesh, mesh, {"size": (20, 20, 20)}, BED)}

    assert checks["valid solid"] == "ok"
    assert checks["size"] == "ok"
    assert checks["volume"] == "warn"
    assert checks["bed contact"] == "fail"


def test_an_open_mesh_is_not_a_valid_solid():
    mesh = trimesh.creation.box((20, 10, 5))
    mesh.update_faces(np.arange(len(mesh.faces)) > 1)  # take the top off

    checks = {c.name: c.status for c in check(mesh, mesh, {}, BED)}

    assert checks["valid solid"] == "fail"
    assert checks["watertight mesh"] == "fail"
