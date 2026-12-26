"""Print quality: what Draft, Standard, Fine and Strong are sliced with, on which printer."""

import json
import shutil
from dataclasses import replace
from pathlib import Path

import model_files
import pytest
from conftest import REAL_STUDIO

from threedpo import cli
from threedpo.config import ConfigError, load_config
from threedpo.presets import PresetLibrary
from threedpo.quality import LEVELS, layer_height, offers
from threedpo.slicer import SliceError, slice_model

REPO = Path(__file__).parent.parent
needs_studio = pytest.mark.skipif(not REAL_STUDIO.exists(), reason="Bambu Studio is not installed")


@pytest.fixture
def presets(fake_studio):
    """Gives the made-up printer presets by their short names, with the walls and infill of Bambu Studio's."""

    def add(*names: str) -> None:
        for name in names:
            preset = {
                "name": f"{name} @Test", "layer_height": name[:4], "wall_loops": "2", "sparse_infill_density": "15%",
                "instantiation": "true", "compatible_printers": ["Test Printer 0.4 nozzle"],
            }  # fmt: skip
            (fake_studio / "Contents/Resources/profiles/BBL/process" / f"{name}.json").write_text(json.dumps(preset))

    return add


@pytest.fixture
def model(project):
    folder = project / "designs" / "widget" / "out"
    folder.mkdir(parents=True)
    model_files.write_stl(folder / "part.stl", model_files.triangles(model_files.box(20, 10, 5)))
    return folder / "part.stl"


def choose(project: Path, quality: str) -> None:
    settings = project / "printer.toml"
    settings.write_text(settings.read_text().replace("[defaults]\n", f"[defaults]\nquality = {quality}\n"))


def settings_used(model: Path) -> tuple[str, str, str]:
    process = json.loads((model.parent / "presets" / "process.json").read_text())
    return process["layer_height"], process["wall_loops"], process["sparse_infill_density"]


def test_a_printer_toml_that_says_nothing_of_quality_has_standard(project):
    assert load_config(project).quality == "standard"


@pytest.mark.parametrize("quality", ['"Strong"', '"best"', "true", "[1]"])
def test_a_quality_of_another_kind_is_refused(project, quality):
    choose(project, quality)

    with pytest.raises(ConfigError, match="It can be standard, draft, fine, strong"):
        load_config(project)


@pytest.mark.parametrize("quality, used", [("draft", ("0.24", "2", "10%")), ("fine", ("0.12", "2", "15%")), ("strong", ("0.20", "5", "30%"))])
def test_a_quality_is_a_preset_with_walls_and_infill_on_top(project, presets, model, quality, used):
    presets("0.24mm Standard", "0.12mm Balanced Quality", "0.12mm High Quality", "0.20mm Strength")
    choose(project, f'"{quality}"')

    sliced = slice_model(load_config(project), model, model.parent, "widget")

    assert settings_used(model) == used and sliced.quality == quality
    assert sliced.process == {"draft": "0.24mm Standard @Test", "fine": "0.12mm High Quality @Test", "strong": "0.20mm Strength @Test"}[quality]


def test_standard_is_the_process_in_printer_toml_untouched(project, model):
    config = load_config(project)
    sliced = slice_model(config, model, model.parent, "widget")

    assert (sliced.quality, sliced.process) == ("standard", "0.20mm Standard @Test")
    process = json.loads((model.parent / "presets" / "process.json").read_text())
    assert "wall_loops" not in process and "sparse_infill_density" not in process


def test_a_process_or_a_setting_named_for_one_slice_goes_before_the_quality(project, presets, model):
    presets("0.24mm Standard", "0.16mm Standard")
    choose(project, '"draft"')
    config = load_config(project)

    assert slice_model(config, model, model.parent, "widget", process="0.16mm Standard").quality == "standard"
    assert settings_used(model) == ("0.16", "2", "15%")
    slice_model(config, model, model.parent, "widget", overrides={"wall_loops": "3"})
    assert settings_used(model) == ("0.24", "3", "10%")


def test_a_choice_the_printer_has_no_preset_for_is_not_sliced_as_something_else(project, model):
    choose(project, '"draft"')
    config = load_config(project)
    why = "Draft is not available for the Test Printer 0.4 nozzle: Bambu Studio has no preset with thicker layers for it."

    with pytest.raises(SliceError, match=why):
        slice_model(config, model, model.parent, "widget")
    library = PresetLibrary(config.profiles_dir)
    assert {offer.name: offer.problem for offer in offers(library, config)}["draft"] == why
    assert layer_height(library, config) == 0.2, "the design can still be built"


def test_a_nozzle_nobody_has_thought_of_has_only_standard(project):
    config = replace(load_config(project), nozzle="1.0")

    assert all(offer.problem for offer in offers(PresetLibrary(config.profiles_dir), config))


def test_the_command_line_takes_a_quality(project, presets, capsys, monkeypatch):
    presets("0.24mm Standard")
    monkeypatch.chdir(project)
    run = lambda *words: (monkeypatch.setattr("sys.argv", ["3dpo", *words]), cli.main())
    run("new", "widget")
    capsys.readouterr()

    run("slice", "widget", "--quality", "draft")
    said = capsys.readouterr().out
    assert "quality:  draft" in said and "0.24mm Standard @Test" in said
    with pytest.raises(SystemExit, match="Fine is not available"):
        run("slice", "widget", "--quality", "fine")
    assert "preview:" not in capsys.readouterr().out, "it is refused before the design is built"
    with pytest.raises(SystemExit):
        run("slice", "widget", "--quality", "draft", "--process", "0.20mm Standard")


@needs_studio
def test_every_printer_has_the_choices_its_presets_allow():
    usual = replace(load_config(REPO), bambu_studio=REAL_STUDIO)
    library = PresetLibrary(usual.profiles_dir)
    machines = [name for name, preset in library._table("machine").items() if preset.get("instantiation") == "true" and name.endswith(" nozzle")]
    assert "Bambu Lab P2S 0.4 nozzle" in machines
    for machine in machines:
        printer, nozzle = machine.removesuffix(" nozzle").rsplit(" ", 1)
        config = replace(usual, model=printer, nozzle=nozzle)
        for offer in offers(library, config):
            if offer.name == "standard":
                continue  # the process in printer.toml, which is for another printer
            if offer.problem:
                assert offer.name == "draft" and nozzle in ("0.6", "0.8"), f"{machine}: {offer.problem}"
                continue
            level = LEVELS[nozzle][offer.name]
            assert (offer.layer, offer.walls, offer.infill) == (level.layer, level.walls, level.infill), machine

    found = {offer.name: offer.process.split(" @")[0] for offer in offers(library, usual)}
    assert found == {"draft": "0.24mm Standard", "standard": "0.20mm Standard", "fine": "0.12mm High Quality", "strong": "0.20mm Standard"}


@needs_studio
def test_each_quality_really_prints_as_it_says(tmp_path):
    """A solid enough block that the walls and the infill show in its weight."""
    shutil.copy(REPO / "printer.toml", tmp_path / "printer.toml")
    model = tmp_path / "part.stl"
    model_files.write_stl(model, model_files.triangles(model_files.box(40, 40, 24)))
    sliced = {}
    for quality in ("draft", "standard", "fine", "strong"):
        config = load_config(tmp_path).with_quality(quality)
        sliced[quality] = slice_model(config, model, tmp_path / quality, "block")

    assert {quality: result.layers for quality, result in sliced.items()} == {"draft": 100, "standard": 120, "fine": 199, "strong": 120}
    seconds, grams = ({quality: getattr(result, field) for quality, result in sliced.items()} for field in ("seconds", "grams"))
    assert seconds["draft"] < seconds["standard"] < seconds["fine"]
    assert grams["draft"] < grams["standard"] < grams["strong"] and seconds["standard"] < seconds["strong"]
