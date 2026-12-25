import numpy as np
import trimesh
from build123d import Box, Cylinder, GeomType, Pos

from threedpo import pkvm
from threedpo.viewport import ANGULAR_TOLERANCE_RAD, TOLERANCE_MM, write_cad, write_mesh


def drilled_block():
    return Box(20, 10, 5) - Pos(4, 0, 0) * Cylinder(2, 5)


def test_face_ids_are_positions_in_part_faces(tmp_path):
    part = drilled_block()

    faces, triangles = write_cad(part, tmp_path / "part.pkvm", "part.py")
    header, arrays = pkvm.read(tmp_path / "part.pkvm")

    assert faces == len(part.faces()) == len(header["faces"]) == 7
    assert triangles == header["triangleCount"] == len(arrays["indices"])
    assert [record["type"] for record in header["faces"]] == [face.geom_type.name.lower() for face in part.faces()]
    # each face's triangles are a contiguous run, and together the runs cover every triangle
    start = 0
    for number, record in enumerate(header["faces"]):
        assert (record["index"], record["triStart"]) == (number, start)
        start += record["triCount"]
    assert start == triangles


def test_each_faces_triangles_lie_on_that_face(tmp_path):
    part = drilled_block()

    write_cad(part, tmp_path / "part.pkvm", "part.py")
    header, arrays = pkvm.read(tmp_path / "part.pkvm")

    for face, record in zip(part.faces(), header["faces"]):
        run = arrays["indices"][record["triStart"] : record["triStart"] + record["triCount"]]
        points = arrays["positions"][run.reshape(-1)]
        box = face.bounding_box()
        assert (points >= np.array([box.min.X, box.min.Y, box.min.Z]) - 1e-3).all()
        assert (points <= np.array([box.max.X, box.max.Y, box.max.Z]) + 1e-3).all()
        if face.geom_type == GeomType.PLANE:
            normal = face.normal_at(face.center())
            assert np.allclose(arrays["normals"][run.reshape(-1)], [normal.X, normal.Y, normal.Z], atol=1e-5)


def test_triangles_wind_outwards_and_close_the_solid(tmp_path):
    part = drilled_block()

    write_cad(part, tmp_path / "part.pkvm", "part.py")
    header, arrays = pkvm.read(tmp_path / "part.pkvm")
    mesh = trimesh.Trimesh(arrays["positions"], arrays["indices"], process=True)

    assert mesh.is_watertight
    assert abs(mesh.volume - part.volume) / part.volume < 0.01  # positive, so the winding is outward
    assert header["cad"] and header["units"] == "mm"
    assert (header["tolerance"], header["angularTolerance"]) == (TOLERANCE_MM, ANGULAR_TOLERANCE_RAD)
    assert np.allclose(header["bounds"], [[-10, -5, -2.5], [10, 5, 2.5]], atol=1e-4)


def test_edges_name_their_faces_and_mark_the_cylinder_seam(tmp_path):
    part = drilled_block()

    write_cad(part, tmp_path / "part.pkvm", "part.py")
    header, arrays = pkvm.read(tmp_path / "part.pkvm")

    assert header["edgePointCount"] == len(arrays["edgePoints"]) == sum(edge["pointCount"] for edge in header["edges"])
    cylinder = next(i for i, face in enumerate(part.faces()) if face.geom_type == GeomType.CYLINDER)
    seams = [edge for edge in header["edges"] if edge["seam"]]
    assert seams and all(edge["faces"] == [cylinder] for edge in seams)
    assert all(len(edge["faces"]) == 2 for edge in header["edges"] if not edge["seam"])


def test_a_plain_mesh_is_one_face_with_no_edges(tmp_path):
    mesh = trimesh.creation.box((20, 10, 5))

    faces, triangles = write_mesh(mesh, tmp_path / "mesh.pkvm", "part.py")
    header, arrays = pkvm.read(tmp_path / "mesh.pkvm")

    assert (faces, triangles) == (1, 12)
    assert not header["cad"] and header["edges"] == []
    assert header["faces"] == [{"index": 0, "triStart": 0, "triCount": 12, "type": "mesh", "area": 700.0}]
    assert header["vertexCount"] == 36  # corners are not shared, so the box keeps flat sides
    assert np.allclose(np.abs(arrays["normals"]).max(axis=1), 1)
