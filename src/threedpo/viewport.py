"""Write the mesh the app's 3D view draws, as a .pkvm file.

Face i of the file is part.faces()[i], in build123d's own order, and each face's triangles are a
contiguous run. Picking in the app depends on that. A plain mesh has no CAD faces and is written
as a single face 0 with no edges.
"""

import math
from pathlib import Path

import numpy as np
from build123d import GeomType
from nanocct.BRep import BRep_Tool
from nanocct.BRepLib import BRepLib
from nanocct.GeomAbs import GeomAbs_Shape
from nanocct.TopAbs import TopAbs_Orientation
from nanocct.TopLoc import TopLoc_Location

from . import pkvm

# Tessellation for the 3D view. The STL that gets sliced keeps its own, finer settings in design.py.
TOLERANCE_MM = 0.03
ANGULAR_TOLERANCE_RAD = 0.25
SMOOTH_SHADING_DEG = 30  # on a plain mesh, facets that meet at less than this are shaded as one surface


def write_cad(part, out: Path, source: str, bodies=(), listed=(), front: str | None = None) -> tuple[int, int]:
    """Tessellate a build123d part face by face and write it. Returns (faces, triangles).

    For a design in several colours `bodies` is its bodies and `listed` what `bodies.assign` says of them.
    `front` is the side the design marks as its front."""
    part.mesh(TOLERANCE_MM, ANGULAR_TOLERANCE_RAD)
    BRepLib.EncodeRegularity_s(part.wrapped, 1e-3)
    faces = list(part.faces())
    edges = list(part.edges())
    edge_index = {edge: i for i, edge in enumerate(edges)}
    edge_points: dict[int, np.ndarray] = {}
    edge_faces: dict[int, list[int]] = {i: [] for i in range(len(edges))}
    seams = set()

    body_of: dict = {}
    for number, body in enumerate(bodies):
        for face in body.shape.faces():
            body_of.setdefault(face, number)  # one that two bodies share is listed once, in `faces` as here

    positions, normals, indices, face_records = [], [], [], []
    triangle_count = vertex_count = 0
    for face_number, face in enumerate(faces):
        location = TopLoc_Location()
        triangulation = BRep_Tool.Triangulation_s(face.wrapped, location)
        kind = face.geom_type.name.lower() if isinstance(face.geom_type, GeomType) else str(face.geom_type)
        if triangulation is None:
            face_records.append({"index": face_number, "triStart": triangle_count, "triCount": 0, "type": kind, "area": 0})
            continue
        rotation, translation = _transform(location)
        reversed_face = face.wrapped.Orientation() == TopAbs_Orientation.TopAbs_REVERSED
        nodes = np.array(triangulation.InternalNodes(), dtype=np.float64) @ rotation.T + translation
        if not triangulation.HasNormals():
            triangulation.ComputeNormals()
        face_normals = np.array(triangulation.InternalNormals(), dtype=np.float64).reshape(-1, 3) @ rotation.T
        face_normals /= np.maximum(np.linalg.norm(face_normals, axis=1, keepdims=True), 1e-12)
        triangles = np.array(triangulation.InternalTriangles(), dtype=np.int64).reshape(-1, 3) - 1
        if reversed_face:
            face_normals = -face_normals
            triangles = triangles[:, [0, 2, 1]]
        positions.append(nodes)
        normals.append(face_normals)
        indices.append(triangles + vertex_count)
        face_records.append({"index": face_number, "triStart": triangle_count, "triCount": len(triangles), "type": kind, "area": round(face.area, 4)})

        for edge in face.edges():
            number = edge_index.get(edge)
            if number is None or BRep_Tool.Degenerated_s(edge.wrapped):
                continue
            edge_faces[number].append(face_number)
            if BRep_Tool.IsClosed_s(edge.wrapped, face.wrapped):
                seams.add(number)
            if number not in edge_points:
                polygon = BRep_Tool.PolygonOnTriangulation_s(edge.wrapped, triangulation, location)
                if polygon is not None:
                    edge_points[number] = nodes[[polygon.Node(k) - 1 for k in range(1, polygon.NbNodes() + 1)]]
        triangle_count += len(triangles)
        vertex_count += len(nodes)

    if bodies:
        for record, face in zip(face_records, faces):
            record["body"] = body_of[face]

    if not triangle_count:
        raise ValueError("the part has no surface to draw")

    points, edge_records, point_start = [], [], 0
    for number, edge in enumerate(edges):
        if number not in edge_points:
            continue
        adjacent = sorted(set(edge_faces[number]))
        smooth = False
        if len(adjacent) == 2:
            continuity = BRep_Tool.Continuity_s(edge.wrapped, faces[adjacent[0]].wrapped, faces[adjacent[1]].wrapped)
            smooth = continuity != GeomAbs_Shape.GeomAbs_C0
        edge_records.append({
            "index": number, "pointStart": point_start, "pointCount": len(edge_points[number]), "faces": adjacent,
            "seam": number in seams, "smooth": smooth,
        })
        points.append(edge_points[number])
        point_start += len(edge_points[number])

    all_positions = np.concatenate(positions)
    all_indices = np.concatenate(indices)
    pkvm.write(
        out, positions=all_positions, normals=np.concatenate(normals), indices=all_indices, faces=face_records,
        edge_points=np.concatenate(points) if points else np.zeros((0, 3)), edges=edge_records,
        meta={
            "source": source, "cad": True, "units": "mm", "tolerance": TOLERANCE_MM, "angularTolerance": ANGULAR_TOLERANCE_RAD,
            "bounds": [all_positions.min(0).tolist(), all_positions.max(0).tolist()],
        }
        | ({"bodies": [{"label": body["label"], "colour": body["colour"]} for body in listed]} if bodies else {})
        | ({"front": front} if front else {}),
    )
    return len(faces), len(all_indices)


def write_mesh(mesh, out: Path, source: str, front: str | None = None, bodies=(), listed=()) -> tuple[int, int]:
    """Write a trimesh mesh as one face, or a mesh design in several colours as one face for each
    of its `bodies`, which `listed` is what `bodies.assign` says of. Returns (faces, triangles)."""
    from .bodies import as_trimesh  # here, so that a CAD design does not load the mesh kernel

    pieces = [as_trimesh(body.shape) for body in bodies] or [mesh]
    corners, normals, records, start = [], [], [], 0
    for number, piece in enumerate(pieces):
        vertices = np.asarray(piece.vertices, dtype=np.float64)
        triangles = np.asarray(piece.faces, dtype=np.int64)
        # Vertices are not shared, so a low-polygon mesh keeps flat facets; where the mesh is dense
        # enough to be a curved surface, the vertex normals smooth it.
        corners.append(vertices[triangles].reshape(-1, 3))
        flat = np.repeat(np.asarray(piece.face_normals, dtype=np.float64), 3, axis=0)
        smooth = np.asarray(piece.vertex_normals, dtype=np.float64)[triangles].reshape(-1, 3)
        agree = (flat * smooth).sum(1, keepdims=True) > math.cos(math.radians(SMOOTH_SHADING_DEG))
        normals.append(np.where(agree, smooth, flat))
        records.append({"index": number, "triStart": start, "triCount": len(triangles), "type": "mesh", "area": float(piece.area)}
                       | ({"body": number} if bodies else {}))
        start += len(triangles)
    positions = np.concatenate(corners)
    pkvm.write(
        out, positions=positions, normals=np.concatenate(normals), indices=np.arange(len(positions)).reshape(-1, 3),
        faces=records, edge_points=np.zeros((0, 3)), edges=[],
        meta={"source": source, "cad": False, "units": "mm", "bounds": [positions.min(0).tolist(), positions.max(0).tolist()]}
        | ({"bodies": [{"label": body["label"], "colour": body["colour"]} for body in listed]} if bodies else {})
        | ({"front": front} if front else {}),
    )
    return len(records), start


def _transform(location) -> tuple[np.ndarray, np.ndarray]:
    transformation = location.Transformation()
    matrix = transformation.VectorialPart()
    shift = transformation.TranslationPart()
    rotation = np.array([[matrix.Value(row, column) for column in (1, 2, 3)] for row in (1, 2, 3)])
    return rotation, np.array([shift.X(), shift.Y(), shift.Z()])
