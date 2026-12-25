"""Write model files for the tests, all from meshes made here.

    uv run python tests/model_files.py FOLDER

No file from MakerWorld or anywhere else is used or needed. The 3MF files are laid out the way
Bambu Studio lays them out: one object per item on a plate, its parts in a file of their own.

    knob.stl      one closed solid with a blind bore
    knob.3mf      the same knob with its bore as a `negative_part`, and metadata to credit it by
    project.3mf   two plates, two filaments, set up for an X1 Carbon with settings of its own
    commands.3mf  one plate, set up the same way, with a printer command added at one layer
"""

import json
import sys
import zipfile
from dataclasses import dataclass, field
from pathlib import Path
from xml.sax.saxutils import escape, quoteattr

import manifold3d as m3d
import numpy as np

KNOB_RADIUS, KNOB_HEIGHT = 15.0, 20.0
BORE_RADIUS, BORE_DEPTH = 4.0, 12.0
SEGMENTS = 128

# Invented. The user ids and the image link are here so that tests can show they are dropped.
CREDIT = {
    "Title": "Test Knob & Dial",
    "Designer": "Generated Designer",
    "DesignerUserId": "1000000001",
    "ProfileUserName": "Generated Profile Author",
    "ProfileUserId": "1000000002",
    "License": "BY-NC-ND",
    "DesignModelId": "TEST0123456789",
    "DesignProfileId": "42",
    "Description": '<p>A knob.</p><p>Fits an <b>8 mm</b> shaft.<img src="https://example.invalid/x.png"/></p>'
    "<script>alert(1)</script>",
}

DESIGNER_MACHINE = "Bambu Lab X1 Carbon 0.4 nozzle"
DESIGNER_PROCESS = "0.20mm Standard @BBL X1C"
DESIGNER_FILAMENTS = ["Bambu PLA Basic @BBL X1C", "Bambu PLA Matte @BBL X1C"]
DESIGNER_COLOURS = ["#FF0000", "#0000FF"]
DESIGNER_FLUSH = "280"  # mm³ flushed at each change of filament
# What the designer changed from the stock process. Slicing "as designed" has to keep these.
DESIGNER_CHANGES = {"wall_loops": "5", "sparse_infill_density": "37%"}
BED = 256.0


@dataclass
class Part:
    solid: m3d.Manifold
    subtype: str = "normal_part"
    slot: int = 1


@dataclass
class Item:
    """One object on a plate, at a place on that plate."""

    name: str
    parts: list[Part]
    plate: int = 1
    at: tuple[float, float] = (128.0, 128.0)


@dataclass
class Project:
    items: list[Item]
    metadata: dict[str, str] = field(default_factory=dict)
    plates: list[str] = field(default_factory=lambda: [""])
    settings: dict | None = None
    layer_commands: list[tuple[int, float, str]] = field(default_factory=list)  # plate, height in mm, G-code


def knob_body() -> m3d.Manifold:
    return m3d.Manifold.cylinder(KNOB_HEIGHT, KNOB_RADIUS, KNOB_RADIUS, SEGMENTS)


def bore() -> m3d.Manifold:
    """A cutter for a blind bore from the top, standing 1 mm proud."""
    cutter = m3d.Manifold.cylinder(BORE_DEPTH + 1, BORE_RADIUS, BORE_RADIUS, SEGMENTS)
    return cutter.translate((0, 0, KNOB_HEIGHT - BORE_DEPTH))


def box(x, y, z) -> m3d.Manifold:
    return m3d.Manifold.cube((x, y, z)).translate((-x / 2, -y / 2, 0))


def triangles(solid: m3d.Manifold) -> np.ndarray:
    mesh = solid.to_mesh()
    return np.asarray(mesh.vert_properties)[:, :3][np.asarray(mesh.tri_verts)]


def write_stl(path: Path, soup: np.ndarray) -> Path:
    record = np.zeros(len(soup), dtype=[("n", "<f4", 3), ("v", "<f4", (3, 3)), ("a", "<u2")])
    record["v"] = soup
    path.write_bytes(b"generated for tests".ljust(80) + np.uint32(len(soup)).tobytes() + record.tobytes())
    return path


def _mesh_xml(object_id: int, solid: m3d.Manifold) -> str:
    mesh = solid.to_mesh()
    vertices = "".join(f'<vertex x="{x:.6f}" y="{y:.6f}" z="{z:.6f}"/>' for x, y, z in np.asarray(mesh.vert_properties)[:, :3])
    faces = "".join(f'<triangle v1="{a}" v2="{b}" v3="{c}"/>' for a, b, c in np.asarray(mesh.tri_verts))
    return f'<object id="{object_id}" type="model"><mesh><vertices>{vertices}</vertices><triangles>{faces}</triangles></mesh></object>'


def _model_xml(body: str) -> str:
    return (
        '<?xml version="1.0" encoding="UTF-8"?>\n<model unit="millimeter" xml:lang="en-US" '
        'xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02" '
        'xmlns:p="http://schemas.microsoft.com/3dmanufacturing/production/2015/06" requiredextensions="p" '
        'xmlns:BambuStudio="http://schemas.bambulab.com/package/2021">' + body + "</model>"
    )


def _rels(*targets: str) -> str:
    kind = "http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"
    links = "".join(f'<Relationship Target="/{t}" Id="rel-{i}" Type="{kind}"/>' for i, t in enumerate(targets, 1))
    return f'<?xml version="1.0" encoding="UTF-8"?>\n<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">{links}</Relationships>'


def _pairs(values: dict) -> str:
    return "".join(f"<metadata key={quoteattr(k)} value={quoteattr(str(v))}/>" for k, v in values.items())


def write_3mf(path: Path, project: Project) -> Path:
    metadata = {"Application": "BambuStudio-02.09.02.62", "BambuStudio:3mfVersion": "1"} | project.metadata
    objects, build, config, files = "", "", "", {}
    on_plate: dict[int, list[int]] = {n: [] for n in range(1, len(project.plates) + 1)}
    next_id = 1
    columns = int(np.ceil(np.sqrt(len(project.plates))))  # Bambu Studio lays plates out in a square grid
    for number, item in enumerate(project.items, 1):
        file = f"3D/Objects/object_{number}.model"
        components, meshes, parts = "", "", ""
        for part in item.parts:
            meshes += _mesh_xml(next_id, part.solid)
            components += f'<component p:path="/{file}" objectid="{next_id}" transform="1 0 0 0 1 0 0 0 1 0 0 0"/>'
            parts += f'<part id="{next_id}" subtype="{part.subtype}">{_pairs({"name": item.name, "extruder": part.slot})}</part>'
            next_id += 1
        files[file] = _model_xml(f"<resources>{meshes}</resources><build/>")
        objects += f'<object id="{next_id}" type="model"><components>{components}</components></object>'
        column, row = (item.plate - 1) % columns, (item.plate - 1) // columns
        x, y = item.at[0] + column * 1.2 * BED, item.at[1] - row * 1.2 * BED
        build += f'<item objectid="{next_id}" transform="1 0 0 0 1 0 0 0 1 {x} {y} 0" printable="1"/>'
        config += f'<object id="{next_id}">{_pairs({"name": item.name, "extruder": item.parts[0].slot})}{parts}</object>'
        on_plate[item.plate].append(next_id)
        next_id += 1
    for index, name in enumerate(project.plates, 1):
        instances = "".join(f"<model_instance>{_pairs({'object_id': i, 'instance_id': 0, 'identify_id': 100 + i})}</model_instance>" for i in on_plate[index])
        config += f"<plate>{_pairs({'plater_id': index, 'plater_name': name, 'locked': 'false'})}{instances}</plate>"
    credit = "".join(f"<metadata name={quoteattr(k)}>{escape(v)}</metadata>" for k, v in metadata.items())

    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as archive:
        archive.writestr(
            "[Content_Types].xml",
            '<?xml version="1.0" encoding="UTF-8"?>\n<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
            '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
            '<Default Extension="model" ContentType="application/vnd.ms-package.3dmanufacturing-3dmodel+xml"/></Types>',
        )
        archive.writestr("_rels/.rels", _rels("3D/3dmodel.model"))
        archive.writestr("3D/3dmodel.model", _model_xml(f"{credit}<resources>{objects}</resources><build>{build}</build>"))
        archive.writestr("3D/_rels/3dmodel.model.rels", _rels(*files))
        for name, text in files.items():
            archive.writestr(name, text)
        archive.writestr("Metadata/model_settings.config", f'<?xml version="1.0" encoding="UTF-8"?>\n<config>{config}</config>')
        if project.settings is not None:
            archive.writestr("Metadata/project_settings.config", json.dumps(project.settings, indent=1))
        if project.layer_commands:
            archive.writestr("Metadata/custom_gcode_per_layer.xml", _layer_commands_xml(project))
    return path


def _layer_commands_xml(project: Project) -> str:
    plates = ""
    for plate in range(1, len(project.plates) + 1):
        layers = "".join(
            f'<layer top_z="{z}" type="4" extruder="1" color="" extra={quoteattr(code)} gcode={quoteattr(code)}/>'
            for on, z, code in project.layer_commands
            if on == plate
        )
        plates += f'<plate><plate_info id="{plate}"/>{layers}<mode value="SingleExtruder"/></plate>'
    return f'<?xml version="1.0" encoding="utf-8"?>\n<custom_gcodes_per_layer>{plates}</custom_gcodes_per_layer>'


def designer_settings(library=None, filaments=DESIGNER_FILAMENTS, colours=DESIGNER_COLOURS) -> dict:
    """The project settings a designer's file carries. With Bambu Studio's presets to hand
    (a `PresetLibrary`) they are complete enough to slice; without, only what an import reads.
    The designer flushes DESIGNER_FLUSH mm³ at every change of filament."""
    settings = {
        "printer_settings_id": DESIGNER_MACHINE,
        "print_settings_id": DESIGNER_PROCESS,
        "filament_settings_id": filaments,
        "filament_colour": colours,
    }
    if library is None:
        return settings | DESIGNER_CHANGES
    full = library.flatten("machine", DESIGNER_MACHINE) | library.flatten("process", DESIGNER_PROCESS)
    first, *others = (library.flatten("filament", name) for name in filaments)
    # A preset has one value per kind of nozzle, and a project joins its filaments' values end to end.
    variants = len(first["filament_extruder_variant"])
    full["filament_self_index"] = [str(slot) for slot in range(1, len(filaments) + 1) for _ in range(variants)]
    for key, value in first.items():
        full[key] = value + sum((other.get(key, value) for other in others), []) if isinstance(value, list) else value
    for key in ("inherits", "instantiation", "setting_id", "type", "filament_id", "description", "compatible_printers"):
        full.pop(key, None)
    count = len(filaments)
    return full | settings | DESIGNER_CHANGES | {
        "name": "project_settings",
        "from": "project",
        "version": "02.09.02.62",
        "print_compatible_printers": [DESIGNER_MACHINE],
        "inherits_group": [""] * (count + 2),
        "different_settings_to_system": [";".join(DESIGNER_CHANGES)] + [""] * (count + 1),
        "flush_volumes_matrix": ["0" if row == column else DESIGNER_FLUSH for row in range(count) for column in range(count)],
        "flush_volumes_vector": ["140"] * (2 * count),
    }


def knob_stl(folder: Path) -> Path:
    return write_stl(folder / "knob.stl", triangles(knob_body() - bore()))


def knob_3mf(folder: Path) -> Path:
    item = Item("Knob", [Part(knob_body()), Part(bore(), "negative_part")])
    return write_3mf(folder / "knob.3mf", Project([item], CREDIT))


def project_3mf(folder: Path, library=None) -> Path:
    """Plate 1 has a red block with a blue block on top of it, plate 2 a larger block all in blue."""
    two_colour = Item("Two colours", [Part(box(20, 20, 4)), Part(box(20, 20, 4).translate((0, 0, 4)), slot=2)])
    plain = Item("Plain", [Part(box(40, 30, 10), slot=2)], plate=2)
    return write_3mf(folder / "project.3mf", Project([two_colour, plain], CREDIT, ["Two colours", ""], designer_settings(library)))


def commands_3mf(folder: Path, library=None) -> Path:
    """One plate and one block, with a command its designer added part of the way up."""
    block = Item("Block", [Part(box(20, 20, 10))])
    project = Project([block], CREDIT, settings=designer_settings(library), layer_commands=[(1, 5.0, "M117 GENERATED COMMAND")])
    return write_3mf(folder / "commands.3mf", project)


if __name__ == "__main__":
    target = Path(sys.argv[1])
    target.mkdir(parents=True, exist_ok=True)
    for make in (knob_stl, knob_3mf, project_3mf, commands_3mf):
        print(make(target))
