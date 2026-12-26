"""The reader of a sliced file's G-code, against small G-code written here and one real slice."""

import json
import math
import re
import struct
import subprocess
import sys
import tomllib
import zipfile
from pathlib import Path

import numpy as np
import pytest
from conftest import REAL_STUDIO

from threedpo import layers
from threedpo.layers import BRIM, INSIDE, SUPPORT, SURFACE, TOWER, WALL, LayersError
from threedpo.worker import OPS

START = "M83\nG90\n; CHANGE_LAYER\n; Z_HEIGHT: 0.2\n; LAYER_HEIGHT: 0.2\n; FEATURE: Outer wall\n; LINE_WIDTH: 0.42\nG1 X10 Y10 Z.2\n"


def read(gcode: str, **options):
    return layers.read([gcode.encode()], **options)


def a_print(count: int, insides: int) -> str:
    """Layers of one wall each, and so many zigzags of infill."""
    text = "M83\nG90\n"
    for n in range(count):
        text += f"; CHANGE_LAYER\n; Z_HEIGHT: {0.2 * (n + 1):.2f}\n; LAYER_HEIGHT: 0.2\n; FEATURE: Outer wall\nG1 X0 Y0\nG1 X50 E1\n; FEATURE: Sparse infill\n"
        text += "".join(f"G1 X{10 + 20 * (k % 2)} Y{k + 1} E.5\n" for k in range(insides))
    return text


def sliced(path, gcode: bytes | str, name="Metadata/plate_1.gcode"):
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as archive:
        archive.writestr(name, gcode)
    return path


# ---------------------------------------------------------------- G-code


def test_only_moves_that_print_are_lines():
    found = read(START + "G1 X20 E1 ; to X99\nG0 X30 F9000\nG1 X40 E-.4\nG1 E.4\nG1 X40 Y30 E2\n").lines
    assert found.ends.tolist() == [[10, 10, 20, 10], [40, 10, 40, 30]]
    assert found.width == pytest.approx([0.42] * 2) and found.height == pytest.approx([0.2] * 2)


def test_filament_can_be_counted_from_the_start_or_from_the_last_move():
    absolute = START.replace("M83", "M82") + "G92 E0\nG1 X20 E1\nG1 X30 E1\nG1 X40 E1.5\nG92 E0\nG1 X50 E.2\n"
    assert read(absolute).lines.ends[:, [0, 2]].tolist() == [[10, 20], [30, 50]], "the pieces from 30 on are one line"


def test_places_can_be_relative_and_be_named_anew():
    found = read(START + "G91\nG1 X5 E1\nG1 Y5 E1\nG90\nG92 X0 Y0\nG1 X-1.5 E1\n").lines
    assert found.ends.tolist() == [[10, 10, 15, 10], [15, 10, 15, 15], [0, 0, -1.5, 0]]


@pytest.mark.parametrize("code, sweep", [("G3", math.pi / 2), ("G2", 3 * math.pi / 2)])
def test_an_arc_is_followed(code, sweep):
    # From (20, 10) to (10, 20) around (10, 10).
    found = read(START + f"G1 X20 Y10\n{code} X10 Y20 I-10 J0 E1\n").lines
    assert found.ends[0, :2].tolist() == [20, 10] and found.ends[-1, 2:].tolist() == [10, 20]
    assert (found.ends[1:, :2] == found.ends[:-1, 2:]).all()
    corners = np.hypot(*(found.ends[:, 2:] - 10).T)
    middles = np.hypot(*((found.ends[:, :2] + found.ends[:, 2:]) / 2 - 10).T)
    assert corners == pytest.approx(10, abs=1e-3) and middles == pytest.approx(10, abs=0.05)
    assert np.hypot(*(found.ends[:, 2:] - found.ends[:, :2]).T).sum() == pytest.approx(10 * sweep, rel=1e-3)


@pytest.mark.parametrize("code", ["G2", "G3"])
def test_an_arc_that_ends_where_it_starts_is_a_circle(code):
    found = read(START + f"{code} X10 Y10 I5 J0 E1\n").lines
    assert np.hypot(*(found.ends[:, 2:] - [15, 10]).T) == pytest.approx(5, abs=1e-3)
    assert np.hypot(*(found.ends[:, 2:] - found.ends[:, :2]).T).sum() == pytest.approx(10 * math.pi, rel=1e-3)


def test_layers_have_their_height_and_what_changes_in_them():
    text = (
        "M83\nG90\nT0\n; FEATURE: Custom\nG1 X5 E9\n; CHANGE_LAYER\n; Z_HEIGHT: 0.2\n; FEATURE: Support\nG1 X10 E1\n"
        "; CHANGE_LAYER\n; Z_HEIGHT: 0.36\n; LAYER_HEIGHT: 0.16\n; FEATURE: Outer wall\nG1 X20 E1\n"
        "; FilamentChangeGCodeStart\n  T1\nT1000\nT255\n  G1 X90 E5\n; FilamentChangeGCodeEnd\n"
        "; FEATURE: Prime tower\nG1 X30 E1\n; CHANGE_LAYER\n; Z_HEIGHT: 0.52\nM400 U1\n; FEATURE: Outer wall\nG1 X40 E1\n"
    )
    found = read(text)
    assert [(layer.z, layer.changes, layer.pause) for layer in found.layers] == [(0.2, [], False), (0.36, [2], False), (0.52, [], True)]
    assert found.lines.kind.tolist() == [SUPPORT, WALL, TOWER, WALL] and found.lines.filament.tolist() == [1, 1, 2, 2]
    assert found.lines.layer.tolist() == [0, 1, 1, 2] and found.lines.height == pytest.approx([0.2, 0.16, 0.16, 0.16])


@pytest.mark.parametrize(
    "feature, kind",
    [("Inner wall", INSIDE), ("Top surface", SURFACE), ("Support interface", SUPPORT), ("Brim", BRIM), ("Something new", SURFACE)],
)
def test_kinds(feature, kind):
    assert read(START + f"; FEATURE: {feature}\nG1 X20 E1\n").lines.kind.tolist() == [kind]


def test_it_does_not_matter_where_a_block_ends():
    text = (a_print(6, 9) + "T1\n; CHANGE_LAYER\n; Z_HEIGHT: 1.4\nG2 X40 Y9 I5 J5 E1\n").encode()
    whole = layers.read([text])
    rows = text.splitlines(keepends=True)
    for size in (1, 7, 40):
        parts = layers.read([b"".join(rows[at : at + size]) for at in range(0, len(rows), size)])
        assert parts.layers == whole.layers
        length = [np.hypot(*(found.lines.ends[:, 2:] - found.lines.ends[:, :2]).T).sum() for found in (parts, whole)]
        assert length[0] == pytest.approx(length[1])


def test_corners_nobody_could_see_are_left_out():
    turns = "".join(f"G1 X{10 + 10 * math.sin(a / 500):.4f} Y{20 - 10 * math.cos(a / 500):.4f} E.01\n" for a in range(1, 1571))
    found = read(START + turns).lines
    assert len(found) < 200
    assert np.hypot(found.ends[:, 2] - 10, found.ends[:, 3] - 20) == pytest.approx(10, abs=0.02)


# ---------------------------------------------------------------- too much of it


def test_the_insides_go_first_and_it_is_said():
    text = a_print(30, 20)
    assert (whole := read(text)).inside_every == 1 and len(whole.lines) == 30 * 21
    some = read(text, most=30 + 20 * 10)
    assert (some.inside_every, some.layers_every) == (3, 1) and len(some.layers) == 30
    assert np.bincount(some.lines.layer).tolist() == [21, 1, 1] * 10


def test_then_whole_layers_go_and_the_others_stand_in_for_them():
    few = read(a_print(30, 20), most=70)
    assert (few.inside_every, few.layers_every) == (1, 10) and len(few.layers) == 30
    assert set(few.lines.layer.tolist()) == {0, 10, 20} and few.lines.height == pytest.approx([2.0] * 63)


@pytest.mark.parametrize(
    "text, said",
    [
        ("G1 X10 E1\n", "no layers"),
        (START + "G1 X5000 E1\n", "no printer reaches"),
        (START + "G1 X9999999999999999999999999999 E1\n", "no printer reaches"),
        (START + "G2 X20 I9999999 J1 E1\nG1 X-2000 E1\n", "no printer reaches"),
        (START + "G1 X20 E1\n" + "; CHANGE_LAYER\n" * layers.MOST_LAYERS, "too many layers"),
    ],
)
def test_what_cannot_be_a_print_is_refused(text, said):
    with pytest.raises(LayersError, match=said):
        read(text)


def test_sizes_that_make_no_sense_are_not_taken():
    odd = "; LINE_WIDTH: nan\n; LAYER_HEIGHT: inf\n; Z_HEIGHT: 1e99\nT64\nT99999\n; LINE_WIDTH: -3\n; LAYER_HEIGHT:\nG1 X20 E1\nG1 X-- Y.. E\nG1 X30 Y10 E1\n"
    found = read(START + odd)
    assert found.lines.width == pytest.approx([0.42] * len(found.lines)) and found.layers[0].z == 0.2
    assert set(found.lines.filament.tolist()) == {1}


def test_the_file_is_not_trusted(tmp_path, monkeypatch):
    def refused(path, said):
        with pytest.raises(LayersError, match=said):
            layers.convert(path, tmp_path / "out.pklr")

    plain = tmp_path / "plain.3mf"
    plain.write_bytes(b"not an archive")
    refused(plain, "could not be read")
    refused(tmp_path / "missing.3mf", "could not be read")
    refused(sliced(tmp_path / "none.3mf", "G1 X1 E1\n", "Metadata/other.gcode"), "no print in it")
    monkeypatch.setattr(layers, "BLOCK", 1000)
    refused(sliced(tmp_path / "one-line.3mf", bytes(5000)), "not G-code")
    monkeypatch.setattr(layers, "MOST_BYTES", 5000)
    refused(sliced(tmp_path / "long.3mf", a_print(100, 10)), "too large")
    cut = sliced(tmp_path / "cut.3mf", a_print(20, 3))
    cut.write_bytes(cut.read_bytes().replace(b"PK\x01\x02", b"PK\x09\x09"))
    refused(cut, "could not be read")
    assert not (tmp_path / "out.pklr").exists()


# ---------------------------------------------------------------- the file the app gets


def unpacked(path):
    raw = path.read_bytes()
    magic, version, length = struct.unpack_from("<4sII", raw)
    header = json.loads(raw[12 : 12 + length])
    assert (magic, version, length % 4) == (b"PKLR", 1, 0)
    return header, np.frombuffer(raw, dtype=layers.LINE, offset=12 + length)


def test_the_file_says_what_was_read(tmp_path):
    text = a_print(3, 4) + "; FEATURE: Support\nG1 X100 Y100\nG1 X120 E1\nT2\n"
    reply = layers.convert(sliced(tmp_path / "a.3mf", text), tmp_path / "a.pklr")
    assert reply["layers"] == 3 and reply["lines"] == 16
    header, rows = unpacked(tmp_path / "a.pklr")
    assert [(layer["start"], layer["count"], layer["supports"], layer["changes"]) for layer in header["layers"]] == [
        (0, 5, False, []), (5, 5, False, []), (10, 6, True, [3]),
    ]  # fmt: skip
    assert header["bounds"] == [[0, 0], [120, 100]] and header["lineCount"] == len(rows) == 16
    assert np.array(header["object"]) == pytest.approx(np.array([[-0.21, -0.21], [50.21, 0.21]]))
    assert np.array(header["origin"] * 2) + rows["ends"][-1] * header["unit"] == pytest.approx([100, 100, 120, 100], abs=0.002)
    assert rows["width"][0] == 420 and rows["height"][0] == 200 and rows["layer"].tolist() == [0] * 5 + [1] * 5 + [2] * 6
    assert header["kinds"] == [WALL, INSIDE, SUPPORT] and header["filaments"] == [1]


def test_the_process_answers_and_goes_on_after_an_error(tmp_path):
    good = sliced(tmp_path / "a.3mf", a_print(3, 4))
    requests = [
        {"id": 1, "op": "layers", "file": str(tmp_path / "none.3mf"), "out": str(tmp_path / "a.pklr")},
        {"id": 2, "op": "slice"},
        {"id": 3, "op": "layers"},
        {"id": 4, "op": "layers", "file": str(good), "out": str(tmp_path / "a.pklr")},
        {"op": "quit"},
        {"id": 5, "op": "layers"},
    ]
    done = subprocess.run(
        [sys.executable, "-I", "-m", "threedpo.layers"], input="\n".join(map(json.dumps, requests)), capture_output=True, text=True, timeout=60
    )
    ready, *replies = map(json.loads, done.stdout.splitlines())
    assert ready == {"ready": True, "protocol": 1} and done.returncode == 0
    assert [(reply["id"], reply["ok"], reply.get("kind")) for reply in replies] == [
        (1, False, "request"), (2, False, "request"), (3, False, "internal"), (4, True, None),
    ]  # fmt: skip
    assert layers.answer("[1]")["ok"] is False and layers.answer("no")["ok"] is False


# ---------------------------------------------------------------- a real slice


def slowly(gcode: str) -> dict[tuple[int, int, int], float]:
    """How far is printed of each kind, in each filament, in each layer: read one line at a time, with no
    arithmetic in common with the reader."""
    at, kind, filament, layer, changing = {"X": 0.0, "Y": 0.0}, None, 1, -1, False
    found: dict[tuple[int, int, int], float] = {}
    for line in map(str.strip, gcode.splitlines()):
        if line == "; CHANGE_LAYER":
            layer += 1
        elif line.startswith("; FEATURE: "):
            kind = layers.FEATURES.get(line[11:].encode(), SURFACE)
        elif line.startswith("; FilamentChangeGCode"):
            changing = line.endswith("Start")
        elif (tool := re.match(r"T(\d+)", line)) and int(tool[1]) < 64:
            filament = int(tool[1]) + 1
        elif move := re.match(r"G([0-3]) ", line):
            words = {word[0]: float(word[1:]) for word in line.split(";")[0].split()[1:]}
            to = {axis: words.get(axis, at[axis]) for axis in "XY"}
            length = math.dist(at.values(), to.values())
            if move[1] in "23" and length:
                middle = at["X"] + words.get("I", 0), at["Y"] + words.get("J", 0)
                begin, end = (math.atan2(p["Y"] - middle[1], p["X"] - middle[0]) for p in (at, to))
                turn = (end - begin if move[1] == "3" else begin - end) % (2 * math.pi)
                length = turn * math.dist(middle, at.values())
            if words.get("E", 0) > 0 and length and layer >= 0 and kind != layers.UNSEEN and not changing:
                found[layer, kind, filament] = found.get((layer, kind, filament), 0) + length
            at = to
    return found


TEE = """from build123d import *

with BuildPart() as stem:
    Cylinder(6, 14, align=(Align.CENTER, Align.CENTER, Align.MIN))
with BuildPart() as top:
    with Locations((0, 0, 14)):
        Cylinder(16, 2, align=(Align.CENTER, Align.CENTER, Align.MIN))
stem.part.label, stem.part.color = "stem", Color("white")
top.part.label, top.part.color = "top", Color("black")
part = Compound(children=[stem.part, top.part])
"""


@pytest.mark.skipif(not REAL_STUDIO.exists(), reason="Bambu Studio is not installed")
def test_a_real_slice_is_read_as_a_slow_and_simple_reader_reads_it(tmp_path):
    folder = tmp_path / "designs" / "tee"
    folder.mkdir(parents=True)
    (folder / "part.py").write_text(TEE)
    settings = tomllib.loads((Path(__file__).parent.parent / "printer.toml").read_text())
    settings["defaults"]["supports"] = "tree"
    (tmp_path / "printer.toml").write_text(
        "".join(f"[{name}]\n" + "".join(f"{key} = {json.dumps(value)}\n" for key, value in table.items()) for name, table in settings.items())
    )
    place = {"workdir": str(tmp_path), "name": "tee"}
    OPS["full"](place | {"mesh_out": str(tmp_path / "tee.pkvm")})
    reply = OPS["slice"](place | {"copies": 2})
    found = layers.read(layers.blocks_of(Path(reply["file"])))
    assert len(found.layers) == reply["layers"] and found.layers[-1].z == pytest.approx(16)
    assert sum(len(layer.changes) for layer in found.layers) == reply["filament_changes"] > 0

    with zipfile.ZipFile(reply["file"]) as archive:
        gcode = archive.read("Metadata/plate_1.gcode").decode()
    assert re.search(r"^G[23] .*E\.?\d", gcode, re.M), "it has arcs that print"
    expected, lines = slowly(gcode), found.lines
    assert {SUPPORT, TOWER, WALL, INSIDE, SURFACE} <= {kind for _, kind, _ in expected}
    lengths: dict[tuple[int, int, int], float] = {}
    for key, length in zip(
        zip(lines.layer.tolist(), lines.kind.tolist(), lines.filament.tolist()), np.hypot(*(lines.ends[:, 2:] - lines.ends[:, :2]).T).tolist()
    ):
        lengths[key] = lengths.get(key, 0) + length
    assert lengths.keys() == expected.keys()
    assert max(abs(lengths[key] - length) / (length + 1) for key, length in expected.items()) < 0.02
    # The two copies are apart by more than either is wide.
    walls = lines.ends[(lines.kind == WALL) & (lines.layer == len(found.layers) - 1)]
    assert max(np.ptp(walls[:, 0]), np.ptp(walls[:, 1])) > 60
