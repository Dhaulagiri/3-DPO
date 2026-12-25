import json
import weakref

import pytest

from threedpo.presets import PresetError, PresetLibrary, apply_overrides

MACHINE = "Test Printer 0.4 nozzle"


def write(folder, kind, **preset):
    path = folder / kind
    path.mkdir(exist_ok=True)
    (path / f"{preset['name']}.json").write_text(json.dumps(preset))


@pytest.fixture
def library(tmp_path):
    write(tmp_path, "filament", name="base", nozzle_temperature=["200"], density=["1.2"])
    write(tmp_path, "filament", name="fragment", nozzle_temperature=["210"], start_gcode=["G28"])
    write(
        tmp_path,
        "filament",
        name="PLA @Test",
        inherits="base",
        include=["fragment"],
        instantiation="true",
        compatible_printers=[MACHINE],
        density=["1.26"],
    )
    write(tmp_path, "filament", name="PETG @Test", instantiation="true", compatible_printers=["Other"])
    return PresetLibrary(tmp_path)


def test_flatten_merges_parent_then_fragments_then_own_keys(library):
    flat = library.flatten("filament", "PLA @Test")

    assert flat["nozzle_temperature"] == ["210"]  # fragment overrides parent
    assert flat["density"] == ["1.26"]  # own key overrides parent
    assert flat["start_gcode"] == ["G28"]
    assert flat["inherits"] == ""
    assert "include" not in flat


def test_resolve_accepts_short_and_full_names(library):
    assert library.resolve("filament", "PLA", MACHINE) == "PLA @Test"
    assert library.resolve("filament", "PLA @Test", MACHINE) == "PLA @Test"


def test_resolve_rejects_presets_for_other_printers(library):
    with pytest.raises(PresetError, match="No filament preset 'PETG'"):
        library.resolve("filament", "PETG", MACHINE)


def test_the_presets_a_library_read_go_when_it_does(tmp_path, library):
    """The worker makes a library for each slice, and lives for as long as the app."""
    mine = PresetLibrary(tmp_path)
    table = mine._table("filament")
    assert mine._table("filament") is table  # read once

    gone = weakref.ref(mine)
    del mine
    assert gone() is None


def test_overrides_keep_the_shape_of_the_existing_value():
    presets = {"process": {"wall_loops": "2"}, "filament": {"nozzle_temperature": ["220", "220"]}, "machine": {}}

    apply_overrides(presets, {"wall_loops": "3", "nozzle_temperature": "230"})

    assert presets["process"]["wall_loops"] == "3"
    assert presets["filament"]["nozzle_temperature"] == ["230", "230"]


def test_unknown_override_suggests_a_near_match():
    presets = {"process": {"sparse_infill_density": "15%"}, "filament": {}, "machine": {}}

    with pytest.raises(PresetError, match="sparse_infill_density"):
        apply_overrides(presets, {"sparse_infil_density": "30%"})
