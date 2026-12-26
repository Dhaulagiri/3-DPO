from pathlib import Path

import pytest

from threedpo.config import BodyChoice, ConfigError, find_root, load_config, matplotlib_cache


def test_the_app_says_which_bambu_studio_whatever_printer_toml_names(project, fake_studio, monkeypatch):
    monkeypatch.delenv("THREEDPO_BAMBU_STUDIO", raising=False)
    assert load_config(project).bambu_studio == fake_studio

    monkeypatch.setenv("THREEDPO_BAMBU_STUDIO", "/elsewhere/BambuStudio.app")
    assert load_config(project).slicer_binary == Path("/elsewhere/BambuStudio.app/Contents/MacOS/BambuStudio")


def test_a_folder_that_cannot_be_looked_in_is_one_without_a_printer_toml(tmp_path):
    hidden = tmp_path / "hidden"
    (hidden / "work").mkdir(parents=True)
    hidden.chmod(0)
    try:
        with pytest.raises(ConfigError):
            find_root(hidden / "work")
    finally:
        hidden.chmod(0o755)


def test_matplotlib_keeps_its_usual_cache_when_the_home_folder_can_be_written(project, tmp_path, monkeypatch):
    monkeypatch.setenv("HOME", str(tmp_path))

    assert matplotlib_cache(project) is None


def test_matplotlib_caches_inside_the_project_when_the_home_folder_cannot_be_written(project, tmp_path, monkeypatch):
    home = tmp_path / "home"
    home.mkdir(mode=0o555)
    monkeypatch.setenv("HOME", str(home))

    assert matplotlib_cache(project / "designs") == project / ".3dpo" / "matplotlib"
    assert matplotlib_cache(tmp_path) is None  # not in a project, so matplotlib is left to its own fallback


def choose_supports(project: Path, line: str) -> None:
    settings = project / "printer.toml"
    settings.write_text(settings.read_text().replace("[defaults]\n", f"[defaults]\n{line}\n"))


def test_a_printer_toml_that_says_nothing_of_supports_has_none(project):
    assert load_config(project).supports == "none"


@pytest.mark.parametrize("supports", ["none", "tree", "normal"])
def test_supports_are_a_choice_in_printer_toml(project, supports):
    choose_supports(project, f'supports = "{supports}"')

    assert load_config(project).supports == supports


@pytest.mark.parametrize("line", ['supports = "trees"', "supports = true", "supports = [1]"])
def test_supports_of_another_kind_are_refused(project, line):
    choose_supports(project, line)

    with pytest.raises(ConfigError, match="It can be none, tree, normal"):
        load_config(project)


def test_a_printer_has_the_four_slots_of_one_ams_unless_printer_toml_says_otherwise(project):
    assert load_config(project).ams_slots == 4

    settings = project / "printer.toml"
    before = settings.read_text()
    for slots in (8, 0):  # 0 is a printer without an AMS
        settings.write_text(before.replace("[printer]\n", f"[printer]\nams_slots = {slots}\n"))
        assert load_config(project).ams_slots == slots


@pytest.mark.parametrize("slots", ["-1", '"4"', "true", "2.5"])
def test_a_number_of_slots_that_makes_no_sense_is_refused(project, slots):
    settings = project / "printer.toml"
    settings.write_text(settings.read_text().replace("[printer]\n", f"[printer]\nams_slots = {slots}\n"))

    with pytest.raises(ConfigError, match="how many filaments the printer can change between"):
        load_config(project)


def add(project: Path, lines: str) -> None:
    settings = project / "printer.toml"
    settings.write_text(settings.read_text() + lines)


def test_the_colour_and_filament_of_a_body_are_a_choice_in_printer_toml(project):
    assert load_config(project).bodies == {}

    add(project, '\n[bodies]\ndot = { colour = "#1a1a1a", filament = "Test PETG" }\n"left eye" = { colour = "#FFFFFF" }\n')

    assert load_config(project).bodies == {"dot": BodyChoice("#1A1A1A", "Test PETG"), "left eye": BodyChoice("#FFFFFF")}


def test_a_design_in_one_filament_can_have_a_colour_in_printer_toml(project):
    assert load_config(project).colour is None
    settings = project / "printer.toml"
    settings.write_text(settings.read_text().replace("[defaults]\n", '[defaults]\ncolour = "#2850e0"\n'))

    assert load_config(project).colour == "#2850E0"

    settings.write_text(settings.read_text().replace('colour = "#2850e0"', 'colour = "blue"'))
    with pytest.raises(ConfigError, match="A color is written as #RRGGBB"):
        load_config(project)


@pytest.mark.parametrize("line", ['dot = "#1A1A1A"', 'dot = { color = "#1A1A1A" }', 'dot = { colour = "black" }', "dot = { filament = 3 }"])
def test_a_body_written_another_way_is_refused(project, line):
    add(project, f"\n[bodies]\n{line}\n")

    with pytest.raises(ConfigError, match="is written as"):
        load_config(project)
