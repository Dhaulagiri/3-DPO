"""The pictures of a plate that a sliced file carries, which Bambu Connect and the printer show.

Bambu Studio draws them itself when the project it slices has none, and becomes an ordinary app
with an icon in the Dock to do it. A project that already holds them is sliced without that, so
they are drawn here, with numpy alone. They are what it would draw: the same four, from the same
sides, at the same size.
"""

import struct
import zlib
from collections.abc import Iterator
from dataclasses import dataclass

import numpy as np

SIDE = 512  # pixels, both ways
LIGHT = np.array([-0.35, 0.45, 0.82]) / np.linalg.norm([-0.35, 0.45, 0.82])  # x right, y up, z to the viewer
FROM_THE_FRONT_RIGHT = np.array([[1, 1, 0], [-1, 1, 2**0.5], [1, -1, 2**0.5]]) / np.array([[2**0.5], [2], [2]])
FROM_ABOVE = np.eye(3)
AT_ONCE = 500_000  # triangles, so that many copies of a dense object do not fill the memory
FILLED = 0.76  # how much of the picture's width or height the plate's objects take up


@dataclass
class Shape:
    """One part of an object on the plate, in mm from the plate's front left corner."""

    corners: np.ndarray  # (n, 3, 3)
    colour: str  # "#RRGGBB"
    number: int  # the `identify_id` of its object, by which the printer can skip it
    slot: int = 1


def file_names(plate: int) -> dict[str, str]:
    """What a project calls the pictures of a plate: the setting that names each, and the usual name."""
    return {
        "thumbnail_file": f"Metadata/plate_{plate}.png",
        "thumbnail_no_light_file": f"Metadata/plate_no_light_{plate}.png",
        "top_file": f"Metadata/top_{plate}.png",
        "pick_file": f"Metadata/pick_{plate}.png",
    }


def draw(shapes: list[Shape], bed: tuple[float, float]) -> dict[str, bytes]:
    """The four pictures as PNG files, by the setting that names them: the plate's objects from the
    front right, the same without shading, the whole plate from above, and that with each object in
    a colour that spells its number."""
    corners = np.concatenate([shape.corners for shape in shapes])
    owner = np.repeat(np.arange(len(shapes)), [len(shape.corners) for shape in shapes])
    colours = np.array([[int(shape.colour[i : i + 2], 16) for i in (1, 3, 5)] for shape in shapes])
    numbers = np.array([[shape.number >> shift & 255 for shift in (0, 8, 16)] for shape in shapes])
    # Bambu Studio marks the filament in the unshaded picture's transparency.
    slots = np.array([256 - shape.slot for shape in shapes])

    ends = [[seen[:, :, :2].min(axis=(0, 1)), seen[:, :, :2].max(axis=(0, 1))] for _, seen in _seen(corners, FROM_THE_FRONT_RIGHT)]
    low, high = np.min(ends, axis=(0, 1)), np.max(ends, axis=(0, 1))
    pixel = max(high - low) / (FILLED * SIDE)
    shape, light, covered = _look(corners, FROM_THE_FRONT_RIGHT, (low + high - SIDE * pixel) / 2, pixel)
    shape = owner[shape]
    pictures = {
        "thumbnail_file": _png(_shaded(colours[shape], light), covered * 255),
        "thumbnail_no_light_file": _png(colours[shape], covered * slots[shape]),
    }

    # The whole plate, so that a place in the picture is a place on the bed.
    pixel = max(bed) / SIDE
    shape, light, covered = _look(corners, FROM_ABOVE, (np.array(bed) - SIDE * pixel) / 2, pixel)
    shape = owner[shape]
    return pictures | {
        "top_file": _png(_shaded(colours[shape], light), covered * 255),
        "pick_file": _png(numbers[shape], covered * 255),
    }


def _seen(corners: np.ndarray, side: np.ndarray) -> Iterator[tuple[int, np.ndarray]]:
    """The triangles as they lie seen from a side, some at a time, with the number of the first."""
    for first in range(0, len(corners), AT_ONCE):
        yield first, corners[first : first + AT_ONCE].astype(np.float64) @ side.T


def _look(corners: np.ndarray, side: np.ndarray, low: np.ndarray, pixel: float) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """For each pixel the triangle in it, how brightly that is lit, and whether there is one."""
    triangle, light, nearest = np.zeros((SIDE, SIDE), dtype=np.int64), np.zeros((SIDE, SIDE)), np.full((SIDE, SIDE), -np.inf)
    for first, seen in _seen(corners, side):
        normals = np.cross(seen[:, 1] - seen[:, 0], seen[:, 2] - seen[:, 0])
        normals /= np.maximum(np.linalg.norm(normals, axis=1, keepdims=True), 1e-12)
        facing = np.flatnonzero(normals[:, 2] > 1e-6)
        if not len(facing):
            continue
        placed = seen[facing]
        placed[:, :, :2] = (placed[:, :, :2] - low) / pixel
        found, depth = _nearest(placed)
        found = facing[found]
        nearer = depth > nearest
        nearest[nearer], triangle[nearer] = depth[nearer], found[nearer] + first
        light[nearer] = 0.45 + 0.5 * np.clip(normals[found[nearer]] @ LIGHT, 0, 1)
    return triangle, light, np.isfinite(nearest)


def _nearest(placed: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
    """For each pixel the triangle nearest the viewer at its middle, and how near it is: -inf if there is none.
    `placed` has X and Y in pixels. A triangle is taken apart into the rows of pixels it crosses,
    and each row into its pixels, so the work is in proportion to what there is to see."""
    x, y, z = np.moveaxis(placed, 2, 0)

    def first(middle: np.ndarray) -> np.ndarray:  # the first pixel whose middle is not before this
        return np.clip(np.ceil(middle - 0.5), 0, SIDE).astype(np.int64)

    triangle, row = _spread(first(y.min(axis=1)), first(y.max(axis=1)))
    height = row + 0.5
    left, right = np.full(len(row), np.inf), np.full(len(row), -np.inf)
    for i, j in ((0, 1), (1, 2), (2, 0)):
        xi, yi, xj, yj = x[triangle, i], y[triangle, i], x[triangle, j], y[triangle, j]
        crosses = (yi <= height) != (yj <= height)
        rise = np.where(crosses, yj - yi, 1)
        at = xi + (height - yi) * (xj - xi) / rise
        left, right = np.where(crosses, np.minimum(left, at), left), np.where(crosses, np.maximum(right, at), right)
    part, column = _spread(first(left), first(right))
    triangle, row = triangle[part], row[part]

    # The triangle's plane gives the depth at the middle of the pixel.
    abx, aby, abz = (v[:, 1] - v[:, 0] for v in (x, y, z))
    acx, acy, acz = (v[:, 2] - v[:, 0] for v in (x, y, z))
    area = abx * acy - aby * acx  # not zero: only triangles that face the viewer come here
    slope_x, slope_y = (abz * acy - acz * aby) / area, (acz * abx - abz * acx) / area
    depth = z[triangle, 0] + (column + 0.5 - x[triangle, 0]) * slope_x[triangle] + (row + 0.5 - y[triangle, 0]) * slope_y[triangle]

    cell = row * SIDE + column
    best, found = np.full(SIDE * SIDE, -np.inf), np.zeros(SIDE * SIDE, dtype=np.int64)
    np.maximum.at(best, cell, depth)
    seen = depth == best[cell]
    found[cell[seen]] = triangle[seen]
    return found.reshape(SIDE, SIDE), best.reshape(SIDE, SIDE)


def _spread(start: np.ndarray, stop: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
    """Every number of each range, with the range it is from."""
    count = np.maximum(stop - start, 0)
    owner = np.repeat(np.arange(len(count)), count)
    return owner, np.arange(len(owner)) - np.repeat(np.cumsum(count) - count, count) + start[owner]


def _shaded(colour: np.ndarray, light: np.ndarray) -> np.ndarray:
    """A little is added to every colour, or the shape of a black part could not be seen."""
    return (colour * 0.9 + 25) * light[:, :, None]


def _png(colour: np.ndarray, opacity: np.ndarray) -> bytes:
    """`colour` and `opacity` from 0 to 255, bottom row first."""
    pixels = np.dstack([colour * (opacity > 0)[:, :, None], opacity]).astype(np.uint8)[::-1]
    rows = np.insert(pixels.reshape(len(pixels), -1), 0, 0, axis=1)  # each row starts with its filter: none

    def chunk(kind: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    header = struct.pack(">IIBBBBB", pixels.shape[1], pixels.shape[0], 8, 6, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(rows.tobytes())) + chunk(b"IEND", b"")
