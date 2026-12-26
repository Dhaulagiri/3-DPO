import math
import runpy

import model_files
import numpy as np
import pytest

from threedpo import meshdoc
from threedpo.mesh_import import closed_solid, import_mesh, triangles
from threedpo.modelfile import ModelFileError, weld

BORE_MM3 = math.pi * model_files.BORE_RADIUS**2 * model_files.BORE_DEPTH


def imported(tmp_path, source, name="knob", plate=None):
    reply = import_mesh(source, tmp_path, name, plate)
    return reply, tmp_path / "designs" / name


def test_stl_becomes_a_design_on_the_bed(tmp_path):
    moved = model_files.triangles(model_files.knob_body() - model_files.bore()) + [100, -40, 7]
    reply, folder = imported(tmp_path, model_files.write_stl(tmp_path / "moved.stl", moved))

    design = runpy.run_path(str(folder / "part.py"))
    low, high = meshdoc.bounds(design["part"])
    assert low == pytest.approx((-15, -15, 0), abs=1e-3) and high == pytest.approx((15, 15, 20), abs=1e-3)
    assert reply["size"] == [30, 30, 20] and reply["bodies"] == 1 and reply["repair"] is None
    assert design["EXPECT"]["size"] == (30, 30, 20)
    assert design["EXPECT"]["volume"][0] < design["part"].volume() < design["EXPECT"]["volume"][1]
    assert reply["attribution"] is reply["description"] is reply["project"] is None


def test_negative_parts_are_cut_away(tmp_path):
    reply, _ = imported(tmp_path, model_files.knob_3mf(tmp_path))
    whole, _ = imported(tmp_path, model_files.knob_stl(tmp_path), "stl")

    assert reply["negative_parts_removed_mm3"] == pytest.approx(BORE_MM3, rel=0.01)
    assert reply["volume_mm3"] == whole["volume_mm3"]


def test_a_project_is_kept_to_slice_later(tmp_path):
    reply, folder = imported(tmp_path, model_files.project_3mf(tmp_path))

    assert len(reply["project"]["plates"]) == 2
    assert (folder / "source" / "model.3mf").is_file()
    assert not (imported(tmp_path, model_files.knob_3mf(tmp_path), "plain")[1] / "source").exists()


def test_only_the_first_plate_of_a_project_comes_in(tmp_path):
    reply, folder = imported(tmp_path, model_files.project_3mf(tmp_path))

    assert reply["plate"] == 1 and reply["size"] == [20, 20, 8] and reply["bodies"] == 1
    assert "source.stl" in (folder / "part.py").read_text()


def test_another_plate_is_kept_beside_the_first(tmp_path):
    project = model_files.project_3mf(tmp_path)
    imported(tmp_path, project)
    first = (tmp_path / "designs" / "knob" / "source.stl").read_bytes()
    reply, folder = imported(tmp_path, folder_project := tmp_path / "designs" / "knob" / "source" / "model.3mf", plate=2)

    assert reply["plate"] == 2 and reply["size"] == [40, 30, 10]
    assert runpy.run_path(str(folder / "part.py"))["part"].volume() == pytest.approx(12000)
    assert (folder / "source.stl").read_bytes() == first and (folder / "source-plate-2.stl").is_file()
    assert folder_project.is_file()


@pytest.mark.parametrize("plate", [0, 3, True])
def test_a_plate_the_project_does_not_have_is_refused(tmp_path, plate):
    with pytest.raises(ModelFileError, match="no plate"):
        imported(tmp_path, model_files.project_3mf(tmp_path), plate=plate)


def test_a_plate_with_nothing_on_it_is_refused(tmp_path):
    near = model_files.Item("Near", [model_files.Part(model_files.box(10, 10, 10))])
    far = model_files.Item("Far", [model_files.Part(model_files.box(5, 5, 5))], plate=3)
    path = model_files.write_3mf(tmp_path / "gap.3mf", model_files.Project([near, far], plates=["", "", ""]))

    with pytest.raises(ModelFileError, match="Plate 2 has nothing"):
        imported(tmp_path, path, plate=2)


def test_a_mirrored_part_still_adds_volume(tmp_path):
    item = model_files.Item("Box", [model_files.Part(model_files.box(10, 10, 10))])
    path = model_files.write_3mf(tmp_path / "box.3mf", model_files.Project([item]))
    from test_modelfile import repack

    mirrored = repack(path, tmp_path / "mirrored.3mf", **{"3D/3dmodel.model": lambda x: x.replace('transform="1 0 0', 'transform="-1 0 0')})

    assert imported(tmp_path, mirrored)[0]["volume_mm3"] == 1000


def soup_of_knob():
    return model_files.triangles(model_files.knob_body() - model_files.bore())


def test_a_small_gap_is_closed_and_reported(tmp_path):
    soup = soup_of_knob()
    areas = np.linalg.norm(np.cross(soup[:, 1] - soup[:, 0], soup[:, 2] - soup[:, 0]), axis=1)
    gap = np.delete(soup, np.argmin(areas), axis=0)
    reply, _ = imported(tmp_path, model_files.write_stl(tmp_path / "gap.stl", gap))

    assert reply["repair"]["accepted"] and abs(reply["repair"]["volume_change_pct"]) < 1
    assert reply["volume_mm3"] == pytest.approx(13528.5, rel=0.01)


def test_faces_turned_the_wrong_way_are_turned_back():
    vertices, faces = weld(soup_of_knob())
    faces[::5] = faces[::5, ::-1]

    solid, repair = closed_solid(vertices, faces)

    assert repair["volume_change_pct"] == pytest.approx(0, abs=0.01)
    assert solid.volume() == pytest.approx(13528.5, rel=0.001)


def test_a_hollow_stays_hollow():
    ball = meshdoc.Manifold.sphere(10, 64)
    solid, repair = closed_solid(*weld(triangles(ball - meshdoc.Manifold.sphere(6, 64))))

    assert repair is None
    assert solid.volume() == pytest.approx(ball.volume() * (1 - 0.6**3), rel=0.001)


def test_a_repair_that_changes_the_volume_is_refused_and_writes_nothing(tmp_path):
    soup = soup_of_knob()
    open_shell = soup[soup[:, :, 2].min(axis=1) < 1]  # no top: closing it means inventing one
    source = model_files.write_stl(tmp_path / "open.stl", open_shell)

    with pytest.raises(ModelFileError, match="would change its volume by") as refusal:
        import_mesh(source, tmp_path, "knob")
    assert refusal.value.kind == "request"
    assert not (tmp_path / "designs").exists()


@pytest.mark.parametrize("name", ["../escape", "a/b", "", ".."])
def test_a_name_cannot_leave_the_designs_folder(tmp_path, name):
    with pytest.raises(ModelFileError, match="cannot be used"):
        import_mesh(model_files.knob_stl(tmp_path), tmp_path, name)


def test_a_name_cannot_put_code_into_the_design(tmp_path):
    name = '"""+boom()+"""'
    _, folder = imported(tmp_path, model_files.knob_stl(tmp_path), name)

    assert runpy.run_path(str(folder / "part.py"))["part"].volume() > 0
