"""Make a design out of a model file: combine its parts into one closed solid and write the code
that loads it."""

from collections import defaultdict, deque
from pathlib import Path

import manifold3d as m3d
import numpy as np

from .meshdoc import Manifold, bounds, manifold, size, tidy
from .modelfile import ModelFileError, Part, copy_3mf, read_model, weld

# A repair that changes the volume by more than this has done something other than close a small
# gap. The spike saw a repair tool report success after deleting 99.8% of a model.
REPAIR_LIMIT_PCT = 1.0
REPAIR_WELD_DECIMALS = 4  # corners this close, in mm, are taken to be the same corner

IMPORTED_PART = '''"""{name}: an imported mesh. It is made of triangles and has no CAD faces."""

from pathlib import Path

from build123d import *

from threedpo import meshdoc

# --- parameters (mm) ---

# What the finished part must measure. As imported: the mesh's own size, and its volume within 1%.
EXPECT = {{
    "size": {size},
    "volume": {volume},{solids}
}}

# --- model: {mesh} is centred in X and Y, with its lowest point at z = 0 ---
# Combine it with new geometry using + and -, after turning a build123d shape into a mesh with
# meshdoc.solid(shape). Do not turn this mesh into a build123d shape: that takes minutes.
part = meshdoc.load_mesh(Path(__file__).with_name("{mesh}"))
'''


def mesh_name(plate: int | None) -> str:
    """Each plate of a project is kept under a name of its own, so that changing plates leaves
    what earlier iterations load as it was."""
    return "source.stl" if plate in (None, 1) else f"source-plate-{plate}.stl"


def import_mesh(source: Path, workdir: Path, name: str, plate: int | None = None) -> dict:
    """Nothing is written unless the file gives a closed solid. Of a project with several plates,
    only the objects on one are imported: the first, unless `plate` says."""
    if not name.strip() or name != Path(name).name or name in (".", ".."):
        raise ModelFileError(f"'{name}' cannot be used as a design's name.")
    model = read_model(source, plate)
    combined, repair, removed = combine(model.objects)
    low, high = bounds(combined)
    combined = combined.translate((-(low[0] + high[0]) / 2, -(low[1] + high[1]) / 2, -low[2]))

    soup = triangles(combined)
    try:
        saved = manifold(*weld(soup))  # what loading the file will give
    except m3d.ManifoldError:
        saved = None
    if saved is None or not _close(saved.volume(), combined.volume()):
        raise ModelFileError("The combined mesh cannot be saved as one closed solid.")

    folder = workdir / "designs" / name
    folder.mkdir(parents=True, exist_ok=True)
    kept = folder / "source" / "model.3mf"
    if model.project and source.resolve() != kept.resolve():
        copy_3mf(source, kept)
    write_stl(folder / mesh_name(model.plate), soup)
    (folder / "part.py").write_text(_part_code(name, saved, mesh_name(model.plate)))
    return {
        "triangles": saved.num_tri(),
        "size": [tidy(v) for v in size(saved)],
        "volume_mm3": round(saved.volume(), 1),
        "bodies": len(saved.decompose()),
        "repair": repair,
        "negative_parts_removed_mm3": round(removed, 1),
        "attribution": model.attribution,
        "description": model.description,
        "project": model.project,
        "plate": model.plate,
    }


def _part_code(name: str, part: Manifold, mesh: str) -> str:
    bodies, volume = len(part.decompose()), part.volume()
    return IMPORTED_PART.format(
        name="".join(c if c.isalnum() or c in " -_." else "_" for c in name),  # it goes inside a docstring
        size=tuple(tidy(v) for v in size(part)),
        volume=(tidy(0.99 * volume), tidy(1.01 * volume)),
        solids=f'\n    "solids": {bodies},' if bodies != 1 else "",
        mesh=mesh,
    )


def combine(objects: list[list[Part]]) -> tuple[Manifold, dict | None, float]:
    """One solid from every object's normal parts less its negative parts, with the repair that
    changed the volume most, if any was needed, and the volume that the negative parts removed."""
    solids, repairs, removed = [], [], 0.0
    for parts in objects:
        by_role = {"normal_part": [], "negative_part": []}
        for part in parts:
            if part.subtype in by_role:  # the rest are regions with print settings, not shapes
                solid, repair = closed_solid(part.vertices, part.faces)
                by_role[part.subtype].append(solid)
                repairs += [repair] if repair else []
        if by_role["normal_part"]:
            whole = Manifold.batch_boolean(by_role["normal_part"], m3d.OpType.Add)
            cut = whole - Manifold.batch_boolean(by_role["negative_part"], m3d.OpType.Add) if by_role["negative_part"] else whole
            removed += whole.volume() - cut.volume()
            solids.append(cut)
    combined = Manifold.batch_boolean(solids, m3d.OpType.Add) if solids else Manifold()
    if combined.is_empty():
        raise ModelFileError("The file has no solid parts.")
    return combined, max(repairs, key=lambda r: abs(r["volume_change_pct"]), default=None), removed


# ---------------------------------------------------------------- closing a mesh


def closed_solid(vertices: np.ndarray, faces: np.ndarray) -> tuple[Manifold, dict | None]:
    """The triangles as a solid, and what repairing them did if they did not close up as they were."""
    try:
        return _right_way_out(*weld(vertices[faces])), None
    except m3d.ManifoldError:
        pass
    vertices, faces = weld(np.round(vertices[faces], REPAIR_WELD_DECIMALS))
    faces = _wind_alike(_distinct(faces))
    # Joining corners and turning faces the same way moves no surface, so this is the volume the
    # file describes, as far as an open mesh has one.
    before = _volume(vertices, faces)
    change = -100.0
    try:
        solid = _right_way_out(*_fill_holes(vertices, _without_crowded_edges(faces)))
        if before:
            change = 100 * (solid.volume() / abs(before) - 1)
    except (m3d.ManifoldError, ValueError):
        raise ModelFileError("The mesh is not a closed solid and could not be repaired. Nothing was imported.") from None
    if not abs(change) <= REPAIR_LIMIT_PCT:
        raise ModelFileError(
            f"The mesh is not a closed solid, and closing it would change its volume by {change:+.1f}%, "
            f"more than the {REPAIR_LIMIT_PCT:g}% that a repair is trusted with. Nothing was imported."
        )
    return solid, {"volume_change_pct": round(change, 3), "accepted": True}


def _right_way_out(vertices, faces) -> Manifold:
    solid = manifold(vertices, faces)
    if solid.is_empty():
        raise ValueError("no volume")
    return solid if solid.volume() > 0 else manifold(vertices, faces[:, ::-1])


def _volume(vertices, faces) -> float:
    corners = vertices[faces] - (vertices.min(axis=0) + vertices.max(axis=0)) / 2
    return float(np.einsum("ij,ij->", corners[:, 0], np.cross(corners[:, 1], corners[:, 2])) / 6)


def _distinct(faces: np.ndarray) -> np.ndarray:
    """Without triangles that have collapsed to a line, or that are there twice."""
    faces = faces[(faces[:, 0] != faces[:, 1]) & (faces[:, 1] != faces[:, 2]) & (faces[:, 2] != faces[:, 0])]
    _, first = np.unique(np.sort(faces, axis=1), axis=0, return_index=True)
    return faces[np.sort(first)]


def _edges(faces: np.ndarray) -> np.ndarray:
    """Three directed edges for each face: rows i, i + n and i + 2n belong to face i."""
    return np.concatenate([faces[:, [0, 1]], faces[:, [1, 2]], faces[:, [2, 0]]])


def _edge_groups(faces: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
    """Which undirected edge each directed one lies on, and how many faces share that edge."""
    _, group, count = np.unique(np.sort(_edges(faces), axis=1), axis=0, return_inverse=True, return_counts=True)
    return group.reshape(-1), count


def _wind_alike(faces: np.ndarray) -> np.ndarray:
    """Turn faces so that neighbours agree on which side is out. The majority in each connected
    piece wins, so a hollow inside keeps facing inwards."""
    edges, (group, count) = _edges(faces), _edge_groups(faces)
    order = np.argsort(group, kind="stable")
    pairs = order[np.isin(group[order], np.flatnonzero(count == 2))].reshape(-1, 2)
    neighbours = defaultdict(list)
    for a, b in pairs:
        agree = edges[a][0] == edges[b][1]
        neighbours[a % len(faces)].append((b % len(faces), agree))
        neighbours[b % len(faces)].append((a % len(faces), agree))
    turned = np.full(len(faces), -1)
    for start in range(len(faces)):
        if turned[start] >= 0:
            continue
        turned[start], piece, queue = 0, [start], deque([start])
        while queue:
            here = queue.popleft()
            for there, agree in neighbours[here]:
                if turned[there] < 0:
                    turned[there] = turned[here] if agree else 1 - turned[here]
                    piece.append(there)
                    queue.append(there)
        if 2 * turned[piece].sum() > len(piece):
            turned[piece] = 1 - turned[piece]
    return np.where(turned[:, None] == 1, faces[:, ::-1], faces)


def _without_crowded_edges(faces: np.ndarray) -> np.ndarray:
    """Drop the faces on any edge that more than two share. The holes they leave are then filled."""
    group, count = _edge_groups(faces)
    return faces[~(count[group] > 2).reshape(3, -1).any(axis=0)]


def _fill_holes(vertices: np.ndarray, faces: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
    """Close every loop of open edges with a fan of triangles around its middle."""
    present = {tuple(edge) for edge in _edges(faces).tolist()}
    onward = defaultdict(list)
    for a, b in present:
        if (b, a) not in present:
            onward[b].append(a)
    points, extra = [vertices], []
    middle = len(vertices)
    for start in list(onward):
        while onward[start]:
            loop, here = [start], onward[start].pop()
            while here != start:
                if not onward[here]:
                    raise ValueError("open edges that do not form a loop")
                loop.append(here)
                here = onward[here].pop()
            points.append(vertices[loop].mean(axis=0, keepdims=True))
            extra += [(a, b, middle) for a, b in zip(loop, loop[1:] + loop[:1])]
            middle += 1
    return np.concatenate(points), np.concatenate([faces, np.array(extra, dtype=faces.dtype).reshape(-1, 3)])


# ---------------------------------------------------------------- writing


def triangles(solid: Manifold) -> np.ndarray:
    mesh = solid.to_mesh()
    return np.asarray(mesh.vert_properties)[:, :3][np.asarray(mesh.tri_verts)]


def write_stl(path: Path, soup: np.ndarray) -> None:
    record = np.zeros(len(soup), dtype=[("normal", "<f4", 3), ("corners", "<f4", (3, 3)), ("extra", "<u2")])
    normals = np.cross(soup[:, 1] - soup[:, 0], soup[:, 2] - soup[:, 0]).astype(np.float64)
    record["normal"] = normals / np.maximum(np.linalg.norm(normals, axis=1, keepdims=True), 1e-12)
    record["corners"] = soup
    path.write_bytes(b"3-DPO imported mesh".ljust(80) + np.uint32(len(soup)).tobytes() + record.tobytes())


def _close(a: float, b: float) -> bool:
    return abs(a - b) <= 1e-3 * max(abs(a), abs(b))
