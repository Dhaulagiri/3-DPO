import json
import math
import re
import shutil
import zipfile
from dataclasses import replace
from pathlib import Path

import model_files
import pytest
from conftest import set_mode
from dock import DockWatch

from threedpo import headless, project_slice
from threedpo.config import load_config
from threedpo.modelfile import MODEL_SETTINGS, Archive, copy_3mf
from threedpo.presets import PresetLibrary
from threedpo.project_slice import ProjectRequestError, ProjectSliceError, _move_items, slice_project, with_colours
from threedpo.slicer import filament_usage

ROOT = Path(__file__).parent.parent
CONFIG = load_config(ROOT)
needs_slicer = pytest.mark.skipif(not CONFIG.slicer_binary.is_file(), reason="Bambu Studio is not installed")


@pytest.fixture
def config(tmp_path):
    shutil.copy(ROOT / "printer.toml", tmp_path)
    return load_config(tmp_path)


@pytest.fixture
def library(config):
    return PresetLibrary(config.profiles_dir)


def settings_in(gcode: Path) -> dict[str, str]:
    return dict(re.findall(r"^; (\w+) = (.*)$", gcode.read_text(), re.MULTILINE))


def extruders(model_settings: bytes) -> list[str]:
    """The slot of each object and part, in order."""
    return re.findall(r"""key=["']extruder["'] value=["'](\d+)["']""", model_settings.decode())


def wall_extent(gcode: Path) -> tuple[float, float]:
    """The X range in which walls are printed."""
    walls, places = False, []
    for line in gcode.read_text().splitlines():
        if line.startswith("; FEATURE:"):
            walls = "wall" in line
        elif walls and (move := re.match(r"G1 X([\d.]+).* E", line)):
            places.append(float(move.group(1)))
    return min(places), max(places)


def test_usage_matches_lengths_to_slots_by_the_header():
    plate = {"filaments": [{"id": 2, "total_used_g": 1.5}, {"id": 4, "total_used_g": 3.0}]}
    header = "; total filament length [mm] : 500.5,1000.0\n; filament_density: 1.26,1.32\n; filament: 2,4\n"

    first, second = filament_usage(plate, header, ["a", "b", "c", "d"], ["#111111", "#222222", None, "#444444"])

    assert (first.slot, first.name, first.grams, first.metres, first.colour) == (2, "b", 1.5, 0.5005, "#222222")
    assert (second.slot, second.name, second.metres) == (4, "d", 1.0)


def test_items_are_moved_as_text():
    model = '<object/><build><item objectid="1" transform="1 0 0 0 1 0 0 0 1 10 20 3"/><item objectid="2"/></build>'

    assert _move_items(model, [5, -5]) == (
        '<object/><build><item transform="1 0 0 0 1 0 0 0 1 15.000000 15.000000 3" objectid="1"/>'
        '<item transform="1 0 0 0 1 0 0 0 1 5.000000 -5.000000 0" objectid="2"/></build>'
    )


@pytest.fixture(scope="module")
def sliced(tmp_path_factory):
    """One slice by the real program that several tests look at: a two-colour project with settings
    of the designer's own, a filament Bambu Studio does not know, a printer command at one layer, and
    code planted in it."""
    if not CONFIG.slicer_binary.is_file():
        pytest.skip("Bambu Studio is not installed")
    folder = tmp_path_factory.mktemp("sliced")
    shutil.copy(ROOT / "printer.toml", folder)
    script = folder / "script.sh"
    script.write_text(f"#!/bin/sh\ntouch '{folder / 'ran'}'\n")
    script.chmod(0o755)

    settings = model_files.designer_settings(PresetLibrary(CONFIG.profiles_dir))
    settings["filament_settings_id"] = [settings["filament_settings_id"][0], "Somebody's PLA"]
    settings["nozzle_temperature"] = ["205"] * len(settings["nozzle_temperature"])
    settings |= {"post_process": [str(script)], "filament_start_gcode": ["; PLANTED"] * 2, "machine_start_gcode": "; PLANTED"}
    changed = ["post_process;" + settings["different_settings_to_system"][0], "filament_start_gcode", "", "machine_start_gcode"]
    settings["different_settings_to_system"] = changed
    block = model_files.box(20, 20, 4)
    item = model_files.Item("Two colours", [model_files.Part(block), model_files.Part(block.translate((0, 0, 4)), slot=2)])
    commands = [(1, 4.0, "M117 GENERATED COMMAND")]
    project = model_files.write_3mf(folder / "project.3mf", model_files.Project([item], settings=settings, layer_commands=commands))
    with DockWatch() as dock:
        result = slice_project(load_config(folder), project, folder / "out", "project")
    return folder, result, dock


def test_a_project_keeps_the_designers_settings_on_the_users_machine(sliced):
    folder, result, _ = sliced

    used = settings_in(folder / "out" / "plate_1.gcode")
    assert used["printer_settings_id"] == result.machine == "Bambu Lab P2S 0.4 nozzle"
    assert used["wall_loops"] == "5" and used["sparse_infill_density"] == "37%"
    assert result.process == "0.20mm Standard @BBL P2S" and used["curr_bed_type"] == result.plate == "Textured PEI Plate"
    assert result.file.is_file() and result.layers == 40

    red, blue = result.filaments
    assert (red.slot, red.name, red.colour) == (1, "Bambu PLA Basic @BBL P2S", "#FF0000")
    assert (blue.slot, blue.colour) == (2, "#0000FF")
    assert red.metres > 0 and blue.metres > 0
    assert result.grams == pytest.approx(red.grams + blue.grams) and result.metres == pytest.approx(red.metres + blue.metres)


def test_a_filament_bambu_studio_does_not_know_keeps_its_own_settings(sliced):
    folder, result, _ = sliced

    assert result.filaments[1].name == "Somebody's PLA"
    assert json.loads((folder / "out" / "project" / "filament_2.json").read_text())["nozzle_temperature"][0] == "205"
    assert set(settings_in(folder / "out" / "plate_1.gcode")["nozzle_temperature"].split(",")) == {"205"}


def test_a_script_or_gcode_in_a_project_goes_nowhere(sliced):
    folder, result, _ = sliced

    assert not (folder / "ran").exists()
    with zipfile.ZipFile(result.file) as archive:
        everything = b"".join(archive.read(name) for name in archive.namelist())
    assert b"PLANTED" not in everything and b"script.sh" not in everything


def test_a_project_without_pictures_is_given_them_and_bambu_studio_is_not_in_the_dock(sliced):
    folder, result, dock = sliced

    assert dock.shown(folder / "out" / "slicer.log") == set()
    assert "icon" not in (folder / "out" / "slicer.log").read_text()
    with Archive(folder / "out" / "project" / "model.3mf") as given, Archive(result.file) as made:
        for name in ("plate_no_light_1", "top_1", "pick_1"):
            assert made.read(f"Metadata/{name}.png") == given.read(f"Metadata/{name}.png")
        assert {"Metadata/plate_1.png", "Metadata/plate_1_small.png"} <= made.names


@needs_slicer
def test_a_project_keeps_the_pictures_it_came_with(config, library, tmp_path, quiet_studio):
    config = replace(config, bambu_studio=quiet_studio)
    source = model_files.project_3mf(tmp_path, library)
    names = [f"Metadata/{name}_2.png" for name in ("plate", "plate_no_light", "top", "pick")]
    keys = ["thumbnail_file", "thumbnail_no_light_file", "top_file", "pick_file"]
    with Archive(source) as archive:
        settings = archive.read(MODEL_SETTINGS).decode()
    listed = "".join(f'<metadata key="{key}" value="{name}"/>' for key, name in list(zip(keys, names))[:3])
    before, second = settings.rsplit("<plate>", 1)
    theirs = {name: name.encode() for name in names[:3]}  # all but one
    copy_3mf(source, source, theirs | {MODEL_SETTINGS: f"{before}<plate>{listed}{second}".encode()})

    result = slice_project(config, source, tmp_path / "out", "project", plate=2)

    with Archive(result.file) as made:
        assert made.names == {*names, "Metadata/plate_2.gcode"}
        assert {name: made.read(name) for name in names[:3]} == theirs and made.read(names[3]).startswith(b"\x89PNG")


@needs_slicer
def test_a_project_that_is_refused_with_added_pictures_is_sliced_without(config, library, tmp_path, quiet_studio):
    set_mode(quiet_studio, "refuses pictures")

    result = slice_project(replace(config, bambu_studio=quiet_studio), model_files.project_3mf(tmp_path, library), tmp_path / "out", "project")

    assert result.file.is_file()
    assert "It is sliced without, so Bambu Studio's icon may show in the Dock." in (tmp_path / "out" / "slicer.log").read_text()


@needs_slicer
def test_two_colours_of_one_filament_are_told_apart(config, library, tmp_path, quiet_studio):
    """Bambu Studio takes them for one filament otherwise, and leaves out the prime tower. Of two
    different filaments it is not told, because it would then work out the designer's flushing again."""
    config = replace(config, bambu_studio=quiet_studio)
    project = model_files.project_3mf(tmp_path, library)

    for second, told in (("Bambu PLA Basic", True), ("Bambu PETG HF", False)):
        slice_project(config, project, tmp_path / "out", "project", filaments={1: "Bambu PLA Basic", 2: second})
        assert ('"--filament-colour", "#FF0000;#0000FF"' in (tmp_path / "out" / "slicer.log").read_text()) == told


@needs_slicer
def test_two_colours_of_one_filament_beside_another_are_flushed_between(config, library, tmp_path):
    """With a second filament in the project Bambu Studio is not told the colours (see above), and
    still keeps the two slots of one filament apart: it changes between them and flushes the
    designer's amount, as it does on the way to the other filament."""
    names = [*model_files.DESIGNER_FILAMENTS, "Bambu PETG HF @BBL X1C"]
    settings = model_files.designer_settings(library, names, [*model_files.DESIGNER_COLOURS, "#00FF00"])
    block = model_files.box(20, 20, 4)
    parts = [model_files.Part(block.translate((0, 0, 4 * i)), slot=i + 1) for i in range(3)]
    project = model_files.write_3mf(tmp_path / "project.3mf", model_files.Project([model_files.Item("Three", parts)], settings=settings))

    filaments = {1: "Bambu PLA Basic", 2: "Bambu PLA Basic", 3: "Bambu PETG HF"}
    result = slice_project(config, project, tmp_path / "out", "project", filaments=filaments)

    gcode = (tmp_path / "out" / "plate_1.gcode").read_text()
    changes = re.findall(r"^M620 S(\d+)A$", gcode, re.MULTILINE)
    flushed = [float(length) for length in re.findall(r"^M620\.10 A1 .* L([\d.]+) ", gcode, re.MULTILINE)]
    designer_flush = float(model_files.DESIGNER_FLUSH) / (math.pi * 1.75**2 / 4)  # mm of 1.75 mm filament
    assert (changes, result.filament_changes) == (["1", "2"], 2)
    assert flushed == pytest.approx([designer_flush] * 2, abs=0.01)


def test_commands_added_at_layers_are_kept_which_is_why_the_app_asks_first(sliced):
    folder, _, _ = sliced

    assert "M117 GENERATED COMMAND" in (folder / "out" / "plate_1.gcode").read_text()


@needs_slicer
def test_a_plate_or_filament_the_project_does_not_have_is_refused(config, library, tmp_path):
    project = model_files.project_3mf(tmp_path, library)

    with pytest.raises(ProjectRequestError, match="no plate 3"):
        slice_project(config, project, tmp_path / "out", "project", plate=3)
    with pytest.raises(ProjectRequestError, match="no filament slot 3"):
        slice_project(config, project, tmp_path / "out", "project", filaments={3: "Bambu PLA Basic"})
    with pytest.raises(ProjectRequestError, match="No filament preset 'Nonesuch'"):
        slice_project(config, project, tmp_path / "out", "project", filaments={1: "Nonesuch"})


@needs_slicer
def test_a_slot_in_another_colour_keeps_what_is_painted_in_it_and_the_designers_settings(config, library, tmp_path, quiet_studio):
    project = model_files.project_3mf(tmp_path, library)
    with Archive(project) as archive:
        # The main model is only moved to the middle of this bed, and the plates are given pictures.
        parts_before = {name: archive.read(name) for name in archive.names if name.startswith("3D/Objects/")}
        slots_before = extruders(archive.read(MODEL_SETTINGS))

    result = slice_project(replace(config, bambu_studio=quiet_studio), project, tmp_path / "out", "project", colours={2: "#00ff00"})

    red, green = result.filaments
    assert (red.colour, green.colour) == ("#FF0000", "#00FF00")
    work = tmp_path / "out" / "project"
    assert json.loads((work / "filament_2.json").read_text())["filament_colour"] == ["#00FF00"]
    assert json.loads((work / "filament_1.json").read_text())["filament_colour"] == ["#FF0000"]
    with Archive(work / "model.3mf") as sliced:
        settings = json.loads(sliced.read("Metadata/project_settings.config"))
        assert {name: sliced.read(name) for name in parts_before} == parts_before
        assert extruders(sliced.read(MODEL_SETTINGS)) == slots_before == ["1", "1", "2", "2", "2"]
    assert settings["filament_colour"] == ["#FF0000", "#00FF00"]
    assert settings["filament_settings_id"] == model_files.DESIGNER_FILAMENTS
    assert {key: settings[key] for key in model_files.DESIGNER_CHANGES} == model_files.DESIGNER_CHANGES


@needs_slicer
def test_a_colour_for_a_slot_the_project_does_not_have_or_not_written_as_one_is_refused(config, library, tmp_path):
    project = model_files.project_3mf(tmp_path, library)

    with pytest.raises(ProjectRequestError, match="no filament slot 3"):
        slice_project(config, project, tmp_path / "out", "project", colours={3: "#00FF00"})
    for wrong in ("green", "#00FF00; M112", "#0F0"):
        with pytest.raises(ProjectRequestError, match="written #RRGGBB"):
            slice_project(config, project, tmp_path / "out", "project", colours={1: wrong})


def test_a_colour_replaces_the_one_of_a_filament_in_several_colours():
    settings = {"filament_settings_id": ["a", "b"], "filament_colour": ["#FF0000FF", "#0000FF"], "filament_multi_colour": ["#FF0000 #00FF00", "#0000FF"]}

    changed = with_colours(settings, {1: "#abcdef"})

    assert changed["filament_colour"] == ["#ABCDEF", "#0000FF"]
    assert changed["filament_multi_colour"] == ["#ABCDEF", "#0000FF"]
    assert settings["filament_colour"] == ["#FF0000FF", "#0000FF"], "the project's own settings are left alone"
    assert with_colours(settings, {}) is settings


def test_a_worker_request_brings_the_colours_by_slot(monkeypatch, tmp_path):
    asked = []

    def slice_it(*given):
        asked.append(given[-2:])
        raise ProjectRequestError("stop")

    monkeypatch.setattr(project_slice, "load_config", lambda workdir: None)
    monkeypatch.setattr(project_slice, "slice_project", slice_it)
    request = {"workdir": str(tmp_path), "name": "tray", "project": "/p.3mf", "plate": 1, "filaments": {"2": "Bambu PLA Matte"}, "colours": {"1": "#00FF00"}}

    with pytest.raises(ProjectRequestError, match="stop"):
        project_slice.op_slice_project(request)
    assert asked == [({2: "Bambu PLA Matte"}, {1: "#00FF00"})]
    with pytest.raises(ProjectRequestError, match="maps slot numbers"):
        project_slice.op_slice_project(request | {"colours": {"one": "#00FF00"}})
    with pytest.raises(ProjectRequestError, match="maps slot numbers"):
        project_slice.op_slice_project(request | {"colours": ["#00FF00"]})


def designed_on(monkeypatch, printer: str, short_name: str, bed: float) -> None:
    monkeypatch.setattr(model_files, "DESIGNER_MACHINE", f"{printer} 0.4 nozzle")
    monkeypatch.setattr(model_files, "DESIGNER_PROCESS", f"0.20mm Standard @BBL {short_name}")
    monkeypatch.setattr(model_files, "DESIGNER_FILAMENTS", [f"Bambu PLA {kind} @BBL {short_name}" for kind in ("Basic", "Matte")])
    monkeypatch.setattr(model_files, "BED", bed)


@needs_slicer
def test_a_chosen_plate_made_for_another_bed_is_centred_on_this_one(config, library, tmp_path, monkeypatch):
    designed_on(monkeypatch, "Bambu Lab A1 mini", "A1M", 180.0)
    box = model_files.box(20, 20, 4)
    items = [model_files.Item(f"Box {n}", [model_files.Part(box, slot=2)], n, (110, 90)) for n in (1, 2, 3, 4)]
    project = model_files.Project(items, plates=[""] * 4, settings=model_files.designer_settings(library))
    path = model_files.write_3mf(tmp_path / "mini.3mf", project)

    # The plates are laid out in a square, so the fourth is both a row and a column away from the first.
    result = slice_project(config, path, tmp_path / "out", "mini", plate=4, filaments={2: "Bambu PETG HF"})

    [used] = result.filaments
    assert used.slot == 2 and used.name.startswith("Bambu PETG HF @BBL P2S") and result.layers == 20
    assert wall_extent(tmp_path / "out" / "plate_4.gcode") == pytest.approx((138, 158), abs=0.5)
    assert not (tmp_path / "out" / "plate_1.gcode").exists()


@needs_slicer
def test_an_object_that_would_be_left_out_is_an_error(config, library, tmp_path, monkeypatch):
    designed_on(monkeypatch, "Bambu Lab H2S", "H2S", 340.0)
    items = [
        model_files.Item("Inside", [model_files.Part(model_files.box(20, 20, 4))], at=(170, 160)),
        model_files.Item("Beside", [model_files.Part(model_files.box(20, 20, 4))], at=(320, 160)),
    ]
    project = model_files.Project(items, settings=model_files.designer_settings(library))
    path = model_files.write_3mf(tmp_path / "over.3mf", project)

    with pytest.raises(ProjectSliceError, match="Beside would be left out") as failure:
        slice_project(config, path, tmp_path / "out", "over")
    assert failure.value.kind == "slice" and not (tmp_path / "out" / "over.gcode.3mf").exists()


def test_a_3mf_without_print_settings_is_refused(config, tmp_path, monkeypatch):
    monkeypatch.setattr(type(config), "slicer_binary", ROOT / "printer.toml")

    with pytest.raises(ProjectRequestError, match="only a model"):
        slice_project(config, model_files.knob_3mf(tmp_path), tmp_path / "out", "knob")


@needs_slicer
def test_a_project_with_more_filaments_than_the_printer_has_is_refused(config, library, tmp_path):
    project = model_files.project_3mf(tmp_path, library)

    with pytest.raises(ProjectRequestError, match="needs 2 filaments, and the printer has no AMS to change between them"):
        slice_project(replace(config, ams_slots=0), project, tmp_path / "out", "project")
    assert not (tmp_path / "out" / "project.gcode.3mf").exists()


def test_bambu_studio_is_never_started_with_more_filaments_than_the_printer_has(config, tmp_path):
    """Each slice checks first and says why in its own words; this holds for one that forgets to."""
    (tmp_path / "slicer.log").write_text("")
    with pytest.raises(headless.TooManyFilaments, match="5 filaments, and the printer can change between 4"):
        headless.run(replace(config, ams_slots=4), tmp_path, "--load-filaments", "a.json;b.json;c.json;d.json;e.json", "--slice", "0")
    assert "Bambu Studio runs" not in (tmp_path / "slicer.log").read_text()
