"""Tessellate a build123d part face by face and write a .pkvm file, for the 3D view's test parts
and benchmark.

    uv run python scripts/viewport-parts/export_part.py designs/cable-clip/part.py out.pkvm

Face index i is the i-th element of `part.faces()`, and edge index j the j-th element of
`part.edges()`, so other tools can refer to the same faces by number.
"""

import argparse
import importlib.util
import sys
import time
from pathlib import Path

import numpy as np
from build123d import GeomType
from nanocct.BRep import BRep_Tool
from nanocct.BRepLib import BRepLib
from nanocct.GeomAbs import GeomAbs_Shape
from nanocct.TopAbs import TopAbs_Orientation
from nanocct.TopLoc import TopLoc_Location

sys.path.insert(0, str(Path(__file__).parent))
import pkvm  # noqa: E402


def load_part(path: Path):
    spec = importlib.util.spec_from_file_location(f"design_{path.parent.name}", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.part


def transform(loc: TopLoc_Location):
    trsf = loc.Transformation()
    m = trsf.VectorialPart()
    t = trsf.TranslationPart()
    rot = np.array([[m.Value(r, c) for c in (1, 2, 3)] for r in (1, 2, 3)])
    return rot, np.array([t.X(), t.Y(), t.Z()])


def export(part, out: Path, tolerance: float, angular: float, source: str):
    t0 = time.perf_counter()
    part.mesh(tolerance, angular)
    BRepLib.EncodeRegularity_s(part.wrapped, 1e-3)  # lets Continuity() report tangent edges

    faces = list(part.faces())
    edges = list(part.edges())
    edge_index = {e: i for i, e in enumerate(edges)}

    positions, normals, indices, face_records = [], [], [], []
    tri_count = vert_count = 0
    edge_poly = {}  # edge index -> (points, faces)
    edge_faces = {i: [] for i in range(len(edges))}
    seam = set()

    for fi, face in enumerate(faces):
        loc = TopLoc_Location()
        poly = BRep_Tool.Triangulation_s(face.wrapped, loc)
        if poly is None:
            face_records.append({"index": fi, "triStart": tri_count, "triCount": 0})
            continue
        rot, trans = transform(loc)
        reverse = face.wrapped.Orientation() == TopAbs_Orientation.TopAbs_REVERSED
        nodes = np.array(poly.InternalNodes(), dtype=np.float64) @ rot.T + trans
        if not poly.HasNormals():
            poly.ComputeNormals()
        n = np.array(poly.InternalNormals(), dtype=np.float64).reshape(-1, 3) @ rot.T
        n /= np.linalg.norm(n, axis=1, keepdims=True)
        if reverse:
            n = -n
        tris = np.array(poly.InternalTriangles(), dtype=np.int64).reshape(-1, 3) - 1
        if reverse:
            tris = tris[:, [0, 2, 1]]
        positions.append(nodes)
        normals.append(n)
        indices.append(tris + vert_count)

        geom = face.geom_type
        face_records.append(
            {
                "index": fi,
                "triStart": tri_count,
                "triCount": int(len(tris)),
                "type": geom.name.lower() if isinstance(geom, GeomType) else str(geom),
                "area": round(face.area, 4),
            }
        )

        for e in face.edges():
            ei = edge_index.get(e)
            if ei is None or BRep_Tool.Degenerated_s(e.wrapped):
                continue
            edge_faces[ei].append(fi)
            if BRep_Tool.IsClosed_s(e.wrapped, face.wrapped):
                seam.add(ei)
            if ei not in edge_poly:
                pot = BRep_Tool.PolygonOnTriangulation_s(e.wrapped, poly, loc)
                if pot is not None:
                    ids = [pot.Node(k) - 1 for k in range(1, pot.NbNodes() + 1)]
                    edge_poly[ei] = nodes[ids]

        tri_count += len(tris)
        vert_count += len(nodes)

    edge_points, edge_records = [], []
    pstart = 0
    for ei, e in enumerate(edges):
        pts = edge_poly.get(ei)
        if pts is None:
            continue
        adj = sorted(set(edge_faces[ei]))
        smooth = False
        if len(adj) == 2:
            cont = BRep_Tool.Continuity_s(e.wrapped, faces[adj[0]].wrapped, faces[adj[1]].wrapped)
            smooth = cont != GeomAbs_Shape.GeomAbs_C0
        edge_records.append(
            {
                "index": ei,
                "pointStart": pstart,
                "pointCount": int(len(pts)),
                "faces": adj,
                "seam": ei in seam,
                "smooth": smooth,
            }
        )
        edge_points.append(pts)
        pstart += len(pts)

    P = np.concatenate(positions)
    pkvm.write(
        out,
        positions=P,
        normals=np.concatenate(normals),
        indices=np.concatenate(indices),
        faces=face_records,
        edge_points=np.concatenate(edge_points) if edge_points else np.zeros((0, 3)),
        edges=edge_records,
        meta={
            "source": source,
            "cad": True,
            "units": "mm",
            "tolerance": tolerance,
            "angularTolerance": angular,
            "bounds": [P.min(0).tolist(), P.max(0).tolist()],
        },
    )
    dt = time.perf_counter() - t0
    print(
        f"{out}: {len(faces)} faces, {len(edge_records)} edges, {vert_count} vertices, "
        f"{tri_count} triangles, {pstart} edge points, {dt:.2f}s"
    )


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("part_py", type=Path)
    ap.add_argument("out", type=Path)
    ap.add_argument("--tolerance", type=float, default=0.01, help="linear deflection, mm")
    ap.add_argument("--angular", type=float, default=0.2, help="angular deflection, radians")
    a = ap.parse_args()
    export(load_part(a.part_py), a.out, a.tolerance, a.angular, str(a.part_py))


if __name__ == "__main__":
    main()
