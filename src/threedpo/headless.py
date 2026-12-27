"""Start Bambu Studio's program without its icon appearing in the Dock.

Slicing itself needs no display. But when the file it slices holds no pictures of the plate, the
program draws them for the sliced file, and for that it becomes an ordinary app for a moment: an icon
comes and goes in the Dock. Given a project that already holds the pictures it uses those and
never becomes an app. So a model is put in such a project first, and a project without pictures is
given them.

This relies on what the program does today (02.09.02.62) and not on anything it promises. When it
does something else the slice still works, with the icon, and `slicer.log` says so.
"""

import json
import math
import os
import plistlib
import subprocess
import zipfile
from collections.abc import Sequence
from dataclasses import dataclass
from pathlib import Path
from xml.etree import ElementTree
from xml.sax.saxutils import quoteattr

import numpy as np

from . import copies, pictures
from .config import Config, too_many_filaments
from .design import bed_size
from .modelfile import MAIN_MODEL, MODEL_SETTINGS, PROJECT_SETTINGS, Archive, ModelFileError, filament_colour, placed_objects, stl_triangles, weld

TIMEOUT_SECONDS = 600
LOG_NAME = "slicer.log"
# What Bambu Studio colours a filament when nobody has said what colour it is.
USUAL_COLOUR = "#00AE42"
# Return codes from before slicing starts, such as for a project it cannot read. No result at all
# counts as -1.
UNREAD = range(-25, 0)

ABOUT_A_PRESET = {
    "type", "inherits", "instantiation", "setting_id", "filament_id", "description", "compatible_printers", "compatible_prints",
}  # fmt: skip


class TooManyFilaments(Exception):
    """A slice was asked for with more filaments than the printer can change between. Whoever
    slices says so first, in their own words; this is the last place it can be stopped."""


class ShowsIcon(Exception):
    """Why this slice cannot be kept out of the Dock."""


def start_log(out_dir: Path) -> None:
    (out_dir / LOG_NAME).write_text("")


def run(config: Config, out_dir: Path, *arguments: str) -> None:
    """Run the slicer and wait for it. What it says is added to `slicer.log`. Raises
    `subprocess.TimeoutExpired` if it takes too long, and `TooManyFilaments` before it starts if
    it is given more filaments than the printer has AMS slots for."""
    loaded = next((arguments[i + 1] for i, argument in enumerate(arguments[:-1]) if argument == "--load-filaments"), "")
    if problem := too_many_filaments(len(loaded.split(";")) if loaded else 0, config.ams_slots):
        raise TooManyFilaments(problem)
    home = config.state_dir / "slicer-home"
    home.mkdir(parents=True, exist_ok=True)
    with (out_dir / LOG_NAME).open("a") as stream:
        process = subprocess.Popen(
            [str(config.slicer_binary), "--debug", "2", *arguments],
            stdout=stream,
            stderr=subprocess.STDOUT,
            env=os.environ | {"CFFIXED_USER_HOME": str(home)},
            cwd=out_dir,
        )
        note(out_dir, f"Bambu Studio runs as process {process.pid}.")
        try:
            process.wait(TIMEOUT_SECONDS)
        except BaseException:
            process.kill()
            process.wait()
            raise


def note(out_dir: Path, text: str) -> None:
    with (out_dir / LOG_NAME).open("a") as log:
        log.write(f"[3-DPO] {text}\n")


def result_of(out_dir: Path) -> dict | None:
    """What the slicer reported, or None if it stopped before it reported anything."""
    try:
        return json.loads((out_dir / "result.json").read_text())
    except (FileNotFoundError, ValueError):
        return None


def check_pictures(out_dir: Path, project: Path, sliced: Path, plate: int) -> None:
    """Say so in the log if the sliced file does not have the project's own pictures: Bambu Studio
    then drew them itself."""
    try:
        with Archive(project) as given, zipfile.ZipFile(sliced) as made:
            settings = given.xml(MODEL_SETTINGS).findall("plate")[plate - 1]
            kept = given.read(_value(settings, "top_file")) == made.read(pictures.file_names(plate)["top_file"])
    except (ModelFileError, KeyError, IndexError, zipfile.BadZipFile):
        kept = False
    if not kept:
        note(out_dir, "Bambu Studio did not use the pictures it was given and drew its own, so its icon was in the Dock.")


# ---------------------------------------------------------------- a model


def project_around(config: Config, model: Path, placed: Path, target: Path, presets: dict[str, dict], may_turn: bool = False) -> Path:
    """Write a project with the model where it was `placed` on the bed, and pictures of it there.

    Finding it a place, Bambu Studio also turns some objects, mostly round or slanted ones. Unless it
    `may_turn`, the model is printed the way it was modeled all the same, as copies and designs in
    several colours are: the app shows it that way, and lays the print's layers over it."""
    if presets["process"].get("timelapse_type") == "1":
        raise ShowsIcon("a smooth timelapse needs a tower, which it leaves out of a project with one filament")
    try:
        own, there = stl_triangles(model), stl_triangles(placed)
        place = np.round(_middle(there), 4)
        # The slicer's choices, such as where a wall starts, hang on the last digits, and placing a
        # model changes those. So unless it was turned it goes in as it was, and is sliced to the
        # same moves as a model given by itself.
        turned = own.shape != there.shape or np.abs((there - _middle(there)) - (own - _middle(own))).max() > 0.001
        if turned and not may_turn and (kept := _place_unturned(np.ptp(own, axis=(0, 1)), place, presets["machine"])) is not None:
            turned, place = False, kept
        vertices, faces = weld(there if turned else own)
    except (ModelFileError, OSError) as problem:
        raise ShowsIcon(f"the model could not be read ({problem})") from None
    vertices = vertices - (place if turned else _middle(own))
    solid = Solid(model.name, vertices, faces, slot=1)
    return write_project(config, [Placed(model.name, [solid], [place])], target, presets, [presets["filament"]], [usual_colour(presets["filament"])])


def _place_unturned(size: np.ndarray, place: np.ndarray, machine: dict) -> np.ndarray | None:
    """Where a model that Bambu Studio turned can stand the way it was modeled: in the same place, or else
    where a copy would, or nowhere if it fits on the bed only when it is turned."""
    room = copies.Room.of(machine, edge=0, around=0)
    for x, y in (place[:2], copies.lay_out(room, size, 1).places[0]):
        if room.holds(size, (x, y)):
            return np.array([x, y, place[2]])
    return None


@dataclass
class Solid:
    """One part of the object in a project, in mm from the middle of the object's underside."""

    name: str
    vertices: np.ndarray
    faces: np.ndarray
    slot: int  # the filament it is printed in, from 1


@dataclass
class Placed:
    """One object in a project: its parts, and each place on the bed where one of it stands."""

    name: str
    solids: list[Solid]
    places: Sequence[np.ndarray]


def solids_of(bodies: list[tuple[str, tuple[np.ndarray, np.ndarray], int]]) -> list[Solid]:
    """The bodies of a design in several colours, each given by its name, its mesh and its filament's
    slot. They stay where they are to one another."""
    meshes = [mesh for _, mesh, _ in bodies]
    middle = _middle(np.concatenate([vertices for vertices, _ in meshes])[:, None])
    return [Solid(name, vertices - middle, faces, slot) for (name, _, slot), (vertices, faces) in zip(bodies, meshes)]


def middle_of(placed: Path) -> np.ndarray:
    """Where a model that Bambu Studio placed stands: the middle of its underside."""
    return np.round(_middle(stl_triangles(placed)), 4)


def tower_in(settings: Path) -> dict[str, list[str]]:
    """Where Bambu Studio put the prime tower, from the settings it exported."""
    exported = json.loads(settings.read_text())
    return {key: exported[key] for key in ("wipe_tower_x", "wipe_tower_y") if key in exported}


def write_project(
    config: Config,
    objects: list[Placed],
    target: Path,
    presets: dict[str, dict],
    filaments: list[dict],
    colours: list[str],
    tower: dict[str, list[str]] | None = None,
) -> Path:
    """Write a project with these objects, each standing at each of its places on the bed, and pictures
    of them there. An object's solids are its parts, each in its own filament, which is how Bambu Studio
    itself saves an object in several colours. `tower` is where the prime tower goes, as `tower_in` has
    it. The tower itself and what is flushed at each change are left to Bambu Studio."""
    standing = [(placed, place) for placed in objects for place in placed.places]
    shapes = [
        pictures.Shape((solid.vertices + place)[solid.faces], colours[solid.slot - 1], number=number, slot=solid.slot)
        for number, (placed, place) in enumerate(standing, 1)
        for solid in placed.solids
    ]
    images = pictures.draw(shapes, bed_size(presets["machine"])[:2])
    names = pictures.file_names(1)
    target.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(target, "w", zipfile.ZIP_STORED) as archive:
        archive.writestr("[Content_Types].xml", CONTENT_TYPES)
        archive.writestr("_rels/.rels", RELATIONSHIPS)
        archive.writestr(MAIN_MODEL, _model_xml(_version(config), objects))
        archive.writestr(MODEL_SETTINGS, _settings_xml(objects, names))
        archive.writestr(PROJECT_SETTINGS, json.dumps(_project_settings(presets, filaments, colours) | (tower or {})))
        for key, name in names.items():
            archive.writestr(name, images[key])
    return target


def _middle(corners: np.ndarray) -> np.ndarray:
    """The middle of the underside of a model."""
    low, high = corners.min(axis=(0, 1)).astype(np.float64), corners.max(axis=(0, 1)).astype(np.float64)
    return np.array([*(low + high)[:2] / 2, low[2]])


def _version(config: Config) -> str:
    """A project says which Bambu Studio made it, and one that is not from this version is changed
    as it is read, or refused if it is newer."""
    try:
        with (config.bambu_studio / "Contents/Info.plist").open("rb") as file:
            return plistlib.load(file)["CFBundleShortVersionString"]
    except (OSError, KeyError, plistlib.InvalidFileException):
        raise ShowsIcon("Bambu Studio's version could not be read") from None


def _project_settings(presets: dict[str, dict], filaments: list[dict], colours: list[str]) -> dict:
    """The settings the model is to be sliced with, as a project has them: all in one. Bambu Studio
    is given the presets as well, and those win, but it stops if a project has no settings."""
    first, *others = filaments
    joined = {**presets["machine"], **presets["process"], **first}
    for other in others:  # a project has the values of all its filaments in one list, end to end
        joined |= {key: joined[key] + other.get(key, value) for key, value in first.items() if isinstance(value, list)}
    joined = {key: value for key, value in joined.items() if key not in ABOUT_A_PRESET}
    return joined | {
        "name": "project_settings",
        "from": "project",
        "printer_settings_id": presets["machine"]["name"],
        "print_settings_id": presets["process"]["name"],
        "filament_settings_id": [filament["name"] for filament in filaments],
        "filament_colour": colours,
        # Which filament each value in a list is for.
        "filament_self_index": [
            str(slot) for slot, filament in enumerate(filaments, 1) for _ in filament.get("filament_extruder_variant", [""])
        ],
    }


def usual_colour(filament: dict) -> str:
    """The colour of a filament that nobody has given one."""
    return filament_colour({"filament_colour": filament.get("default_filament_colour")}, 1) or USUAL_COLOUR


CONTENT_TYPES = (
    '<?xml version="1.0" encoding="UTF-8"?>\n<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
    '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
    '<Default Extension="model" ContentType="application/vnd.ms-package.3dmanufacturing-3dmodel+xml"/>'
    '<Default Extension="png" ContentType="image/png"/></Types>'
)
RELATIONSHIPS = (
    '<?xml version="1.0" encoding="UTF-8"?>\n<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
    f'<Relationship Target="/{MAIN_MODEL}" Id="rel-1" Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/></Relationships>'
)


def _numbered(objects: list[Placed]) -> list[tuple[int, Placed]]:
    """Each object with the number of its first part in the project. Its other parts follow, and then
    the object as a whole."""
    first, found = 1, []
    for placed in objects:
        found.append((first, placed))
        first += len(placed.solids) + 1
    return found


def _model_xml(version: str, objects: list[Placed]) -> str:
    resources, items = [], []
    for first, placed in _numbered(objects):
        whole = first + len(placed.solids)
        resources += [f'<object id="{number}" type="model">{_mesh_xml(solid)}</object>' for number, solid in enumerate(placed.solids, first)]
        components = "".join(f'<component objectid="{number}"/>' for number in range(first, whole))
        resources.append(f'<object id="{whole}" type="model"><components>{components}</components></object>')
        items += [f'<item objectid="{whole}" transform="1 0 0 0 1 0 0 0 1 {x} {y} {z}" printable="1"/>' for x, y, z in (place.tolist() for place in placed.places)]
    return (
        '<?xml version="1.0" encoding="UTF-8"?>\n<model unit="millimeter" xml:lang="en-US" '
        'xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02" '
        'xmlns:BambuStudio="http://schemas.bambulab.com/package/2021">'
        f'<metadata name="Application">BambuStudio-{version}</metadata><metadata name="BambuStudio:3mfVersion">1</metadata>'
        f"<resources>{''.join(resources)}</resources>"
        f"<build>{''.join(items)}</build></model>"
    )


def _mesh_xml(solid: Solid) -> str:
    corners = "".join([f'<vertex x="{x:.9g}" y="{y:.9g}" z="{z:.9g}"/>' for x, y, z in solid.vertices.tolist()])
    triangles = "".join([f'<triangle v1="{a}" v2="{b}" v3="{c}"/>' for a, b, c in solid.faces.tolist()])
    return f"<mesh><vertices>{corners}</vertices><triangles>{triangles}</triangles></mesh>"


def _settings_xml(objects: list[Placed], names: dict[str, str]) -> str:
    def values(**pairs) -> str:
        return "".join(f'<metadata key="{key}" value={quoteattr(str(value))}/>' for key, value in pairs.items())

    described, standing, number = [], [], 0
    for first, placed in _numbered(objects):
        whole = first + len(placed.solids)
        # A part without a filament of its own is in its object's.
        parts = "".join(
            f'<part id="{part}" subtype="normal_part">{values(name=solid.name, **({"extruder": solid.slot} if len(placed.solids) > 1 else {}))}</part>'
            for part, solid in enumerate(placed.solids, first)
        )
        described.append(f'<object id="{whole}">{values(name=placed.name, extruder=placed.solids[0].slot)}{parts}</object>')
        # Each one standing on the bed has the number its pictures give it, by which the printer can skip it.
        for instance in range(len(placed.places)):
            number += 1
            standing.append(f"<model_instance>{values(object_id=whole, instance_id=instance, identify_id=number)}</model_instance>")
    return (
        '<?xml version="1.0" encoding="UTF-8"?>\n<config>'
        f"{''.join(described)}"
        f'<plate>{values(plater_id=1, plater_name="", locked="false", **names)}'
        f"{''.join(standing)}</plate></config>"
    )


# ---------------------------------------------------------------- a project


def missing_pictures(project: Path, plate: int, settings: dict, designed_for: tuple, bed: tuple) -> dict[str, bytes]:
    """What to put in a project so that it has pictures of the plate: nothing if it has them, as one
    saved by Bambu Studio does. Its parts are drawn in the colours of their filaments. Colour painted
    on a part is not, and neither are the volumes that are cut away, which Bambu Studio leaves out too."""
    with Archive(project) as archive:
        config = archive.xml(MODEL_SETTINGS)
        plates = config.findall("plate")
        wanted = plates[plate - 1]
        missing = {key: name for key, name in pictures.file_names(plate).items() if _value(wanted, key).lstrip("/") not in archive.names}
        if not missing:
            return {}
        shapes = _shapes_on(archive, config, wanted, settings, corner_of(plate, len(plates), designed_for))
    if not shapes:
        raise ShowsIcon(f"there is nothing on plate {plate} to draw")
    images = pictures.draw(shapes, bed[:2])
    for key, name in missing.items():
        for old in [entry for entry in wanted.findall("metadata") if entry.get("key") == key]:
            wanted.remove(old)
        wanted.insert(0, ElementTree.Element("metadata", key=key, value=name))
    files = {name: images[key] for key, name in missing.items()}
    return files | {MODEL_SETTINGS: ElementTree.tostring(config, encoding="UTF-8", xml_declaration=True)}


def corner_of(plate: int, plates: int, designed_for: tuple) -> tuple[float, float]:
    """Where a plate's front left corner is in a project, whose plates are laid out in rows, 1.2 beds
    apart, by the size of the bed it was made for."""
    row, column = divmod(plate - 1, math.ceil(math.sqrt(plates)))
    return column * 1.2 * designed_for[0], -row * 1.2 * designed_for[1]


def _shapes_on(archive: Archive, config, wanted, settings: dict, corner: tuple[float, float]) -> list[pictures.Shape]:
    numbers = {
        (_value(instance, "object_id"), int(_value(instance, "instance_id") or 0)): int(_value(instance, "identify_id") or 0)
        for instance in wanted.findall("model_instance")
    }
    slots = {}
    for item in config.findall("object"):
        for part in item.findall("part"):
            slots[item.get("id"), part.get("id")] = int(_value(part, "extruder") or 0) or int(_value(item, "extruder") or 0) or 1
    shapes = []
    for object_id, instance, parts in placed_objects(archive):
        if (object_id, instance) not in numbers:
            continue
        for part in parts:
            if part.subtype == "normal_part":
                slot = slots.get((object_id, part.id), 1)
                corners = part.vertices[part.faces] - [*corner, 0]
                shapes.append(pictures.Shape(corners, filament_colour(settings, slot) or "#FFFFFF", numbers[object_id, instance], slot))
    return shapes


def _value(element, key: str) -> str:
    return next((entry.get("value") or "" for entry in element.findall("metadata") if entry.get("key") == key), "")
