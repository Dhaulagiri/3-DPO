"""Turning a picture, such as a logo or a drawing, into outlines that a design can extrude.

`3dpo trace` (or the app's trace tool) writes the outline beside the design's part.py as a plain
data file, and the design reads that, not the picture:

    from threedpo import outlines

    logo = outlines.load("logo.outline.json").scaled(width=WIDTH)
    with BuildPart() as model:
        with BuildSketch():
            insert(logo.faces())
        extrude(amount=THICKNESS)

The picture is only read, by Pillow, and nothing in it is run. A picture of more than MAX_PIXELS
pixels is refused before it is decoded. An SVG has outlines of its own, which `svg.py` reads as they
are, without pixels.
"""

import json
import re
from dataclasses import dataclass, field
from pathlib import Path

import numpy as np
from contourpy import FillType, contour_generator
from PIL import Image, ImageOps

FORMATS = ("PNG", "JPEG", "GIF", "BMP", "TIFF", "WEBP")
MAX_PIXELS = 50_000_000
SUFFIX = ".outline.json"
FILE_FORMAT = 1

FIRST_LOOK_PIXELS = 1500  # the long side of the picture while the outline's size is found
WORKING_MM = 0.04  # the size of a pixel the outline is traced at, once its size is known
WORKING_PIXELS = 3000  # but never more than this along the long side
LARGEST_READ = 4000  # a larger picture is made this size along its long side before it is traced
SPECK_FRACTION = 0.0005  # a piece smaller than this share of the largest is a speck
SPECK_MM2 = 0.3  # and so is one smaller than this
DRAWN_SPECK_MM2 = 0.01  # in a drawing nothing is there by accident, so only what no nozzle can print
DRAWN_SIMPLIFY = 0.005  # mm that a drawing's outline may stray from its curves to save points
TOUCHING = 0.004  # mm that parts which only touch are drawn in by
MAX_DRAWN_POINTS = 200_000


class TraceError(ValueError):
    kind = "request"  # the worker's kind: the picture or the request is at fault, not the toolkit


@dataclass
class Shape:
    """One piece of the outline in mm: its outer edge counter-clockwise, its holes clockwise."""

    outer: np.ndarray
    holes: list[np.ndarray] = field(default_factory=list)

    @property
    def area(self) -> float:
        return _area(self.outer) + sum(_area(hole) for hole in self.holes)


@dataclass
class Outline:
    """Everything traced from one picture, centred on the origin, with y up."""

    shapes: list[Shape]
    picture: str = ""

    @property
    def width(self) -> float:
        return float(self._high[0] - self._low[0])

    @property
    def height(self) -> float:
        return float(self._high[1] - self._low[1])

    @property
    def area(self) -> float:
        """In mm2: what a plate of this outline covers, holes left out."""
        return float(sum(shape.area for shape in self.shapes))

    @property
    def holes(self) -> int:
        return sum(len(shape.holes) for shape in self.shapes)

    def scaled(self, width: float | None = None, height: float | None = None) -> "Outline":
        """The same outline at another size, given by its width or its height in mm."""
        factor = _factor(self.width, self.height, width, height)
        return Outline([Shape(s.outer * factor, [h * factor for h in s.holes]) for s in self.shapes], self.picture)

    def mirrored(self) -> "Outline":
        """Left to right, as a stamp needs to be."""
        flip = np.array([-1.0, 1.0])
        return Outline([Shape((s.outer * flip)[::-1], [(h * flip)[::-1] for h in s.holes]) for s in self.shapes], self.picture)

    def faces(self) -> list:
        """One build123d face for each piece, with its holes, on the XY plane."""
        from build123d import Face, Wire

        def wire(points):
            return Wire.make_polygon([tuple(p) for p in points], close=True)

        return [Face(wire(shape.outer), [wire(hole) for hole in shape.holes]) for shape in self.shapes]

    def to_json(self) -> dict:
        def points(ring):
            return [[round(float(x), 3), round(float(y), 3)] for x, y in ring]

        return {
            "format": FILE_FORMAT, "picture": self.picture,
            "width": round(self.width, 3), "height": round(self.height, 3),
            "shapes": [{"outer": points(s.outer), "holes": [points(h) for h in s.holes]} for s in self.shapes],
        }

    @classmethod
    def from_json(cls, data: dict) -> "Outline":
        if not isinstance(data, dict) or data.get("format") != FILE_FORMAT or not isinstance(data.get("shapes"), list):
            raise TraceError("This is not an outline file that 3dpo trace wrote.")
        try:
            shapes = [Shape(_ring(s["outer"]), [_ring(h) for h in s.get("holes", [])]) for s in data["shapes"]]
        except (KeyError, TypeError, ValueError) as error:
            raise TraceError(f"The outline file is damaged: {error}") from None
        return cls(shapes, str(data.get("picture", "")))

    @property
    def _low(self) -> np.ndarray:
        return np.min([shape.outer.min(axis=0) for shape in self.shapes], axis=0)

    @property
    def _high(self) -> np.ndarray:
        return np.max([shape.outer.max(axis=0) for shape in self.shapes], axis=0)


def load(path: str | Path) -> Outline:
    """An outline file. A relative path is from the design's folder, where part.py runs."""
    return Outline.from_json(json.loads(Path(path).read_text()))


def faces(path: str | Path, width: float | None = None, height: float | None = None) -> list:
    """The faces of an outline file, at its own size or at the width or height given in mm."""
    outline = load(path)
    return (outline.scaled(width, height) if width or height else outline).faces()


# ---------------------------------------------------------------- tracing


def trace(
    picture: str | Path, width: float | None = None, height: float | None = None, *,
    threshold: float | None = None, invert: bool = False, transparency: str = "auto",
    min_area: float | None = None, smooth: float = 0.15, simplify: float | None = None,
) -> tuple[Outline, str]:
    """Traces a picture and returns the outline, `width` or `height` mm across, and a sentence on
    what was traced.

    - `threshold`: the level between dark and light, from 0 (black) to 1 (white), or for
      transparency from 0 (clear) to 1 (opaque). Found from the picture if left out.
    - The shape is what differs from the picture's background, which is the colour most of its
      border has: dark on light, light on dark, or what is opaque on a clear background.
      `invert` traces the other part instead.
    - `transparency`: "auto" uses it as the shape when the picture has some, "shape" always does
      and "ignore" puts the picture on white first.
    - `min_area` in mm2: smaller pieces and holes are dropped. `smooth` in mm evens out the
      edge, and `simplify` in mm is how far the outline may stray from it to save points.

    An SVG gives its own outlines. Its background is the colour that fills it to the edge, or white
    if none does; what is near that colour cuts what is under it. `transparency` as "shape" takes
    everything drawn, whatever its colour. `threshold` parts light from dark, and there is nothing
    to `smooth`.
    """
    if (width is None) == (height is None):
        raise TraceError("Give the outline's width or its height in mm, not both.")
    if (width if width is not None else height) <= 0:
        raise TraceError("The outline's size must be more than 0 mm.")
    if threshold is not None and not 0 < threshold < 1:
        raise TraceError("The threshold is between 0 and 1.")
    if transparency not in ("auto", "shape", "ignore"):
        raise TraceError("transparency is auto, shape or ignore.")
    from . import svg  # here, because a design that only loads an outline has no use for it

    if svg.is_svg(Path(picture)):
        return _drawn(svg.read(Path(picture), threshold, invert, transparency), Path(picture).name, width, height,
                      DRAWN_SPECK_MM2 if min_area is None else min_area, DRAWN_SIMPLIFY if simplify is None else simplify)
    min_area = SPECK_MM2 if min_area is None else min_area
    simplify = 0.03 if simplify is None else simplify
    image = read_picture(Path(picture))
    values, level, what = _shape_values(image, threshold, invert, transparency)

    # A first look, to learn how large a pixel is at the size asked for.
    first = _resized(values, FIRST_LOOK_PIXELS / max(values.shape))
    rings = _kept(_contours(first, level), 0)
    if not rings:
        raise TraceError(f"Nothing was found to trace in {Path(picture).name}: try another threshold, or invert it.")
    low, high = _bounds(rings)
    first_mm = _factor(*(high - low), width, height)

    scale = min(first_mm / WORKING_MM, WORKING_PIXELS / max(first.shape))
    working = _resized(values, scale * first.shape[0] / values.shape[0])
    mm = first_mm * first.shape[0] / working.shape[0]
    working = _blurred(working, smooth / mm)
    shapes = _shapes(_kept(_contours(working, level), min_area / mm**2), simplify / mm)
    if not shapes:
        raise TraceError(f"Everything traced in {Path(picture).name} was smaller than {min_area:g} mm2.")

    outline = _centred(shapes, Path(picture).name).scaled(width, height)
    return outline, _summary(what, outline)


def _drawn(drawing, name: str, width: float | None, height: float | None, min_area: float, simplify: float) -> tuple[Outline, str]:
    """The outline of a drawing that `svg.read` has read, at the size asked for."""
    x, y, right, bottom = drawing.region.bounds()
    mm = _factor(right - x, bottom - y, width, height)
    # Every ring is one piece's edge or one of its holes; y goes up from here on.
    pieces = [sorted((ring * [mm, -mm] for ring in part.to_polygons()), key=lambda ring: -abs(_area(ring)))
              for part in _parted(drawing.region, TOUCHING / mm).decompose()]
    rings = [ring for piece in pieces for ring in piece]
    kept = [[piece[0], *(hole for hole in piece[1:] if abs(_area(hole)) >= min_area)] for piece in pieces if abs(_area(piece[0])) >= min_area]
    shapes = _shapes(kept, simplify)
    if not shapes:
        raise TraceError(f"Everything traced in {name} was smaller than {min_area:g} mm2.")
    if sum(len(ring) for shape in shapes for ring in (shape.outer, *shape.holes)) > MAX_DRAWN_POINTS:
        raise TraceError(f"{name} is too detailed for a part at this size. Trace a PNG picture of it instead.")
    outline = _centred(shapes, name).scaled(width, height)
    notes = ["These are the drawing's own outlines.", *drawing.notes]
    if dropped := len(rings) - sum(1 + len(shape.holes) for shape in shapes):
        notes.append(f"{dropped} piece{'s' if dropped != 1 else ''} or hole{'s' if dropped != 1 else ''} smaller than {min_area:g} mm2 "
                     f"{'were' if dropped != 1 else 'was'} left out.")
    return outline, " ".join([_summary(drawing.what, outline), *notes])


def _parted(region, gap: float):
    """The region with parts that meet only in a point, like the tips of a star with a hollow
    middle, drawn in by `gap`, so that they are apart: no solid can hold together there."""
    from manifold3d import JoinType

    drawn_in, let_out = (region.offset(by, JoinType.Miter, 10) for by in (-gap, gap))
    return region if drawn_in.num_contour() == region.num_contour() == let_out.num_contour() or drawn_in.is_empty() else drawn_in


def _centred(shapes: list[Shape], name: str) -> Outline:
    outline = Outline(shapes, name)
    centre = (outline._low + outline._high) / 2
    return Outline([Shape(s.outer - centre, [h - centre for h in s.holes]) for s in shapes], name)


def _summary(what: str, outline: Outline) -> str:
    pieces = f"{len(outline.shapes)} piece{'s' if len(outline.shapes) != 1 else ''}"
    holes = f"{outline.holes} hole{'s' if outline.holes != 1 else ''}"
    return (f"Traced {what} of {outline.picture}: {pieces} with {holes}, "
            f"{outline.width:.2f} x {outline.height:.2f} mm, covering {outline.area:.1f} mm2.")


def read_picture(path: Path) -> Image.Image:
    """The picture's first frame, upright, decoded only if it is of a sensible size."""
    try:
        with Image.open(path, formats=FORMATS) as image:
            if image.width * image.height > MAX_PIXELS:
                raise TraceError(f"{path.name} has {image.width} x {image.height} pixels, more than the {MAX_PIXELS:,} that can be traced.")
            image.load()
            upright = ImageOps.exif_transpose(image)
    except TraceError:
        raise
    except FileNotFoundError:
        raise TraceError(f"There is no picture at {path}.") from None
    except (OSError, ValueError, SyntaxError, Image.DecompressionBombError):
        names = ", ".join(FORMATS)
        raise TraceError(f"{path.name} could not be read as a picture. It can be in {names} or SVG.") from None
    return upright


def save(outline: Outline, folder: Path, name: str) -> Path:
    """Writes the outline into the design's folder as `<name>.outline.json`. A file of that name
    that says something else is left alone, and the outline gets a name of its own: an earlier
    version of the design may read the one that is there."""
    stem = re.sub(r"[^a-z0-9]+", "-", name.lower()).strip("-")[:40] or "outline"
    text = json.dumps(outline.to_json(), separators=(",", ":")) + "\n"
    number = 1
    while True:
        file = folder / f"{stem if number == 1 else f'{stem}-{number}'}{SUFFIX}"
        if not file.exists() or file.read_text() == text:
            file.write_text(text)
            return file
        number += 1


# ---------------------------------------------------------------- inside


def _shape_values(image: Image.Image, threshold: float | None, invert: bool, transparency: str):
    """Each pixel's value, high where the shape is, the level that divides it, and what that is."""
    image = image.convert("RGBA")
    if max(image.size) > LARGEST_READ:
        factor = LARGEST_READ / max(image.size)
        image = image.resize((max(1, round(image.width * factor)), max(1, round(image.height * factor))), Image.Resampling.BOX)
    rgba = np.asarray(image, dtype=np.float32) / 255
    alpha = rgba[..., 3]
    if transparency == "shape" or (transparency == "auto" and (alpha < 0.5).mean() > 0.01):
        values, level = alpha, 0.5 if threshold is None else threshold
        shape_is_high, what = True, "the opaque parts"
    else:
        grey = rgba[..., :3] @ np.array([0.299, 0.587, 0.114], dtype=np.float32)
        values = 1 - (grey * alpha + (1 - alpha))  # darkness, on white
        level = _otsu(values) if threshold is None else 1 - threshold
        shape_is_high, what = _border_is_low(values, level), "the dark parts"
        if not shape_is_high:
            what = "the light parts"
    if invert:
        shape_is_high = not shape_is_high
        what = {"the dark parts": "the light parts", "the light parts": "the dark parts"}.get(what, "the clear parts")
    if not shape_is_high:
        values, level = 1 - values, 1 - level
    return values, level, what


def _border_is_low(values: np.ndarray, level: float) -> bool:
    border = np.concatenate([values[0], values[-1], values[:, 0], values[:, -1]])
    return (border >= level).mean() <= 0.5


def _otsu(values: np.ndarray) -> float:
    """The level that best parts dark from light, halfway between the two."""
    counts, edges = np.histogram(values, bins=256, range=(0, 1))
    centres = (edges[:-1] + edges[1:]) / 2
    weight = np.cumsum(counts)
    total = weight[-1]
    mean = np.cumsum(counts * centres)
    with np.errstate(divide="ignore", invalid="ignore"):
        between = (mean[-1] * weight / total - mean) ** 2 / (weight * (total - weight))
    between[~np.isfinite(between)] = 0
    if not between.any():
        return 0.5
    split = int(np.argmax(between))
    # Halfway between the means of the two, so that an edge that is blurred stays where it was.
    return float((mean[split] / weight[split] + (mean[-1] - mean[split]) / (total - weight[split])) / 2)


def _resized(values: np.ndarray, scale: float) -> np.ndarray:
    if abs(scale - 1) < 1e-3:
        return values
    rows, columns = values.shape
    size = (max(2, round(columns * scale)), max(2, round(rows * scale)))
    method = Image.Resampling.BOX if scale < 1 else Image.Resampling.BICUBIC
    return np.clip(np.asarray(Image.fromarray(values.astype(np.float32), mode="F").resize(size, method)), 0, 1)


def _blurred(values: np.ndarray, sigma: float) -> np.ndarray:
    if sigma < 0.5:
        return values
    reach = int(3 * sigma)
    kernel = np.exp(-0.5 * (np.arange(-reach, reach + 1) / sigma) ** 2)
    kernel /= kernel.sum()
    for axis in (0, 1):
        padded = np.pad(values, [(reach, reach) if a == axis else (0, 0) for a in (0, 1)], mode="edge")
        length = values.shape[axis]
        values = sum(w * np.take(padded, range(i, i + length), axis=axis) for i, w in enumerate(kernel))
    return values


def _contours(values: np.ndarray, level: float) -> list[list[np.ndarray]]:
    """Each piece where the values reach the level, as rings in pixels with y up: outer edge first."""
    padded = np.pad(values, 1, constant_values=min(0.0, level - 1))
    generator = contour_generator(z=padded, fill_type=FillType.OuterOffset)
    points, offsets = generator.filled(level, max(float(padded.max()), level) + 1)
    pieces = []
    for at, ends in zip(points, offsets):
        rings = [at[a:b] * [1, -1] for a, b in zip(ends[:-1], ends[1:])]
        pieces.append([ring[:-1] if np.allclose(ring[0], ring[-1]) else ring for ring in rings])
    return pieces


def _kept(pieces: list[list[np.ndarray]], smallest: float) -> list[list[np.ndarray]]:
    """Without specks and pinholes: anything under `smallest` square pixels, or a tiny share of the largest."""
    if not pieces:
        return []
    largest = max(abs(_area(rings[0])) for rings in pieces)
    least = max(smallest, SPECK_FRACTION * largest)
    return [[rings[0]] + [h for h in rings[1:] if abs(_area(h)) >= least] for rings in pieces if abs(_area(rings[0])) >= least]


def _shapes(pieces: list[list[np.ndarray]], tolerance: float) -> list[Shape]:
    shapes = []
    for rings in pieces:
        outer, *holes = [_simplified(ring, tolerance) for ring in rings]
        if len(outer) < 3:
            continue
        holes = [_turned(h, clockwise=True) for h in holes if len(h) >= 3 and abs(_area(h)) > 0]
        shapes.append(Shape(_turned(outer, clockwise=False), holes))
    return shapes


def _bounds(pieces: list[list[np.ndarray]]) -> tuple[np.ndarray, np.ndarray]:
    outers = np.concatenate([rings[0] for rings in pieces])
    return outers.min(axis=0), outers.max(axis=0)


def _factor(width_now: float, height_now: float, width: float | None, height: float | None) -> float:
    if width is not None:
        if width_now <= 0:
            raise TraceError("The outline has no width.")
        return width / width_now
    if height is not None:
        if height_now <= 0:
            raise TraceError("The outline has no height.")
        return height / height_now
    return 1.0


def _area(ring: np.ndarray) -> float:
    """Signed: positive counter-clockwise."""
    x, y = ring[:, 0], ring[:, 1]
    return float(np.dot(x, np.roll(y, -1)) - np.dot(np.roll(x, -1), y)) / 2


def _turned(ring: np.ndarray, clockwise: bool) -> np.ndarray:
    return ring[::-1] if (_area(ring) < 0) != clockwise else ring


def _simplified(ring: np.ndarray, tolerance: float) -> np.ndarray:
    """The ring with fewer points, none of the dropped ones further than `tolerance` from it."""
    if len(ring) < 4 or tolerance <= 0:
        return ring
    far = int(np.argmax(np.linalg.norm(ring - ring[0], axis=1)))
    closed = np.vstack([ring, ring[:1]])
    keep = np.zeros(len(closed), dtype=bool)
    keep[[0, far, len(closed) - 1]] = True
    stack = [(0, far), (far, len(closed) - 1)]
    while stack:
        start, end = stack.pop()
        if end - start < 2:
            continue
        a, b = closed[start], closed[end]
        between = closed[start + 1 : end]
        line = b - a
        length = np.linalg.norm(line)
        if length == 0:
            distances = np.linalg.norm(between - a, axis=1)
        else:
            distances = np.abs(line[0] * (between[:, 1] - a[1]) - line[1] * (between[:, 0] - a[0])) / length
        index = int(np.argmax(distances))
        if distances[index] > tolerance:
            middle = start + 1 + index
            keep[middle] = True
            stack += [(start, middle), (middle, end)]
    return closed[keep][:-1]


def _ring(points) -> np.ndarray:
    ring = np.asarray(points, dtype=float)
    if ring.ndim != 2 or ring.shape[1] != 2 or len(ring) < 3 or not np.isfinite(ring).all():
        raise ValueError("a ring is three or more points of x and y")
    return ring
