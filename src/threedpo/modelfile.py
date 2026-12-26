"""Read a model file that came from elsewhere: an STL, or a 3MF with its parts, credit and plates.

Such a file is untrusted. It is only ever read, and in memory: nothing is unpacked to disk, so a
hostile name inside a 3MF has nowhere to go. Sizes and counts are limited, and nothing found in
the file is executed or fetched.

The 3MF side follows what real downloads contain:
an object is made of parts, and only its `normal_part`s are solid. A `negative_part` is a volume
to cut away, so leaving the subtype out loses the model's holes.
"""

import io
import json
import re
import struct
import zipfile
from collections import Counter
from dataclasses import dataclass
from html.parser import HTMLParser
from pathlib import Path
from xml.etree import ElementTree

import numpy as np

MAX_FILE_BYTES = 1024**3
MAX_ENTRY_BYTES = 512 * 1024**2
MAX_UNPACKED_BYTES = 4 * 1024**3
MAX_TRIANGLES = 10_000_000
MAX_COMPONENTS = 10_000
MAX_TEXT = 20_000

CORE = "{http://schemas.microsoft.com/3dmanufacturing/core/2015/02}"
PRODUCTION = "{http://schemas.microsoft.com/3dmanufacturing/production/2015/06}"
MAIN_MODEL = "3D/3dmodel.model"
MODEL_SETTINGS = "Metadata/model_settings.config"
PROJECT_SETTINGS = "Metadata/project_settings.config"
LAYER_COMMANDS = "Metadata/custom_gcode_per_layer.xml"
UNITS_MM = {"micron": 0.001, "millimeter": 1.0, "centimeter": 10.0, "inch": 25.4, "foot": 304.8, "meter": 1000.0}

# Who made the model. User ids are in the file too, and are left there on purpose.
CREDIT_FIELDS = {
    "title": "Title",
    "designer": "Designer",
    "profile_author": "ProfileUserName",
    "licence": "License",
    "design_model_id": "DesignModelId",
    "design_profile_id": "DesignProfileId",
}


class ModelFileError(Exception):
    """The file is missing, damaged, or not something that can be used."""

    kind = "request"


@dataclass
class Part:
    subtype: str
    vertices: np.ndarray
    faces: np.ndarray
    id: str = ""  # in a 3MF


@dataclass
class ModelFile:
    objects: list[list[Part]]
    attribution: dict[str, str | None] | None = None
    description: str | None = None
    project: dict | None = None
    plate: int | None = None  # which plate the objects are from, when the file has more than one


def read_model(path: Path, plate: int | None = None) -> ModelFile:
    """Only the objects on one plate of a file with several: the first, unless `plate` says."""
    if not path.is_file():
        raise ModelFileError(f"There is no file at {path}.")
    if path.stat().st_size > MAX_FILE_BYTES:
        raise ModelFileError("The file is too large to import.")
    kind = path.suffix.lower()
    if kind == ".stl":
        if plate not in (None, 1):
            raise ModelFileError(f"There is no plate {plate}. An STL file has one.")
        return ModelFile([[Part("normal_part", *weld(stl_triangles(path)))]])
    if kind == ".3mf":
        with Archive(path) as archive:
            return _read_3mf(archive, plate)
    raise ModelFileError(f"Only STL and 3MF files can be imported, not '{kind or path.name}'.")


# ---------------------------------------------------------------- STL


def stl_triangles(path: Path) -> np.ndarray:
    """The corners of an STL's triangles, as (n, 3, 3)."""
    data = path.read_bytes()
    count = struct.unpack_from("<I", data, 80)[0] if len(data) >= 84 else 0
    if count and len(data) >= 84 + 50 * count:
        _check_count(count)
        record = np.dtype([("normal", "<f4", 3), ("corners", "<f4", (3, 3)), ("extra", "<u2")])
        soup = np.frombuffer(data, record, count, 84)["corners"]
    elif data.lstrip()[:5].lower() == b"solid":
        rows = [line.split()[1:4] for line in data.splitlines() if line.lstrip()[:6].lower() == b"vertex"]
        try:
            soup = np.array(rows, dtype=np.float64).reshape(-1, 3, 3)
        except ValueError:
            raise ModelFileError("The STL file is damaged.") from None
        _check_count(len(soup))
    else:
        raise ModelFileError("The STL file is damaged or cut short.")
    if not len(soup):
        raise ModelFileError("The STL file has no triangles.")
    return soup


def weld(soup: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
    """Loose triangles (n, 3, 3) as shared vertices and faces. Only identical corners are joined."""
    points = np.asarray(soup, dtype=np.float32).reshape(-1, 3) + 0.0  # turns -0.0 into 0.0
    if not np.isfinite(points).all():
        raise ModelFileError("The mesh has corners that are not numbers.")
    vertices, index = np.unique(points, axis=0, return_inverse=True)
    return vertices.astype(np.float64), index.reshape(-1, 3)


def _check_count(triangles: int) -> None:
    if triangles > MAX_TRIANGLES:
        raise ModelFileError(f"The model has more than {MAX_TRIANGLES:,} triangles.")


# ---------------------------------------------------------------- 3MF


def _as_the_slicer_sees(name: str) -> str:
    """Bambu Studio ignores the case of an entry's name and which way its slashes lean."""
    return name.replace("\\", "/").lower()


class Archive:
    """A 3MF opened for reading in memory, with limits on what an entry may expand to."""

    def __init__(self, path: Path):
        try:
            self.zip = zipfile.ZipFile(path)
        except (zipfile.BadZipFile, OSError):
            raise ModelFileError("The 3MF file is damaged.") from None
        if sum(entry.file_size for entry in self.zip.infolist()) > MAX_UNPACKED_BYTES:
            self.zip.close()
            raise ModelFileError("The 3MF file is too large to import.")
        self.names = set(self.zip.namelist())
        if len({_as_the_slicer_sees(name) for name in self.names}) < len(self.names):
            # The slicer could then read another entry than the one that was looked at here.
            self.zip.close()
            raise ModelFileError("The 3MF file has two parts under one name, which is refused.")
        self._documents: dict[str, ElementTree.Element] = {}

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.zip.close()

    def read(self, name: str) -> bytes:
        if name not in self.names:
            raise ModelFileError(f"The 3MF file has no {name}.")
        if self.zip.getinfo(name).file_size > MAX_ENTRY_BYTES:
            raise ModelFileError("Part of the 3MF file is too large to import.")
        try:
            return self.zip.read(name)
        except (zipfile.BadZipFile, zipfile.zlib.error, RuntimeError, NotImplementedError, EOFError):
            raise ModelFileError("The 3MF file is damaged.") from None

    def xml(self, name: str) -> ElementTree.Element:
        name = name.lstrip("/")
        if name not in self._documents:
            data = self.read(name)
            if b"<!DOCTYPE" in data or b"<!ENTITY" in data:  # no 3MF needs one, and entities can explode
                raise ModelFileError("The 3MF file contains a document type declaration, which is refused.")
            try:
                self._documents[name] = ElementTree.fromstring(data)
            except ElementTree.ParseError:
                raise ModelFileError("The 3MF file is damaged.") from None
        return self._documents[name]


def placed_objects(archive: Archive) -> list[tuple[str, int, list[Part]]]:
    """Every object of a 3MF where it is placed: its id, which copy it is, from 0, and its parts."""
    try:
        return _Geometry(archive).objects()
    except (KeyError, TypeError, ValueError, IndexError) as problem:
        raise ModelFileError(f"The 3MF file's geometry cannot be read ({type(problem).__name__}).") from None


def plate_instances(archive: Archive) -> list[set[tuple[str, int]]]:
    """For each plate of a project, from plate 1, the objects on it: each as its object's id and
    which of that object's copies it is, as `placed_objects` gives them."""
    if MODEL_SETTINGS not in archive.names:
        return []
    return [
        {(_setting(instance, "object_id"), int(_setting(instance, "instance_id") or 0)) for instance in plate.findall("model_instance")}
        for plate in archive.xml(MODEL_SETTINGS).findall("plate")
    ]


def _read_3mf(archive: Archive, plate: int | None) -> ModelFile:
    placed = placed_objects(archive)
    try:
        plates = plate_instances(archive)
    except ValueError:
        raise ModelFileError("The 3MF file's plates cannot be read.") from None
    if plate is not None and (isinstance(plate, bool) or not isinstance(plate, int) or not 1 <= plate <= max(len(plates), 1)):
        raise ModelFileError(f"There is no plate {plate}. The file has {max(len(plates), 1)}.")
    if len(plates) > 1:
        plate = plate or 1
        placed = [(object_id, copy, parts) for object_id, copy, parts in placed if (object_id, copy) in plates[plate - 1]]
        if not placed:
            raise ModelFileError(f"Plate {plate} has nothing on it to print.")
    else:
        plate = None
    objects = [parts for _, _, parts in placed]
    metadata = {m.get("name"): (m.text or "").strip() for m in archive.xml(MAIN_MODEL).findall(f"{CORE}metadata")}
    credit = {field: _clean(metadata.get(key, ""))[:500] or None for field, key in CREDIT_FIELDS.items()}
    return ModelFile(
        objects=objects,
        attribution=credit if any(credit.values()) else None,
        description=plain_text(metadata.get("Description", "")) or None,
        project=_project(archive),
        plate=plate,
    )


class _Geometry:
    """The build items of a 3MF, each as its placed parts."""

    def __init__(self, archive: Archive):
        self.archive = archive
        self.triangles = self.components = 0
        self.subtypes: dict[tuple[str, str], str] = {}
        self.by_id: dict[str, dict[str, ElementTree.Element]] = {}
        if MODEL_SETTINGS in archive.names:
            for item in archive.xml(MODEL_SETTINGS).findall("object"):
                for part in item.findall("part"):
                    self.subtypes[item.get("id"), part.get("id")] = part.get("subtype") or "normal_part"

    def objects(self) -> list[tuple[str, int, list[Part]]]:
        """Each with its object's id, and which of that object's copies it is, from 0."""
        main = self.archive.xml(MAIN_MODEL)
        placed, copies = [], Counter()
        for item in main.findall(f"{CORE}build/{CORE}item"):
            top = item.get("objectid")
            copies[top] += 1
            if item.get("printable") == "0":
                continue
            parts: list[Part] = []
            self._collect(MAIN_MODEL, top, top, _matrix(item.get("transform")), parts, depth=0)
            placed.append((top, copies[top] - 1, parts))
        return placed

    def _find(self, document: str, object_id: str) -> ElementTree.Element:
        if document not in self.by_id:
            self.by_id[document] = {o.get("id"): o for o in self.archive.xml(document).iter(f"{CORE}object")}
        return self.by_id[document][object_id]

    def _collect(self, document, object_id, top, matrix, parts, depth) -> None:
        self.components += 1
        if depth > 8 or self.components > MAX_COMPONENTS:
            raise ModelFileError("The 3MF file's objects are nested too deeply.")
        element = self._find(document, object_id)
        if element.get("type", "model") not in ("model", "solidsupport"):
            return
        mesh = element.find(f"{CORE}mesh")
        if mesh is not None:
            scale = UNITS_MM[self.archive.xml(document).get("unit", "millimeter")]
            vertices, faces = self._mesh(mesh, matrix, scale)
            parts.append(Part(self.subtypes.get((top, object_id), "normal_part"), vertices, faces, object_id))
        for component in element.iterfind(f"{CORE}components/{CORE}component"):
            inner = (component.get(f"{PRODUCTION}path") or document).lstrip("/")
            self._collect(inner, component.get("objectid"), top, matrix @ _matrix(component.get("transform")), parts, depth + 1)

    def _mesh(self, mesh, matrix, scale) -> tuple[np.ndarray, np.ndarray]:
        vertices = np.array([[float(v.get(axis)) for axis in "xyz"] for v in mesh.iterfind(f"{CORE}vertices/{CORE}vertex")])
        faces = np.array([[int(t.get(k)) for k in ("v1", "v2", "v3")] for t in mesh.iterfind(f"{CORE}triangles/{CORE}triangle")])
        self.triangles += len(faces)
        _check_count(self.triangles)
        if not len(faces) or faces.min() < 0 or faces.max() >= len(vertices):
            raise ModelFileError("The 3MF file has an empty or damaged mesh.")
        placed = (vertices @ matrix[:3, :3].T + matrix[:3, 3]) * scale
        if not np.isfinite(placed).all():
            raise ModelFileError("The mesh has corners that are not numbers.")
        if np.linalg.det(matrix[:3, :3]) < 0:  # a mirrored part is inside out until its faces are turned
            faces = faces[:, ::-1]
        return placed, faces


def _matrix(text: str | None) -> np.ndarray:
    """3MF writes 12 numbers for a row-vector matrix, so the result is transposed."""
    matrix = np.eye(4)
    if text:
        matrix[:3, :] = np.array([float(v) for v in text.split()]).reshape(4, 3).T
    return matrix


# ---------------------------------------------------------------- credit and project


def project_settings(archive: Archive) -> dict | None:
    """The slicer settings saved in a project, or None if there are none to use."""
    if PROJECT_SETTINGS not in archive.names:
        return None
    try:
        settings = json.loads(archive.read(PROJECT_SETTINGS))
    except ValueError:
        return None
    return settings if isinstance(settings, dict) else None


def _project(archive: Archive) -> dict | None:
    settings = project_settings(archive)
    if settings is None or MODEL_SETTINGS not in archive.names:
        return None
    names = settings.get("filament_settings_id")
    plates = [
        {"index": index, "name": _clean(_setting(plate, "plater_name"))[:200] or None, "objects": len(plate.findall("model_instance"))}
        for index, plate in enumerate(archive.xml(MODEL_SETTINGS).findall("plate"), 1)
    ]
    if not plates or not isinstance(names, list) or not names:
        return None
    return {
        "plates": plates,
        "filaments": [
            {"slot": slot, "name": _clean(str(name))[:200], "colour": filament_colour(settings, slot)}
            for slot, name in enumerate(names, 1)
        ],
        "layer_commands": _layer_commands(archive),
    }


def _layer_commands(archive: Archive) -> int:
    """How many times the designer put something into the print at a certain layer: G-code, a pause
    or a change of filament. The slicer adds these to what the printer is sent, so the user is
    told of them."""
    files = [name for name in archive.names if _as_the_slicer_sees(name) == LAYER_COMMANDS.lower()]
    return sum(1 for file in files for _ in archive.xml(file).iter("layer"))


def filament_colour(settings: dict, slot: int) -> str | None:
    colours = settings.get("filament_colour")
    if not isinstance(colours, list) or slot > len(colours):
        return None
    found = re.match(r"#[0-9A-Fa-f]{6}", str(colours[slot - 1]))
    return found.group(0).upper() if found else None


def _setting(element: ElementTree.Element, key: str) -> str:
    return next((m.get("value") or "" for m in element.findall("metadata") if m.get("key") == key), "")


def _clean(text: str) -> str:
    return re.sub(r"\s+", " ", "".join(c if c.isprintable() else " " for c in text)).strip()


class _TextOnly(HTMLParser):
    BREAKS = {"p", "br", "div", "li", "tr", "h1", "h2", "h3", "h4", "h5", "h6", "figure", "blockquote"}
    SILENT = {"script", "style"}

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.out: list[str] = []
        self.silent = 0

    def handle_starttag(self, tag, attrs):
        if tag in self.SILENT:
            self.silent += 1
        elif tag in self.BREAKS:
            self.out.append("\n")

    def handle_endtag(self, tag):
        if tag in self.SILENT:
            self.silent = max(0, self.silent - 1)
        elif tag in self.BREAKS:
            self.out.append("\n")

    def handle_data(self, data):
        if not self.silent:
            self.out.append(data)


def plain_text(markup: str) -> str:
    """A description's words, without markup, images or links to MakerWorld's file server."""
    parser = _TextOnly()
    parser.feed(markup)
    parser.close()
    text = re.sub(r"https?://\S*bblmw\.com\S*", "", "".join(parser.out))
    lines = (_clean(line) for line in text.splitlines())
    return "\n".join(line for line in lines if line)[:MAX_TEXT]


# ---------------------------------------------------------------- copying a project


def copy_3mf(source: Path, target: Path, replace: dict[str, bytes] | None = None) -> None:
    """Copy a 3MF without the user ids it names people by, and with some entries replaced or added."""
    replace = dict(replace or {})
    with Archive(source) as archive:
        replace[MAIN_MODEL] = _without_user_ids(replace.get(MAIN_MODEL) or archive.read(MAIN_MODEL))
        buffer = io.BytesIO()
        with zipfile.ZipFile(buffer, "w", zipfile.ZIP_DEFLATED) as copy:
            for name in dict.fromkeys([*archive.zip.namelist(), *replace]):
                copy.writestr(name, replace[name] if name in replace else archive.read(name))
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_bytes(buffer.getvalue())


def _without_user_ids(model: bytes) -> bytes:
    # Edited as text: rewriting the XML would rename the namespace prefixes that 3MF refers to by name.
    entry = rb"""<metadata\b[^>]*\bname\s*=\s*["'][^"'>]*UserId["'][^>]*?(?:/>|>[^<]*</metadata\s*>)"""
    cleaned = re.sub(entry, b"", model)
    left = [m.get("name") or "" for m in ElementTree.fromstring(cleaned).iter(f"{CORE}metadata")]
    if any(name.endswith("UserId") for name in left):
        raise ModelFileError("The user ids in the 3MF file could not be removed.")
    return cleaned
