"""Reading the shapes of an SVG drawing, for `outlines.trace`.

The drawing is painted the way a browser would, but with regions instead of pixels: each shape
goes over what is under it, and what shows at the end, by colour, is what there is to trace.
What stands out from the ground is the shape, so a white letter on a dark tile is cut out of it.

The outlines are exact or there are none. Whatever has no exact edge here, such as text, a
picture or a mask, is refused with what to do about it; nothing is left out without a word.

The file is untrusted. It is parsed by expat, which opens nothing else; no script or style from
elsewhere is followed; and its size, its nesting and what its `use` elements multiply to are
bounded. The libraries that read SVG for build123d are not used, because they skip what they do
not know and follow `use` without a bound.
"""

import colorsys
import math
import re
import time
from collections.abc import Iterable
from dataclasses import dataclass, field
from pathlib import Path as FilePath
from xml.parsers import expat

import numpy as np
from manifold3d import CrossSection, OpType
from PIL import ImageColor

from . import svg_paths as paths
from .outlines import TraceError

MAX_BYTES = 10_000_000
MAX_ELEMENTS = 50_000  # in the file, and again once every `use` is followed
MAX_DEPTH = 100
MAX_POINTS = 2_000_000
MAX_CROSSINGS = 3_000_000  # lines of one shape that may cross: a scribble's grow with its square
MAX_SECONDS = 60  # for putting the shapes over each other, which for most logos takes 0.01
MAX_RULES_TRIED = 5_000_000  # style rules times elements
MAX_ENTITY = 200  # characters; Illustrator writes namespaces as entities

ALIKE = 0.2  # colours this near each other, in each of red, green and blue, are one
FAINT = 0.02  # less opaque than this does not show
NAMESPACE = "http://www.w3.org/2000/svg"
WHITE = (1.0, 1.0, 1.0)

Colour = tuple[float, float, float, float]  # red, green, blue and opacity, 0 to 1
Paint = tuple[Colour, ...]  # one colour, or each one a gradient goes through

INHERITED = {
    "fill": "black", "fill-opacity": "1", "fill-rule": "nonzero", "stroke": "none", "stroke-opacity": "1",
    "stroke-width": "1", "stroke-linecap": "butt", "stroke-linejoin": "miter", "stroke-miterlimit": "4",
    "stroke-dasharray": "none", "stroke-dashoffset": "0", "color": "black", "visibility": "visible",
    "clip-rule": "nonzero", "paint-order": "normal", "marker": "none", "marker-start": "none", "marker-mid": "none",
    "marker-end": "none",
}
OWN = {
    "opacity": "1", "display": "inline", "clip-path": "none", "mask": "none", "filter": "none", "overflow": "hidden",
    "mix-blend-mode": "normal", "vector-effect": "none", "stop-color": "black", "stop-opacity": "1",
}
# What CSS can also set but only an attribute sets here.
ONLY_IN_CSS = {"transform", "translate", "rotate", "scale", "d", "r", "cx", "cy", "rx", "ry", "x", "y", "mask-image", "clip"}
READ_IN_CSS = INHERITED.keys() | OWN.keys() | ONLY_IN_CSS

SHAPES = {"path", "rect", "circle", "ellipse", "line", "polyline", "polygon"}
NOT_DRAWN = {
    "defs", "title", "desc", "metadata", "style", "script", "linearGradient", "radialGradient", "stop", "clipPath", "mask",
    "filter", "pattern", "marker", "symbol", "view", "font", "font-face", "cursor", "color-profile",
    "animate", "animateTransform", "animateMotion", "animateColor", "set", "solidColor", "solidcolor", "mpath",
}
TEXT = "text that is not turned into outlines"
FADES = "a gradient that fades into the background"
UNREADABLE = {
    "text": TEXT, "flowRoot": TEXT, "image": "a picture embedded in it", "foreignObject": "a web page embedded in it",
}
UNITS = {"": 1, "px": 1, "pt": 4 / 3, "pc": 16, "in": 96, "cm": 96 / 2.54, "mm": 96 / 25.4, "q": 96 / 101.6, "em": 16, "rem": 16, "ex": 8}


@dataclass
class Drawing:
    """What there is to trace, with y down as the drawing has it."""

    region: CrossSection
    what: str
    notes: list[str]


@dataclass(eq=False)
class Node:
    tag: str
    attributes: dict[str, str]
    parent: "Node | None"
    children: list["Node"] = field(default_factory=list)
    text: str = ""


@dataclass
class View:
    """The width and height that percentages are of."""

    width: float
    height: float

    @property
    def diagonal(self) -> float:
        return math.hypot(self.width, self.height) / math.sqrt(2)


def is_svg(path: FilePath) -> bool:
    """By what is in it, so that a drawing with another ending is not taken for a damaged picture."""
    if path.suffix.lower() == ".svg":
        return True
    try:
        with path.open("rb") as file:
            start = file.read(4096)
    except OSError:
        return False
    return start.lstrip(b"\xef\xbb\xbf \t\r\n").startswith(b"<") and b"<svg" in start


def read(path: FilePath, threshold: float | None, invert: bool, transparency: str) -> Drawing:
    try:
        if path.stat().st_size > MAX_BYTES:
            raise TraceError(f"{path.name} is larger than the {MAX_BYTES // 1_000_000} MB that can be read as a drawing.")
        data = path.read_bytes()
    except FileNotFoundError:
        raise TraceError(f"There is no picture at {path}.") from None
    except OSError as error:
        raise TraceError(f"{path.name} could not be read: {error.strerror}.") from None
    root = _parse(data, path.name)
    painter = Painter(root)
    canvas = painter.paint()
    found = None if painter.problems else _shape(canvas, painter, threshold, invert, transparency)
    if painter.problems:
        remedy = "Trace a PNG picture of it instead, or save it again with everything turned into plain filled paths."
        if TEXT in painter.problems:
            remedy = ("Turn the text into outlines in the program it was drawn in (Path > Object to Path in Inkscape, "
                      "Type > Create Outlines in Illustrator) and save it again, or trace a PNG picture of it instead.")
        elif painter.problems == [FADES]:
            remedy = ('Trace it with transparency "shape" to take everything drawn, or with a threshold (0 black to 1 white) '
                      "that the whole gradient is on one side of, or trace a PNG picture of it instead.")
        raise TraceError(f"{path.name} has {' and '.join(painter.problems)}, which has no outline that can be read exactly. {remedy}")
    if found is None or found.region.is_empty():
        raise TraceError(f"Nothing was found to trace in {path.name}: it draws nothing that shows.")
    return found


# ---------------------------------------------------------------- the file


def _parse(data: bytes, name: str) -> Node:
    parser = expat.ParserCreate(namespace_separator=" ")
    parser.buffer_text = True
    top = Node("", {}, None)
    state = {"at": top, "depth": 0, "count": 0, "length": 0}

    def grow(length: int):
        state["length"] += length
        if state["length"] > 2 * MAX_BYTES:
            raise TraceError(f"{name} expands to more than can be read as a drawing.")

    def start(tag: str, attributes: dict[str, str]):
        state["depth"] += 1
        state["count"] += 1
        if state["depth"] > MAX_DEPTH:
            raise TraceError(f"{name} has more than {MAX_DEPTH} levels of groups inside each other, which is too many to trace.")
        if state["count"] > MAX_ELEMENTS:
            raise _too_many(name)
        grow(sum(len(value) for value in attributes.values()))
        space, _, local = tag.rpartition(" ")
        # Something of another program's, such as an editor's own notes, is not part of the picture.
        named = {"href": value for key, value in attributes.items() if key.endswith("xlink href")}
        named |= {key: value for key, value in attributes.items() if " " not in key}
        node = Node(local if space in (NAMESPACE, "") else "", named, state["at"])
        state["at"].children.append(node)
        state["at"] = node

    def end(_):
        state["depth"] -= 1
        state["at"] = state["at"].parent

    def characters(text: str):
        grow(len(text))
        state["at"].text += text

    known = {"lt", "gt", "amp", "quot", "apos"}

    def entity(entity_name, is_parameter, value, _base, system, public, _notation):
        if is_parameter or system or public or value is None or "&" in value or "%" in value or len(value) > MAX_ENTITY:
            raise TraceError(f"{name} refers to other files or defines text that expands, which is not read. Save it again as a plain SVG.")
        known.add(entity_name)

    parser.StartElementHandler, parser.EndElementHandler = start, end
    parser.CharacterDataHandler, parser.EntityDeclHandler = characters, entity
    try:
        parser.Parse(data, True)
    except (expat.ExpatError, ValueError, LookupError) as error:
        if isinstance(error, TraceError):
            raise
        raise TraceError(f"{name} could not be read as an SVG drawing: {error}.") from None
    # Where the file names a DTD, which is not fetched, expat leaves out an entity it does not know
    # without a word. Zero bytes are UTF-16's.
    if {found.decode() for found in re.findall(rb"&([A-Za-z_][\w.-]*);", data.replace(b"\0", b""))} - known:
        raise TraceError(f"{name} refers to something defined in another file, which is not read. Save it again as a plain SVG.")
    root = top.children[0]
    if root.tag != "svg":
        raise TraceError(f"{name} is not an SVG drawing.")
    return root


def _too_many(what: str = "The drawing") -> TraceError:
    return TraceError(f"{what} has more than {MAX_ELEMENTS:,} shapes and groups, which is too many to trace. Trace a PNG picture of it instead.")


def _too_detailed() -> TraceError:
    return TraceError("The drawing is too detailed to trace shape by shape. Trace a PNG picture of it instead.")


# ---------------------------------------------------------------- styles


@dataclass
class Rule:
    selector: list[tuple[str, set[str], set[str]]]  # element, classes and ids, from the outside in
    declarations: dict[str, tuple[str, bool]]

    @property
    def weight(self) -> tuple[int, int, int]:
        return (sum(len(ids) for _, _, ids in self.selector), sum(len(classes) for _, classes, _ in self.selector),
                sum(bool(tag) for tag, _, _ in self.selector))

    def matches(self, node: Node | None) -> bool:
        def fits(node: Node, part) -> bool:
            tag, classes, ids = part
            return ((not tag or tag == node.tag) and classes <= set(node.attributes.get("class", "").split())
                    and ids <= {node.attributes.get("id")})

        if not fits(node, self.selector[-1]):
            return False
        left = self.selector[:-1]
        while left:
            node = node.parent
            if node is None:
                return False
            if fits(node, left[-1]):
                left = left[:-1]
        return True


def _declarations(text: str) -> dict[str, tuple[str, bool]]:
    """Each property's value, and whether it is marked as important."""
    found = {}
    for item in text.split(";"):
        name, colon, value = item.partition(":")
        name, value = name.strip().lower(), value.strip()
        if colon and name in READ_IN_CSS:
            plain = re.sub(r"\s*!\s*important\s*$", "", value, flags=re.I)
            important = plain != value
            if name not in found or important or not found[name][1]:
                found[name] = (plain, important)
    return found


COMPOUND = re.compile(r"(\*|[A-Za-z][\w-]*)?((?:[.#][\w-]+)*)")
PASSING = re.compile(r":(?:hover|focus|active|visited|focus-visible|focus-within)\b")


def _stylesheet(text: str, cannot, depth: int = 0) -> list[Rule]:
    if depth > 5:
        raise _too_detailed()
    text = re.sub(r"/\*.*?(?:\*/|$)|<!--|-->", "", text, flags=re.S)
    rules, at = [], 0
    while (brace := text.find("{", at)) >= 0:
        head = text[at:brace]
        depth, end = 1, brace + 1
        while end < len(text) and depth:
            depth += {"{": 1, "}": -1}.get(text[end], 0)
            end += 1
        body, at = text[brace + 1 : end - 1 if not depth else end], end
        *statements, head = head.split(";")
        if any("@import" in statement for statement in statements):
            cannot("a style sheet in another file")
        head = head.strip()
        if head.startswith("@"):
            # The look on white paper, at rest, is the one that counts.
            if re.match(r"@media\s+(?:screen|all)\b[^,(]*$", head):
                rules += _stylesheet(body, cannot, depth + 1)
            elif not re.match(r"@(?:font-face|(?:-\w+-)?keyframes|page|media\s+print|media\s*\(\s*prefers-color-scheme\s*:\s*dark\s*\)\s*$)", head) and _mentions(body):
                cannot(f"a style that applies only sometimes ({head.split()[0]})")
            continue
        declarations = _declarations(body)
        if not declarations:
            continue
        for selector in head.split(","):
            parts = [COMPOUND.fullmatch(part) for part in selector.split()]
            if PASSING.search(selector):
                continue
            if not parts or not all(parts):
                cannot(f"a style rule that is not read here (“{selector.strip()[:40]}”)")
                continue
            rules.append(Rule([
                ("" if part[1] in (None, "*") else part[1], set(re.findall(r"\.([\w-]+)", part[2])), set(re.findall(r"#([\w-]+)", part[2])))
                for part in parts
            ], declarations))
    if "@import" in text[at:]:
        cannot("a style sheet in another file")
    return rules


def _mentions(body: str) -> bool:
    return any(re.search(rf"(?<![\w-]){re.escape(name)}\s*:", body) for name in READ_IN_CSS)


# ---------------------------------------------------------------- painting


class Canvas:
    """What shows so far: a region for each paint, and none of them overlapping."""

    def __init__(self, deadline: float):
        self.cells: dict[Paint, CrossSection] = {}
        self._waiting: tuple[Paint, list[CrossSection]] | None = None
        self._deadline = deadline  # the same for every canvas of one drawing

    def paint(self, region: CrossSection, paint: Paint):
        if region.is_empty() or max(colour[3] for colour in paint) < FAINT:
            return
        if all(colour[3] == 1 for colour in paint):
            # Shapes of one solid colour in a row go on together, which most logos are.
            if self._waiting and self._waiting[0] == paint:
                self._waiting[1].append(region)
                return
            self._settle()
            self._waiting = (paint, [region])
            return
        self._settle()
        bare = region
        for under, there in list(self.cells.items()):
            if not _meet(there, region):
                continue
            self._look_at_the_clock()
            both = there ^ region
            if both.is_empty():
                continue
            self._put(under, there - region)
            bare = bare - there
            self._add(_over(paint, under), both)
        self._add(paint, bare)

    def composite(self, other: "Canvas", opacity: float):
        for paint, region in other.finished().items():
            self.paint(region, tuple((*colour[:3], colour[3] * opacity) for colour in paint))

    def finished(self) -> dict[Paint, CrossSection]:
        self._settle()
        return self.cells

    def _settle(self):
        if self._waiting is None:
            return
        paint, regions = self._waiting
        self._waiting = None
        self._look_at_the_clock()
        region = CrossSection.batch_boolean(regions, OpType.Add) if len(regions) > 1 else regions[0]
        for under, there in list(self.cells.items()):
            if under != paint and _meet(there, region):
                self._look_at_the_clock()
                self._put(under, there - region)
        self._add(paint, region)

    def _add(self, paint: Paint, region: CrossSection):
        self._put(paint, self.cells[paint] + region if paint in self.cells else region)

    def _put(self, paint: Paint, region: CrossSection):
        if region.is_empty():
            self.cells.pop(paint, None)
        else:
            self.cells[paint] = region

    def _look_at_the_clock(self):
        if time.monotonic() > self._deadline:
            raise _too_detailed()


def _refuse_a_scribble(lows: list[np.ndarray], highs: list[np.ndarray]):
    """Refuses a shape of lines that cross each other too often to be put together, going by how
    many of the boxes round them a few hundred of them meet."""
    low, high = np.concatenate(lows), np.concatenate(highs)
    count = len(low)
    if count < 2000:
        return
    some = np.linspace(0, count - 1, 300).astype(int)
    met = sum(int(np.count_nonzero(np.all((low <= high[one]) & (high >= low[one]), axis=1))) for one in some)
    if met / len(some) * count / 2 > MAX_CROSSINGS + 10 * count:
        raise _too_detailed()


def _meet(a: CrossSection, b: CrossSection) -> bool:
    ax, ay, aX, aY = a.bounds()
    bx, by, bX, bY = b.bounds()
    return ax < bX and bx < aX and ay < bY and by < aY


def _over(paint: Paint, under: Paint) -> Paint:
    """Every colour that the one over the other can give."""
    mixed = set()
    for r, g, b, a in paint:
        for R, G, B, A in under:
            total = a + A * (1 - a)
            if total <= 0:
                mixed.add((1.0, 1.0, 1.0, 0.0))
            else:
                mixed.add(tuple(round((x * a + y * A * (1 - a)) / total, 4) for x, y in ((r, R), (g, G), (b, B))) + (round(total, 4),))
    if len(mixed) > 1000:
        raise _too_detailed()
    return tuple(sorted(mixed))


class Painter:
    def __init__(self, root: Node):
        self.root = root
        self.problems: list[str] = []
        self.notes: list[str] = []
        self.page: tuple[float, float] | None = None
        self._ids: dict[str, Node] = {}
        self._styles: dict[Node, dict[str, str]] = {}
        self._gradients: dict[tuple[Node, float], Paint | None] = {}
        self._deadline = time.monotonic() + MAX_SECONDS
        self._drawn = self._points = 0
        self._open: set[Node] = set()  # what is being followed, so that nothing refers to itself
        sheets = []
        waiting, nodes = [root], 0
        while waiting:
            node = waiting.pop()
            nodes += 1
            if "id" in node.attributes:
                self._ids.setdefault(node.attributes["id"], node)
            if node.tag == "style" and node.attributes.get("type", "text/css") in ("", "text/css"):
                sheets.append(node.text)
            waiting += reversed(node.children)
        self._rules = [rule for sheet in sheets for rule in _stylesheet(sheet, self.cannot)]
        if len(self._rules) * nodes > MAX_RULES_TRIED:
            raise _too_detailed()

    def cannot(self, what: str):
        if what not in self.problems:
            self.problems.append(what)

    def note(self, what: str):
        if what not in self.notes:
            self.notes.append(what)

    def paint(self) -> Canvas:
        """The whole drawing, in the units its width and height are in."""
        box = _numbers(self.root.attributes.get("viewBox", ""))
        size = [self._page_side(self.root.attributes.get(side)) for side in ("width", "height")]
        if len(box) == 4 and box[2] > 0 and box[3] > 0:
            for side in (0, 1):
                if size[side] is None:
                    size[side] = box[2 + side] if size[1 - side] is None else size[1 - side] * box[2 + side] / box[3 - side]
        canvas = Canvas(self._deadline)
        clip = None
        if None not in size:
            if min(size) <= 0:
                return canvas
            self.page = (size[0], size[1])
            clip = _box(0, 0, *size)
        view = View(size[0] or 100, size[1] or 100)
        matrix, view = self._fitted(self.root, view.width, view.height, view)
        style = self._style(self.root, {**INHERITED, **OWN})
        if "transform" in self.root.attributes:
            self.cannot("a transform that is not read here")
        self._element(self.root, style, matrix, clip, canvas, view, 0, lambda *rest: self._children(self.root, *rest))
        return canvas

    @staticmethod
    def _page_side(value: str | None) -> float | None:
        return None if value is None or value.strip().endswith("%") or value.strip() in ("", "auto") else _length(value, 0)

    # ------------------------------------------------ the tree

    def _children(self, node: Node, style, matrix, clip, canvas, view, depth):
        for child in node.children:
            self._draw(child, style, matrix, clip, canvas, view, depth + 1)

    def _draw(self, node: Node, parent: dict[str, str], matrix, clip, canvas: Canvas, view: View, depth: int, asked: Node | None = None):
        """`asked` is the `use` that the node is drawn for."""
        tag = node.tag
        if not tag or (tag in NOT_DRAWN and not (asked and tag == "symbol")):
            return
        self._drawn += 1
        if self._drawn > MAX_ELEMENTS:
            raise _too_many()
        if depth > MAX_DEPTH:
            raise TraceError(f"The drawing has more than {MAX_DEPTH} levels of groups inside each other, which is too many to trace.")
        style = self._style(node, parent)
        if style["display"] == "none" or _fraction(style["opacity"]) < FAINT:
            return
        matrix = matrix @ _transform(node.attributes.get("transform", ""))
        if "transform-origin" in node.attributes:
            self.cannot("a transform that is not read here")

        if tag in UNREADABLE:
            if style["visibility"] == "visible" and (tag != "text" or _has_text(node)):
                self.cannot(UNREADABLE[tag])
            return
        if tag in SHAPES:
            draw = lambda *rest: self._shape(node, *rest)  # noqa: E731
        elif tag in ("g", "a"):
            draw = lambda *rest: self._children(node, *rest)  # noqa: E731
        elif tag == "switch":
            draw = lambda *rest: self._switch(node, *rest)  # noqa: E731
        elif tag == "use":
            draw = lambda *rest: self._use(node, *rest)  # noqa: E731
        elif tag in ("svg", "symbol"):
            draw = lambda *rest: self._inner(node, asked, *rest)  # noqa: E731
        else:
            self.cannot(f"an element that is not read here (<{tag[:30]}>)")
            return
        self._element(node, style, matrix, clip, canvas, view, depth, draw)

    def _element(self, node, style, matrix, clip, canvas, view, depth, draw):
        """Draws the element with what applies to it as a whole."""
        if style["mask"] != "none" or style.get("mask-image", "none") != "none":
            self.cannot("a mask")
        if style["mix-blend-mode"] != "normal":
            self.cannot("colors that are blended")
        if ONLY_IN_CSS & style.keys():
            self.cannot("a shape or a transform that its style sets")
        self._filter(style["filter"])
        if style["clip-path"] != "none":
            clip = self._clip(style["clip-path"], node, matrix, clip, view, depth)
        opacity = _fraction(style["opacity"])
        if opacity == 1:
            draw(style, matrix, clip, canvas, view, depth)
        elif opacity >= FAINT:
            layer = Canvas(self._deadline)
            draw(style, matrix, clip, layer, view, depth)
            canvas.composite(layer, opacity)

    def _switch(self, node: Node, *rest):
        for child in node.children:
            needs = [child.attributes.get(key) for key in ("requiredExtensions", "requiredFeatures", "systemLanguage")]
            if child.tag and not needs[0] and child.tag != "foreignObject" and (needs[2] is None or "en" in needs[2]):
                style, matrix, clip, canvas, view, depth = rest
                return self._draw(child, style, matrix, clip, canvas, view, depth + 1)

    def _use(self, node: Node, style, matrix, clip, canvas, view, depth):
        target = self._referred(node.attributes.get("href", ""))
        if target is None:
            return
        x, y = (_length(node.attributes.get(axis, "0"), size) for axis, size in (("x", view.width), ("y", view.height)))
        self._follow(target, lambda: self._draw(target, style, matrix @ _moved(x, y), clip, canvas, view, depth + 1, asked=node))

    def _inner(self, node: Node, asked: Node | None, style, matrix, clip, canvas, view, depth):
        """An svg inside the drawing, or a symbol: a window with units of its own."""
        def side(name: str, whole: float) -> float:
            value = (asked.attributes.get(name) if asked else None) or node.attributes.get(name) or "100%"
            return whole if value == "auto" else _length(value, whole)

        width, height = side("width", view.width), side("height", view.height)
        if width <= 0 or height <= 0:
            return
        matrix = matrix @ _moved(*(_length(node.attributes.get(axis, "0"), whole) for axis, whole in (("x", view.width), ("y", view.height))))
        if style["overflow"] not in ("visible", "auto"):
            clip = _within(_box(0, 0, width, height).transform(matrix[:2]), clip)
        inner, view = self._fitted(node, width, height, view)
        self._children(node, style, matrix @ inner, clip, canvas, view, depth)

    @staticmethod
    def _fitted(node: Node, width: float, height: float, view: View) -> tuple[np.ndarray, View]:
        """From the units of the element's viewBox to a window of this size."""
        box = _numbers(node.attributes.get("viewBox", ""))
        if len(box) != 4 or box[2] <= 0 or box[3] <= 0:
            return np.eye(3), View(width, height)
        x, y, w, h = box
        align, *how = (node.attributes.get("preserveAspectRatio") or "xMidYMid").replace("defer", "").split() or ["xMidYMid"]
        across, down = width / w, height / h
        if align != "none":
            across = down = max(across, down) if how == ["slice"] else min(across, down)
        places = {"Min": 0.0, "Mid": 0.5, "Max": 1.0}
        left, top = ((places.get(align[at : at + 3], 0.5)) for at in (1, 5))
        matrix = _moved((width - w * across) * left, (height - h * down) * top) @ np.diag([across, down, 1.0]) @ _moved(-x, -y)
        return matrix, View(w, h)

    def _referred(self, reference: str) -> Node | None:
        reference = reference.strip()
        if not reference.startswith("#"):
            if reference:
                self.cannot("a reference to another file")
            return None
        node = self._ids.get(reference[1:])
        if node is None:
            self.cannot(f"a reference to something that is not in the file (“{reference[:40]}”)")
        return node

    def _follow(self, node: Node, action):
        if node in self._open:
            raise TraceError("The drawing has a part that refers to itself, so it cannot be drawn.")
        self._open.add(node)
        try:
            return action()
        finally:
            self._open.discard(node)

    # ------------------------------------------------ shapes

    def _shape(self, node: Node, style, matrix, clip, canvas, view, depth):
        if style["visibility"] != "visible" or abs(np.linalg.det(matrix[:2, :2])) < 1e-18:
            return
        path = _path_of(node, view)
        if path is None or not path.subpaths:
            return
        fill = self._paint(style["fill"], style, _fraction(style["fill-opacity"]))
        width = self._stroke_width(style, view)
        line = self._paint(style["stroke"], style, _fraction(style["stroke-opacity"])) if width > 0 else None
        if node.tag not in ("rect", "circle", "ellipse") and any(style[name] != "none" for name in ("marker", "marker-start", "marker-mid", "marker-end")):
            self.cannot("arrowheads or other markers on a line")

        size = self._visible_size(path.size(), matrix)
        steps = []
        if fill:
            steps.append(("fill", fill, lambda: self._filled(path, size, style["fill-rule"])))
        if line:
            if style["vector-effect"] != "none":
                self.cannot("a line whose width does not scale with the drawing")
            steps.append(("stroke", line, lambda: self._stroked(node, path, max(size, width), width, style, view)))
        order = [word for word in style["paint-order"].split() if word in ("fill", "stroke")]
        if order[:1] == ["stroke"]:
            steps.reverse()
        for _, paint, region in steps:
            canvas.paint(self._placed(region(), matrix, clip), paint)

    def _stroke_width(self, style, view: View) -> float:
        return 0.0 if style["stroke"] == "none" else _length(style["stroke-width"], view.diagonal)

    def _visible_size(self, size: float, matrix) -> float:
        """The size in the shape's own units, but not more than the page: a curve that runs far out
        of the picture is as fine where it shows as any other."""
        if self.page:
            size = min(size, max(self.page) / math.sqrt(abs(np.linalg.det(matrix[:2, :2]))))
        return max(size, 1e-12)

    def _filled(self, path: paths.Path, size: float, rule: str) -> CrossSection:
        rings = [line.points for line in path.lines(paths.FINE * size) if len(line.points) > 2]
        self._count(rings)
        if not rings:
            return CrossSection()
        _refuse_a_scribble([np.minimum(ring, np.roll(ring, -1, axis=0)) for ring in rings],
                           [np.maximum(ring, np.roll(ring, -1, axis=0)) for ring in rings])
        return CrossSection.even_odd(rings) if rule == "evenodd" else CrossSection.non_zero(rings)

    def _stroked(self, node: Node, path: paths.Path, size: float, width: float, style, view: View) -> CrossSection:
        join, tolerance = style["stroke-linejoin"], paths.FINE * size
        if join not in ("miter", "round", "bevel"):
            self.cannot("a kind of corner on a line that is not read here")
            return CrossSection()
        lines = path.lines(tolerance)
        self._count(line.points for line in lines)
        if style["stroke-dasharray"] != "none":
            pattern = [_length(part, view.diagonal) for part in re.split(r"[\s,]+", style["stroke-dasharray"].strip()) if part]
            offset = _length(style["stroke-dashoffset"], view.diagonal)
            if "pathLength" in node.attributes:
                self.cannot("dashes measured along a length of their own")
            elif min(pattern, default=0) < 0:
                raise TraceError("The drawing has a dash with a length below zero.")
            elif sum(pattern) > 0:
                lines = [dash for line in lines for dash in paths.dashes(line, pattern, offset)]
        pieces = []
        for line in lines:
            pieces += paths.stroke(line, width, style["stroke-linecap"], join, _length(style["stroke-miterlimit"], 1), tolerance)
            if len(pieces) > MAX_POINTS:
                raise _too_detailed()
        self._count(pieces)
        if not pieces:
            return CrossSection()
        _refuse_a_scribble([np.array([piece.min(axis=0) for piece in pieces])], [np.array([piece.max(axis=0) for piece in pieces])])
        return CrossSection(pieces)

    def _count(self, rings: Iterable[np.ndarray]):
        self._points += sum(len(ring) for ring in rings)
        if self._points > MAX_POINTS:
            raise _too_detailed()

    def _placed(self, region: CrossSection, matrix, clip: CrossSection | None) -> CrossSection:
        if region.is_empty():
            return region
        region = region.transform(matrix[:2])
        if not np.abs(region.bounds()).max() < paths.FARTHEST:
            raise TraceError("The drawing has a coordinate that is too large to be real.")
        return _within(region, clip)

    # ------------------------------------------------ clipping and filters

    def _clip(self, value: str, node: Node, matrix, clip, view, depth) -> CrossSection | None:
        reference = _url(value)
        if reference is None:
            self.cannot("a clip that is not a clip path")
            return clip
        target = self._referred(reference)
        if target is None:
            return clip
        if target.tag != "clipPath":
            self.cannot("a clip that is not a clip path")
            return clip
        return self._follow(target, lambda: self._clipped(target, node, matrix, clip, view, depth + 1))

    def _clipped(self, target: Node, node: Node, matrix, clip, view, depth) -> CrossSection:
        style = self._style_in_place(target)
        if ONLY_IN_CSS & style.keys():
            self.cannot("a shape or a transform that its style sets")
        inside = matrix @ _transform(target.attributes.get("transform", ""))
        if target.attributes.get("clipPathUnits") == "objectBoundingBox":
            path = _path_of(node, view) if node.tag in SHAPES else None
            if path is None:
                self.cannot("a clip path measured by the size of a group")
                return CrossSection()
            corners = np.concatenate([line.points for line in path.lines(paths.FINE * max(path.size(), 1e-12))] or [np.zeros((1, 2))])
            low, size = corners.min(axis=0), np.ptp(corners, axis=0)
            inside = inside @ _moved(*low) @ np.diag([*size, 1.0])
            view = View(1, 1)
        if style["clip-path"] != "none":
            clip = self._clip(style["clip-path"], node, matrix, clip, view, depth)
        regions = [self._clipping(child, style, inside, clip, view, depth) for child in target.children]
        return CrossSection.batch_boolean(regions, OpType.Add) if regions else CrossSection()

    def _clipping(self, node: Node, parent, matrix, clip, view, depth) -> CrossSection:
        """What one element of a clip path lets through: its shape, whatever its colour."""
        nothing = CrossSection()
        self._drawn += 1
        if self._drawn > MAX_ELEMENTS or depth > MAX_DEPTH:
            raise _too_many()
        if node.tag not in SHAPES | {"use", "text"}:
            return nothing
        style = self._style(node, parent)
        if style["display"] == "none" or style["visibility"] != "visible":
            return nothing
        if ONLY_IN_CSS & style.keys():
            self.cannot("a shape or a transform that its style sets")
        matrix = matrix @ _transform(node.attributes.get("transform", ""))
        if style["clip-path"] != "none":
            clip = self._clip(style["clip-path"], node, matrix, clip, view, depth)
        if node.tag == "text":
            self.cannot(TEXT)
            return nothing
        if node.tag == "use":
            target = self._referred(node.attributes.get("href", ""))
            if target is None:
                return nothing
            x, y = (_length(node.attributes.get(axis, "0"), size) for axis, size in (("x", view.width), ("y", view.height)))
            return self._follow(target, lambda: self._clipping(target, style, matrix @ _moved(x, y), clip, view, depth + 1))
        path = _path_of(node, view)
        if path is None:
            return nothing
        size = self._visible_size(path.size(), matrix)
        return self._placed(self._filled(path, size, style["clip-rule"]), matrix, clip)

    def _filter(self, value: str):
        """A drop shadow lies behind the shape and is no part of it. Any other filter changes the edge."""
        if value == "none":
            return
        reference = _url(value)
        if reference is None:
            plain = re.fullmatch(r"(?:\s*drop-shadow\((?:[^()]|\([^()]*\))*\))+\s*", value) is not None
        else:
            target = self._referred(reference)
            if target is None:
                return
            plain = all(child.tag in ("feDropShadow", "") for child in target.children)
        if plain:
            self.note("Its drop shadow is left out.")
        else:
            self.cannot("a filter, such as a blur,")

    # ------------------------------------------------ colours

    def _style_in_place(self, node: Node) -> dict[str, str]:
        """The style where the element stands in the file, for what is drawn from somewhere else."""
        line = [node]
        while line[-1].parent is not None and line[-1].parent.tag:
            line.append(line[-1].parent)
        style = {**INHERITED, **OWN}
        for each in reversed(line):
            style = self._style(each, style)
        return style

    def _style(self, node: Node, parent: dict[str, str]) -> dict[str, str]:
        own = self._styles.get(node)
        if own is None:
            own = {name: value.strip() for name, value in node.attributes.items() if name in INHERITED or name in OWN}
            matching = [(rule.weight, index, rule) for index, rule in enumerate(self._rules) if rule.matches(node)]
            styles = [rule.declarations for _, _, rule in sorted(matching, key=lambda item: item[:2])]
            styles.append(_declarations(node.attributes.get("style", "")))
            for important in (False, True):
                for declarations in styles:
                    own |= {name: value for name, (value, marked) in declarations.items() if marked == important}
            self._styles[node] = own
        style = {**OWN, **{name: parent[name] for name in INHERITED}}
        for name, value in own.items():
            if "var(" in value or "calc(" in value:
                self.cannot("a style that is worked out from others")
            elif value == "inherit":
                style[name] = parent.get(name, "none")
            elif value in ("initial", "unset", "revert"):
                if name in INHERITED and value == "initial":
                    style[name] = INHERITED[name]
            elif value and not (name in ONLY_IN_CSS and value in ("none", "auto")):
                style[name] = value
        return style

    def _paint(self, value: str, style: dict[str, str], opacity: float) -> Paint | None:
        if value == "none" or opacity <= 0:
            return None
        reference = _url(value)
        if reference is None:
            colour = self._colour(value, style)
            return ((*colour[:3], colour[3] * opacity),) if colour and colour[3] > 0 else None
        target = self._referred(reference)
        if target is None:
            return None
        if target.tag not in ("linearGradient", "radialGradient"):
            self.cannot("a pattern as a color")
            return None
        key = (target, opacity)
        if key not in self._gradients:
            self._gradients[key] = self._gradient(target, opacity)
        return self._gradients[key]

    def _gradient(self, target: Node | None, opacity: float) -> Paint | None:
        stops, seen = [], []
        while not stops and target is not None and target not in seen and target.tag in ("linearGradient", "radialGradient"):
            stops = [child for child in target.children if child.tag == "stop"]
            seen.append(target)
            target = self._referred(target.attributes["href"]) if not stops and "href" in target.attributes else None
        colours = set()
        in_place = self._style_in_place(stops[0].parent) if stops else {}
        for stop in stops:
            look = self._style(stop, in_place)
            colour = self._colour(look["stop-color"], look)
            if colour:
                colours.add((*colour[:3], colour[3] * _fraction(look["stop-opacity"]) * opacity))
        return tuple(sorted(colours)) or None

    def _colour(self, value: str, style: dict[str, str]) -> Colour | None:
        """`None` when there is none, or it cannot be read."""
        text = value.strip().lower()
        if text == "currentcolor":
            text = style["color"].strip().lower()
        if text == "currentcolor":
            text = "black"
        if text in ("transparent", "none"):
            return None
        colour = _colour(text)
        if colour is None:
            self.cannot(f"a color that is not read here (“{value[:40]}”)")
        return colour


# ---------------------------------------------------------------- what is the shape


def _shape(canvas: Canvas, painter: Painter, threshold: float | None, invert: bool, transparency: str) -> Drawing | None:
    """Parts what shows into the shape and the ground it is on. The ground is the colour that most
    of the page's edge has, if all of it is painted; a drawing without one is on white paper."""
    cells = canvas.finished()
    if not cells:
        return None
    everything = CrossSection.batch_boolean(list(cells.values()), OpType.Add)
    if transparency == "shape":
        level = 0.5 if threshold is None else threshold
        shape = _join(region for paint, region in cells.items() if _sided(painter, [colour[3] >= level for colour in paint]))
        what = "everything drawn"
    else:
        on_white = {paint: _over(paint, ((*WHITE, 1.0),)) for paint in cells}
        ground = _ground(cells, painter.page)
        ground_colours = on_white[ground] if ground else ((*WHITE, 1.0),)
        ink, light = [], []
        for paint, region in cells.items():
            same = paint == ground or _is_ground(painter, on_white[paint], ground_colours, threshold)
            (light if same else ink).append((paint, region))
        shape, rest = _join(region for _, region in ink), _join(region for _, region in light)
        what = f"what stands out from the {_name(ground)} background" if ground else "the shapes"
        if ground is None and threshold is None and transparency == "auto" and not rest.is_empty():
            # White that touches nothing darker is not a cut or a base, but a part of its own, as
            # in a logo made for a dark page.
            shape, dropped = _with_light_parts(shape, rest)
            if dropped:
                painter.note('Light parts around or behind the darker ones are left out as the background; transparency "shape" takes everything drawn.')
        elif shape.is_empty() and transparency == "auto":
            shape, what = rest, "the shapes"  # one plain colour from edge to edge
        colours = {_name(paint) for paint, _ in ink}
        if len(colours) > 1:
            painter.note(f"Its {len(colours)} colors are joined into one shape; a threshold cuts the lighter ones out.")
    if invert:
        page = _box(0, 0, *painter.page) if painter.page else _box(*everything.bounds())
        shape, what = page - shape, "the background"
    return Drawing(shape, what, painter.notes)


def _with_light_parts(shape: CrossSection, light: CrossSection) -> tuple[CrossSection, bool]:
    if shape.is_empty():
        return light, False
    x, y, X, Y = (shape + light).bounds()
    near = shape.offset(1e-4 * max(X - x, Y - y))
    alone, dropped = [], False
    covered = _join([CrossSection([ring for ring in shape.to_polygons() if _signed(ring) > 0])])
    for part in light.decompose():
        if not _meet(part, near) or (part ^ near).is_empty():
            alone.append(part)
        elif (part - covered).area() > 1e-3 * shape.area():
            dropped = True
    return _join([shape, *alone]), dropped


def _ground(cells: dict[Paint, CrossSection], page: tuple[float, float] | None) -> Paint | None:
    if page is None:
        return None
    rim = 2e-3 * min(page)
    edge = _box(0, 0, *page) - _box(rim, rim, page[0] - rim, page[1] - rim)
    shares = {paint: (region ^ edge).area() for paint, region in cells.items() if min(colour[3] for colour in paint) > 0.5}
    if sum(shares.values()) < 0.99 * edge.area():
        return None
    most = max(shares, key=shares.get)
    return most if shares[most] > 0.5 * edge.area() else None


def _is_ground(painter: Painter, paint: Paint, ground: Paint, threshold: float | None) -> bool:
    if threshold is not None:
        def is_light(colour) -> bool:
            return colour[0] * 0.299 + colour[1] * 0.587 + colour[2] * 0.114 >= threshold

        return _sided(painter, [is_light(colour) == _sided(painter, [is_light(stop) for stop in ground]) for colour in paint])
    low = [min(stop[axis] for stop in ground) for axis in range(3)]
    high = [max(stop[axis] for stop in ground) for axis in range(3)]
    alike = [max(max(low[axis] - colour[axis], colour[axis] - high[axis], 0) for axis in range(3)) <= ALIKE for colour in paint]
    if any(alike) and max(h - l for h, l in zip(high, low)) > 2 * ALIKE:
        alike = [True, False]  # some of a wide gradient is this colour, and some is not
    return _sided(painter, alike)


def _sided(painter: Painter, sides: list[bool]) -> bool:
    if any(sides) and not all(sides):
        painter.cannot(FADES)
    return all(sides)


def _name(paint: Paint) -> str:
    middle = [sum(colour[axis] for colour in paint) / len(paint) for axis in range(3)]
    return "#" + "".join(f"{round(255 * value):02x}" for value in middle)


def _join(regions: Iterable[CrossSection]) -> CrossSection:
    regions = list(regions)
    return CrossSection.batch_boolean(regions, OpType.Add) if regions else CrossSection()


def _signed(ring: np.ndarray) -> float:
    x, y = ring[:, 0], ring[:, 1]
    return float(np.dot(x, np.roll(y, -1)) - np.dot(np.roll(x, -1), y))


# ---------------------------------------------------------------- values


def _path_of(node: Node, view: View) -> paths.Path | None:
    def size(name: str, whole: float, default: str = "0") -> float:
        value = node.attributes.get(name, default)
        return _length(default if value == "auto" else value, whole)

    match node.tag:
        case "path":
            return paths.read_path(node.attributes.get("d", ""))
        case "rect":
            width, height = size("width", view.width), size("height", view.height)
            rx, ry = size("rx", view.width, "-1"), size("ry", view.height, "-1")
            rx, ry = (rx if rx >= 0 else max(ry, 0)), (ry if ry >= 0 else max(rx, 0))
            return paths.rectangle(size("x", view.width), size("y", view.height), width, height, rx, ry) if min(width, height) > 0 else None
        case "circle" | "ellipse":
            if node.tag == "circle":
                rx = ry = size("r", view.diagonal)
            else:
                rx, ry = size("rx", view.width, "-1"), size("ry", view.height, "-1")
                rx, ry = (rx if rx >= 0 else ry), (ry if ry >= 0 else rx)
            return paths.ellipse(size("cx", view.width), size("cy", view.height), rx, ry) if min(rx, ry) > 0 else None
        case "line":
            return paths.polyline([size("x1", view.width), size("y1", view.height), size("x2", view.width), size("y2", view.height)], False)
    points = _numbers(node.attributes.get("points", ""))
    if len(points) % 2:
        raise TraceError("The drawing has a polygon with a point that lacks one of its coordinates.")
    return paths.polyline(points, node.tag == "polygon")


def _numbers(text: str) -> list[float]:
    found, at = [], paths.GAP.match(text).end()
    while at < len(text):
        match = paths.NUMBER.match(text, at)
        if not match:
            raise TraceError(f"The drawing has a list of numbers that cannot be read: “{text[at : at + 20]}”.")
        found.append(float(match.group()))
        at = paths.GAP.match(text, match.end()).end()
    return found


def _length(text: str, whole: float) -> float:
    match = re.fullmatch(rf"\s*({paths.NUMBER.pattern})\s*(%|[A-Za-z]*)\s*", text)
    if not match or match[2].lower() not in UNITS and match[2] != "%":
        raise TraceError(f"The drawing has a size that cannot be read: “{text[:30]}”.")
    return float(match[1]) * (whole / 100 if match[2] == "%" else UNITS[match[2].lower()])


def _fraction(text: str) -> float:
    return min(1.0, max(0.0, _length(text, 1)))


def _url(value: str) -> str | None:
    match = re.match(r"\s*url\(\s*[\"']?(.*?)[\"']?\s*\)", value)
    return match[1] if match else None


def _colour(text: str) -> Colour | None:
    if match := re.fullmatch(r"#([0-9a-f]{3,8})\b.*", text):
        digits = match[1] if len(match[1]) > 4 else "".join(digit * 2 for digit in match[1])
        if len(digits) not in (6, 8):
            return None
        values = [int(digits[at : at + 2], 16) / 255 for at in range(0, len(digits), 2)]
        return (*values, 1.0)[:4] if len(values) == 3 else tuple(values)
    if match := re.fullmatch(r"(rgb|hsl)a?\(([^()]*)\).*", text):
        parts = [part for part in re.split(r"[\s,/]+", match[2].strip()) if part]
        try:
            values = [float(part.rstrip("%").removesuffix("deg")) for part in parts]
        except ValueError:
            return None
        if len(values) not in (3, 4):
            return None
        opacity = 1.0 if len(values) == 3 else values[3] / (100 if parts[3].endswith("%") else 1)
        if match[1] == "rgb":
            colour = [value / (100 if part.endswith("%") else 255) for value, part in zip(values[:3], parts)]
        else:
            colour = colorsys.hls_to_rgb(values[0] % 360 / 360, min(1, max(0, values[2] / 100)), min(1, max(0, values[1] / 100)))
        return tuple(min(1.0, max(0.0, value)) for value in (*colour, opacity))
    if text in ImageColor.colormap:
        return tuple(value / 255 for value in (*ImageColor.getrgb(text)[:3], 255))
    return None


TRANSFORM = re.compile(r"[\s,]*(matrix|translate|scale|rotate|skewX|skewY)\s*\(([^()]*)\)[\s,]*")


def _transform(text: str) -> np.ndarray:
    matrix, at = np.eye(3), 0
    while at < len(text.rstrip()):
        match = TRANSFORM.match(text, at)
        values = _numbers(match[2]) if match else []
        match (match[1] if match else "", values):
            case "matrix", [a, b, c, d, e, f]:
                step = np.array([[a, c, e], [b, d, f], [0, 0, 1.0]])
            case "translate", [x, *rest] if len(rest) < 2:
                step = _moved(x, *(rest or [0]))
            case "scale", [x, *rest] if len(rest) < 2:
                step = np.diag([x, *(rest or [x]), 1.0])
            case "rotate", [degrees, *rest] if len(rest) in (0, 2):
                cos, sin = math.cos(math.radians(degrees)), math.sin(math.radians(degrees))
                centre = rest or [0, 0]
                step = _moved(*centre) @ np.array([[cos, -sin, 0], [sin, cos, 0], [0, 0, 1.0]]) @ _moved(-centre[0], -centre[1])
            case "skewX", [degrees]:
                step = np.array([[1, math.tan(math.radians(degrees)), 0], [0, 1, 0], [0, 0, 1.0]])
            case "skewY", [degrees]:
                step = np.array([[1, 0, 0], [math.tan(math.radians(degrees)), 1, 0], [0, 0, 1.0]])
            case _:
                raise TraceError(f"The drawing has a transform that cannot be read: “{text[at : at + 30]}”.")
        matrix, at = matrix @ step, match.end()
    if not np.abs(matrix).max() < paths.FARTHEST:
        raise TraceError("The drawing has a coordinate that is too large to be real.")
    return matrix


def _moved(x: float, y: float) -> np.ndarray:
    return np.array([[1, 0, x], [0, 1, y], [0, 0, 1.0]])


def _box(x: float, y: float, right: float, bottom: float) -> CrossSection:
    return CrossSection(np.array([[x, y], [right, y], [right, bottom], [x, bottom]], dtype=float))


def _within(region: CrossSection, clip: CrossSection | None) -> CrossSection:
    return region if clip is None else region ^ clip


def _has_text(node: Node) -> bool:
    return bool(node.text.strip()) or any(_has_text(child) for child in node.children)
