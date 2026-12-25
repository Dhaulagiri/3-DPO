"""Write and read .pkvm files: a tessellated part with its triangles grouped by face.

The layout is in docs/worker-protocol.md under "The viewport mesh". Only the standard library
and numpy are used here, so code that handles downloaded files can import this module.
"""

import json
import struct

import numpy as np

MAGIC = b"PKVM"
VERSION = 1
BLOBS = {"positions": "<f4", "normals": "<f4", "indices": "<u4", "edgePoints": "<f4"}


def write(path, *, positions, normals, indices, faces, edge_points, edges, meta) -> None:
    """positions and normals: (V, 3) floats; indices: (T, 3) ints; edge_points: (P, 3) floats.

    faces: one dict per face in face-index order, with at least triStart and triCount; the
    triangles of face i are indices[triStart : triStart + triCount].
    edges: dicts with at least pointStart and pointCount into edge_points.
    """
    arrays = {"positions": positions, "normals": normals, "indices": indices, "edgePoints": edge_points}
    blobs = {name: np.ascontiguousarray(arrays[name], dtype=kind).reshape(-1, 3) for name, kind in BLOBS.items()}
    buffers, offset = {}, 0
    for name, blob in blobs.items():
        buffers[name] = {"offset": offset, "byteLength": blob.nbytes}
        offset += blob.nbytes
    header = dict(meta) | {
        "vertexCount": len(blobs["positions"]),
        "triangleCount": len(blobs["indices"]),
        "edgePointCount": len(blobs["edgePoints"]),
        "buffers": buffers,
        "faces": faces,
        "edges": edges,
    }
    raw = json.dumps(header, separators=(",", ":")).encode()
    raw += b" " * (-len(raw) % 4)
    with open(path, "wb") as stream:
        stream.write(MAGIC + struct.pack("<II", VERSION, len(raw)))
        stream.write(raw)
        for blob in blobs.values():
            stream.write(blob.tobytes())


def read(path) -> tuple[dict, dict[str, np.ndarray]]:
    """Return the header and the four arrays by name."""
    with open(path, "rb") as stream:
        data = stream.read()
    if data[:4] != MAGIC:
        raise ValueError(f"{path} is not a pkvm file.")
    version, header_length = struct.unpack_from("<II", data, 4)
    if version != VERSION:
        raise ValueError(f"{path} is pkvm version {version}; this code reads version {VERSION}.")
    header = json.loads(data[12 : 12 + header_length])
    base = 12 + header_length
    arrays = {}
    for name, kind in BLOBS.items():
        buffer = header["buffers"][name]
        arrays[name] = np.frombuffer(data, dtype=kind, count=buffer["byteLength"] // 4, offset=base + buffer["offset"]).reshape(-1, 3)
    return header, arrays
