"""Write and read .pkvm files: a tessellated part with triangles grouped by CAD face.

The format is described in ../README.md. Only the standard library and numpy are used,
so mesh_to_pkvm.py can import this module under `python -I`.
"""

import json
import struct

import numpy as np

MAGIC = b"PKVM"
VERSION = 1


def write(path, *, positions, normals, indices, faces, edge_points, edges, meta):
    """positions/normals: (V,3) float, indices: (T,3) int, edge_points: (P,3) float.

    faces: list of dicts with at least triStart and triCount, in face-index order;
    the triangles of face i are indices[triStart:triStart+triCount].
    edges: list of dicts with at least pointStart and pointCount into edge_points.
    """
    blobs = [
        ("positions", np.ascontiguousarray(positions, dtype="<f4")),
        ("normals", np.ascontiguousarray(normals, dtype="<f4")),
        ("indices", np.ascontiguousarray(indices, dtype="<u4")),
        ("edgePoints", np.ascontiguousarray(edge_points, dtype="<f4").reshape(-1, 3)),
    ]
    offset = 0
    buffers = {}
    for name, arr in blobs:
        buffers[name] = {"offset": offset, "byteLength": arr.nbytes}
        offset += arr.nbytes
    header = dict(meta)
    header.update(
        vertexCount=int(len(positions)),
        triangleCount=int(len(indices)),
        edgePointCount=int(len(edge_points)),
        buffers=buffers,
        faces=faces,
        edges=edges,
    )
    raw = json.dumps(header, separators=(",", ":")).encode()
    raw += b" " * (-len(raw) % 4)
    with open(path, "wb") as f:
        f.write(MAGIC + struct.pack("<II", VERSION, len(raw)))
        f.write(raw)
        for _, arr in blobs:
            f.write(arr.tobytes())


def read(path):
    with open(path, "rb") as f:
        data = f.read()
    assert data[:4] == MAGIC, "not a pkvm file"
    version, hlen = struct.unpack_from("<II", data, 4)
    assert version == VERSION
    header = json.loads(data[12 : 12 + hlen])
    base = 12 + hlen
    shapes = {"positions": ("<f4", 3), "normals": ("<f4", 3), "indices": ("<u4", 3), "edgePoints": ("<f4", 3)}
    arrays = {}
    for name, (dt, k) in shapes.items():
        b = header["buffers"][name]
        arrays[name] = np.frombuffer(data, dtype=dt, count=b["byteLength"] // 4, offset=base + b["offset"]).reshape(-1, k)
    return header, arrays
