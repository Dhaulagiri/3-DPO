"""Read what a sliced file will print, layer by layer, for the app's view of the layers.

The source is the G-code in the `.gcode.3mf`, which is what the printer gets. It is treated as
someone else's file: how much of it is read is bounded, and its numbers are checked. The result is
a `.pklr` file, whose layout is in docs/worker-protocol.md under "The layers of a print".

The app runs this module as a process of its own, which answers one operation, `layers`. It needs
only numpy, so it starts at once, and it is stopped when the design changes:

    <environment>/bin/python -I -m threedpo.layers

A large print has millions of moves, so they are read as columns of numbers, a block of the file at
a time, and not one by one.
"""

import json
import re
import struct
import sys
import time
import zipfile
from collections.abc import Iterable, Iterator
from dataclasses import dataclass, field
from pathlib import Path

import numpy as np

MAGIC = b"PKLR"
VERSION = 1

MOST_LINES = 2_000_000  # that the app is given to draw
MOST_BYTES = 1 << 30  # of G-code; a day's print of over a kilogram is under 200 MB
MOST_LAYERS = 20_000
MOST_FILAMENTS = 64
BLOCK = 1 << 24
FURTHEST_MM = 1000.0  # from the corner of the bed; no printer is as large
WIDEST_MM = 5.0
USUAL_WIDTH_MM, USUAL_HEIGHT_MM = 0.42, 0.2

# What a line is part of. The app knows these numbers.
WALL, SURFACE, INSIDE, SUPPORT, TOWER, BRIM = range(6)
UNSEEN = -1
FEATURES = {
    b"Outer wall": WALL, b"Overhang wall": WALL,
    b"Inner wall": INSIDE, b"Sparse infill": INSIDE, b"Internal solid infill": INSIDE,
    b"Gap infill": INSIDE, b"Floating vertical shell": INSIDE, b"Internal bridge": INSIDE,
    b"Support": SUPPORT, b"Support interface": SUPPORT, b"Support transition": SUPPORT,
    b"Prime tower": TOWER, b"Brim": BRIM, b"Skirt": BRIM,
    b"Custom": UNSEEN,  # the printer cleaning its nozzle before and after
}  # fmt: skip  # anything else is a surface, or something new that had better be seen

ARC_MM = 0.01  # how far the straight pieces of an arc may be from it
STRAIGHT_MM = 0.005  # how far a corner that is left out may be from the line without it, each time
STRAIGHTER_MM = 0.03  # the same where there is too much to draw: still less than a tenth of a line's width
STRAIGHT_PASSES = 4
SELDOM = 10  # the insides are left out of all but every tenth layer at most, before whole layers are

LINE = np.dtype([("ends", "<u2", (4,)), ("layer", "<u2"), ("width", "<u2"), ("height", "<u2"), ("kind", "u1"), ("filament", "u1")])


class LayersError(Exception):
    """The file cannot be shown in layers. The message is for the person."""

    kind = "request"


@dataclass
class Layer:
    z: float  # of its top above the bed, in mm
    changes: list[int] = field(default_factory=list)  # the filaments changed to while it prints, 1-based
    pause: bool = False


@dataclass
class Lines:
    """The lines of filament, in the order they are printed, as columns."""

    ends: np.ndarray  # (n, 4): from x, y to x, y in mm on the bed
    layer: np.ndarray  # 0-based
    width: np.ndarray  # mm, as is `height`
    height: np.ndarray
    kind: np.ndarray
    filament: np.ndarray  # 1-based

    def __len__(self) -> int:
        return len(self.ends)

    def __getitem__(self, chosen) -> "Lines":
        return Lines(*(column[chosen] for column in vars(self).values()))

    @staticmethod
    def joined(parts: "list[Lines]") -> "Lines":
        return Lines(*(np.concatenate(columns) for columns in zip(*(vars(part).values() for part in parts))))


@dataclass
class Print:
    layers: list[Layer]
    lines: Lines
    inside_every: int = 1  # the insides are only in every so many layers, because there was too much to draw
    layers_every: int = 1  # and the same for everything


# ---------------------------------------------------------------- the file


def blocks_of(sliced: Path) -> Iterator[bytes]:
    """The G-code of a sliced file, in blocks of whole lines."""
    try:
        with zipfile.ZipFile(sliced) as archive:
            names = sorted(name for name in archive.namelist() if re.fullmatch(r"Metadata/plate_\d+\.gcode", name))
            if not names:
                raise LayersError("The sliced file has no print in it.")
            left, rest = MOST_BYTES, b""
            with archive.open(names[0]) as stream:
                while block := stream.read(BLOCK):
                    # Counted as it is unpacked, because what the archive says of its size need not be so.
                    left -= len(block)
                    if left < 0:
                        raise LayersError("This print is too large to show layer by layer.")
                    whole, line_break, rest = (rest + block).rpartition(b"\n")
                    if line_break:
                        yield whole + line_break
                    elif len(rest) > BLOCK:
                        raise LayersError("The sliced file could not be read: it is not G-code.")
            if rest:
                yield rest + b"\n"
    except (zipfile.BadZipFile, OSError, EOFError, NotImplementedError, RuntimeError) as error:
        raise LayersError(f"The sliced file could not be read: {error}") from None


# ---------------------------------------------------------------- the G-code


@dataclass
class _State:
    """What holds from one line of the G-code to the next until something changes it."""

    at: list[float] = field(default_factory=lambda: [0.0] * 4)  # X, Y, Z and E
    relative: bool = False
    relative_e: bool = False
    kind: int = UNSEEN
    filament: int = 1
    width: float = USUAL_WIDTH_MM
    height: float = USUAL_HEIGHT_MM
    changing: bool = False  # the printer is busy with a change of filament


HELD = ("relative", "relative_e", "kind", "filament", "width", "height", "changing")


def read(blocks: Iterable[bytes], most: int = MOST_LINES) -> Print:
    state, layers, parts = _State(), [], []
    for block in blocks:
        if (lines := _read_block(block, state, layers)) is not None:
            parts.append(lines)
    if not parts:
        raise LayersError("The sliced file has no layers in it.")
    return _within(Print(layers, Lines.joined(parts)), most)


def _read_block(block: bytes, state: _State, layers: list[Layer]) -> Lines | None:
    if b"\n " in block or b"\n\t" in block or block[:1] in b" \t":
        block = re.sub(rb"(?m)^[ \t]+", b"", block)
    text = np.frombuffer(block + bytes(16), dtype=np.uint8)
    ends = np.flatnonzero(text == 10)
    starts = np.concatenate([[0], ends[:-1] + 1])
    first, second, third = text[starts], text[starts + 1], text[starts + 2]
    after = (third <= 32) | (third == ord(";"))
    move = (first == ord("G")) & (second >= ord("0")) & (second <= ord("3")) & after
    reset = (first == ord("G")) & (second == ord("9")) & (third == ord("2"))

    held = {name: ([-1], [getattr(state, name)]) for name in HELD}
    held["layer"] = ([-1], [len(layers) - 1])
    says = (first == ord(";")) & (second == 32) | (first == ord("T")) | (first == ord("M")) | (first == ord("G")) & (second == ord("9")) & ~reset
    for line in np.flatnonzero(says).tolist():
        for name, value in _said(block[starts[line] : ends[line]], state, layers):
            held[name][0].append(line)
            held[name][1].append(value)

    rows = np.flatnonzero(move | reset)
    if not len(rows):
        return None

    def now(name: str) -> np.ndarray:
        lines, values = held[name]
        return np.asarray(values)[np.searchsorted(lines, rows, side="right") - 1]

    given = _numbers(text, starts[rows], ends[rows])
    is_reset, code = reset[rows], second[rows] - ord("0")
    before, after_ = [], []
    for axis, name in enumerate("XYZE"):
        relative = (now("relative") | now("relative_e") if name == "E" else now("relative")) & ~is_reset
        # M82 after G91 makes the filament absolute again, which no slicer does.
        was, is_ = _followed(given[name], relative, state.at[axis])
        before.append(was)
        after_.append(is_)
        state.at[axis] = float(is_[-1])
    x0, y0, x1, y1 = before[0], before[1], after_[0], after_[1]
    fed = np.where(is_reset, 0, after_[3] - before[3])
    layer, kind = now("layer"), now("kind")
    # An arc that ends where it starts is a whole circle.
    goes = (x0 != x1) | (y0 != y1) | (code >= 2)
    printed = np.flatnonzero((fed > 1e-6) & goes & (layer >= 0) & (kind != UNSEEN) & ~now("changing"))
    if not len(printed):
        return None

    straight = np.stack([x0, y0, x1, y1], axis=1)[printed]
    _check(straight)
    around = np.nan_to_num(np.stack([given["I"], given["J"]], axis=1)[printed])
    ends_, of = _with_arcs(straight, around, code[printed])
    _check(ends_)
    rest = [now(name)[printed][of] for name in ("width", "height", "kind", "filament")]
    return _straightened(Lines(ends_.astype(np.float32), layer[printed][of].astype(np.int32), *(column.astype(np.float32) for column in rest[:2]),
                               *(column.astype(np.int8) for column in rest[2:])))  # fmt: skip


def _said(line: bytes, state: _State, layers: list[Layer]) -> Iterator[tuple[str, object]]:
    """What a line that is not a move changes. Keeps it in the state too, for the next block."""
    line = line.rstrip()
    change: tuple[str, object] | None = None
    if line.startswith(b"; FEATURE: "):
        change = "kind", FEATURES.get(line[11:], SURFACE)
    elif line.startswith(b"; LINE_WIDTH: "):
        change = "width", _size(line[14:], state.width)
    elif line.startswith(b"; LAYER_HEIGHT: "):
        change = "height", _size(line[16:], state.height)
    elif line == b"; CHANGE_LAYER":
        if len(layers) == MOST_LAYERS:
            raise LayersError("This print has too many layers to show.")
        layers.append(Layer(z=layers[-1].z if layers else 0.0))
        yield "layer", len(layers) - 1
    elif line.startswith(b"; Z_HEIGHT: ") and layers:
        layers[-1].z = _size(line[12:], layers[-1].z, FURTHEST_MM)
    elif line in (b"; FilamentChangeGCodeStart", b"; FilamentChangeGCodeEnd"):
        change = "changing", line.endswith(b"Start")
    elif tool := re.match(rb"T(\d{1,5})\b", line):
        # Bambu's own numbers above these, such as T255 and T1000, are not filaments.
        slot = int(tool[1]) + 1
        if slot <= MOST_FILAMENTS and slot != state.filament:
            if layers:
                layers[-1].changes.append(slot)
            change = "filament", slot
    elif re.match(rb"M400 U1\b", line) and layers:
        layers[-1].pause = True
    elif mode := re.match(rb"(G9[01]|M8[23])\b", line):
        change = ("relative", mode[1] == b"G91") if mode[1].startswith(b"G") else ("relative_e", mode[1] == b"M83")
    if change:
        setattr(state, *change)
        yield change


def _size(text: bytes, otherwise: float, most: float = WIDEST_MM) -> float:
    try:
        value = float(text)
    except ValueError:
        return otherwise
    return value if 0 < value <= most else otherwise


def _numbers(text: np.ndarray, starts: np.ndarray, ends: np.ndarray) -> dict[str, np.ndarray]:
    """The number after each letter in some lines of the text, one column to a letter, NaN where a line lacks it."""
    # Which of the lines each byte is in, worked out only for the letters.
    letters = np.zeros(256, dtype=bool)
    letters[[ord(letter) for letter in "XYZEIJ;"]] = True
    at = np.flatnonzero(letters[text])
    row = np.searchsorted(starts, at, side="right") - 1
    inside = row >= 0
    at, row = at[inside], row[inside]
    inside = at < ends[row]
    at, row = at[inside], row[inside]
    # What follows a semicolon is a comment.
    comment = text[at] == ord(";")
    if comment.any():
        cut = np.full(len(starts), len(text))
        cut[row[comment][::-1]] = at[comment][::-1]
        inside = at < cut[row]
        at, row = at[inside], row[inside]

    whole, decimals = np.zeros(len(at)), np.zeros(len(at), dtype=np.int64)
    minus, dotted, going = text[at + 1] == ord("-"), np.zeros(len(at), dtype=bool), np.ones(len(at), dtype=bool)
    for step in range(1, 14):
        byte = text[np.minimum(at + step, len(text) - 1)]
        digit = going & (byte >= 48) & (byte <= 57)
        dot = going & (byte == ord(".")) & ~dotted
        going = digit | dot | (minus if step == 1 else False)
        whole = np.where(digit, whole * 10 + (byte.astype(np.float64) - 48), whole)
        decimals += digit & dotted
        dotted |= dot
        if not going.any():
            break
    value = np.where(minus, -whole, whole) / 10.0**decimals
    columns = {}
    for letter in "XYZEIJ":
        chosen = text[at] == ord(letter)
        columns[letter] = np.full(len(starts), np.nan)
        columns[letter][row[chosen]] = value[chosen]
    return columns


def _followed(value: np.ndarray, relative: np.ndarray, start: float) -> tuple[np.ndarray, np.ndarray]:
    """Where an axis is before and after each move, from the numbers the moves give, NaN for none."""
    given = ~np.isnan(value)
    total = np.cumsum(np.where(given & relative, value, 0))
    last = np.maximum.accumulate(np.where(given & ~relative, np.arange(len(value)), -1))
    is_ = np.where(last >= 0, value[last] + total - total[last], start + total)
    return np.concatenate([[start], is_[:-1]]), is_


def _check(ends: np.ndarray) -> None:
    if not (np.abs(ends) <= FURTHEST_MM).all():
        raise LayersError("The sliced file could not be read: it prints where no printer reaches.")


def _with_arcs(ends: np.ndarray, around: np.ndarray, code: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
    """The moves with each arc, G2 or G3, in straight pieces, and which move each piece is of.
    `around` is where the middle of the arc is from its start."""
    radius = np.hypot(*around.T)
    # One as wide as this is as good as straight, and one without a middle is not an arc.
    arc = (code >= 2) & (radius > ARC_MM) & (radius <= FURTHEST_MM)
    if not arc.any():
        return ends, np.arange(len(ends))
    middle = ends[:, :2] + around
    begins = np.arctan2(*(ends[:, :2] - middle).T[::-1])
    turn = (np.arctan2(*(ends[:, 2:] - middle).T[::-1]) - begins) % (2 * np.pi)
    # Clockwise is the rest of the way round.
    turn = np.where(code == 2, turn - 2 * np.pi, np.where(turn == 0, 2 * np.pi, turn))
    step = 2 * np.arccos(1 - ARC_MM / np.where(arc, radius, 1))
    pieces = np.where(arc, np.ceil(np.abs(turn) / step), 1).astype(np.int64).clip(1, 512)
    of = np.repeat(np.arange(len(ends)), pieces)
    piece = np.arange(len(of)) - np.repeat(np.cumsum(pieces) - pieces, pieces)

    def point(number: np.ndarray) -> np.ndarray:
        angle = begins[of] + turn[of] * number / pieces[of]
        return middle[of] + radius[of, None] * np.stack([np.cos(angle), np.sin(angle)], axis=1)

    start = np.where((piece == 0)[:, None], ends[of, :2], point(piece))
    end = np.where((piece == pieces[of] - 1)[:, None], ends[of, 2:], point(piece + 1))
    return np.concatenate([start, end], axis=1), of


def _straightened(lines: Lines, within: float = STRAIGHT_MM) -> Lines:
    """Without the corners that nobody could see: curves are sliced far finer than they are drawn."""
    for _ in range(STRAIGHT_PASSES):
        if len(lines) < 2:
            break
        ends, following = lines.ends[:-1], lines.ends[1:]
        goes_on = (ends[:, 2:] == following[:, :2]).all(axis=1)
        for column in (lines.layer, lines.width, lines.height, lines.kind, lines.filament):
            goes_on &= column[:-1] == column[1:]
        along = following[:, 2:] - ends[:, :2]
        corner = ends[:, 2:] - ends[:, :2]
        length = np.hypot(*along.T)
        aside = np.abs(along[:, 0] * corner[:, 1] - along[:, 1] * corner[:, 0])
        between = (along * corner).sum(axis=1)
        out = goes_on & (aside <= within * length) & (between >= 0) & (between <= length**2)
        # Never two corners in a row, or the second would be measured from one that has gone.
        run = np.arange(len(out)) - np.maximum.accumulate(np.where(out, -1, np.arange(len(out))))
        out &= run % 2 == 1
        if not out.any():
            break
        merged = lines.ends.copy()
        merged[:-1][out, 2:] = following[out, 2:]
        lines = Lines(merged, *list(vars(lines).values())[1:])[np.concatenate([[True], ~out])]
    return lines


# ---------------------------------------------------------------- how much is drawn


def _within(given: Print, most: int) -> Print:
    """The print with no more lines than can be drawn. What is left out first is the insides, the inner
    walls and the infill, of some of the layers, and of a print that is larger still, whole layers."""
    lines, count = given.lines, len(given.layers)
    if len(lines) > most:
        lines = _straightened(lines, STRAIGHTER_MM)
    if len(lines) <= most:
        return Print(given.layers, lines)
    inside = lines.kind == INSIDE
    insides, everything = (np.bincount(lines.layer[chosen], minlength=count) for chosen in (inside, slice(None)))
    for every in range(2, SELDOM + 1):
        if len(lines) - insides.sum() + insides[::every].sum() <= most:
            return Print(given.layers, lines[~inside | (lines.layer % every == 0)], inside_every=every)
    for every in range(2, count):
        if everything[::every].sum() <= most:
            kept = lines[lines.layer % every == 0]
            kept.height = np.minimum(kept.height * every, WIDEST_MM)  # so that there are no gaps between them
            return Print(given.layers, kept, layers_every=every)
    raise LayersError("This print is too large to show layer by layer.")


# ---------------------------------------------------------------- what the app gets


def write(given: Print, out: Path) -> None:
    lines, layers = given.lines, given.layers
    low, high = (np.array([edge(lines.ends[:, [k, k + 2]]) for k in (0, 1)], dtype=np.float64) for edge in (np.min, np.max))
    unit = max(float((high - low).max()), 1.0) / 65535
    packed = np.empty(len(lines), dtype=LINE)
    packed["ends"] = np.round((lines.ends - np.tile(low, 2)) / unit).clip(0, 65535)
    packed["layer"] = lines.layer
    for name in ("width", "height"):
        packed[name] = np.round(getattr(lines, name) * 1000)  # thousandths of a millimetre
    packed["kind"], packed["filament"] = lines.kind, lines.filament

    counts = np.bincount(lines.layer, minlength=len(layers))
    supported = np.bincount(lines.layer[lines.kind == SUPPORT], minlength=len(layers)) > 0
    starts = np.cumsum(counts) - counts
    # The walls say where the object is: what surrounds it, such as its supports, reaches further.
    walls = lines.kind == WALL if (lines.kind == WALL).any() else slice(None)
    half = lines.width[walls, None] / 2
    header = {
        "layers": [
            {"z": round(layer.z, 4), "start": int(start), "count": int(count), "changes": layer.changes, "pause": layer.pause, "supports": bool(held)}
            for layer, start, count, held in zip(layers, starts, counts, supported)
        ],
        "origin": low.tolist(), "unit": unit, "lineCount": len(lines),
        "bounds": [low.tolist(), high.tolist()],
        "object": [
            [float((lines.ends[walls][:, [k, k + 2]] - half).min()) for k in (0, 1)],
            [float((lines.ends[walls][:, [k, k + 2]] + half).max()) for k in (0, 1)],
        ],
        "filaments": np.unique(lines.filament).tolist(), "kinds": np.unique(lines.kind).tolist(),
        "insideEvery": given.inside_every, "layersEvery": given.layers_every,
    }  # fmt: skip
    raw = json.dumps(header, separators=(",", ":"), allow_nan=False).encode()
    raw += b" " * (-len(raw) % 4)
    with open(out, "wb") as stream:
        stream.write(MAGIC + struct.pack("<II", VERSION, len(raw)) + raw)
        stream.write(packed.tobytes())


def convert(sliced: Path, out: Path) -> dict:
    started = time.perf_counter()
    found = read(blocks_of(sliced))
    write(found, out)
    return {"layers": len(found.layers), "lines": len(found.lines), "seconds": time.perf_counter() - started}


# ---------------------------------------------------------------- the process the app runs


def answer(line: str) -> dict | None:
    """The reply to one request line, or None when it is to quit."""
    request = {}
    try:
        request = json.loads(line)
        if request["op"] == "quit":
            return None
        if request["op"] != "layers":
            raise LayersError(f"There is no operation {request['op']!r} here.")
        return {"id": request["id"], "ok": True} | convert(Path(request["file"]), Path(request["out"]))
    except Exception as error:  # report it and keep serving
        known = isinstance(error, LayersError)
        return {
            "id": request.get("id") if isinstance(request, dict) else None, "ok": False, "trace": "",
            "error": str(error) if known else f"{type(error).__name__}: {error}", "kind": "request" if known else "internal",
        }  # fmt: skip


def main() -> None:
    def send(reply: dict) -> None:
        print(json.dumps(reply), flush=True)

    send({"ready": True, "protocol": 1})
    for line in sys.stdin:
        if (reply := answer(line)) is None:
            break
        send(reply)


if __name__ == "__main__":
    main()
