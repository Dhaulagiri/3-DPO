"""A stand-in for Bambu Studio, so that tests can slice without the real engine.

`fake_studio` is an app folder holding a few presets and `stand_in_slicer.py` as its program.
`quiet_studio` has the same program with the real app's presets, for projects made with those.

The real program is slow, and puts an icon in the Dock if the toolkit gets it wrong, so start it only
for what it alone can prove, and get as much as possible out of each slice.
"""

import json
import os
import plistlib
import sys
import tomllib
from pathlib import Path

import pytest

# The variable names a slicer in place of printer.toml's, and so in place of the stand-in. One left
# set from a rehearsal of the milestone run would have every test here start the real Bambu Studio,
# or fail for one that is not there. Taken away as the tests are loaded, before a worker is started.
os.environ.pop("THREEDPO_BAMBU_STUDIO", None)

REAL_STUDIO = Path(tomllib.loads((Path(__file__).parent.parent / "printer.toml").read_text())["apps"]["bambu_studio"])
MACHINE = "Test Printer 0.4 nozzle"

PRINTER_TOML = """[printer]
model = "Test Printer"
nozzle = "0.4"
plate = "Textured PEI Plate"

[defaults]
process = "0.20mm Standard"
filament = "Test PLA"

[apps]
bambu_studio = "{studio}"
bambu_connect = "{studio}"
"""


@pytest.fixture
def fake_studio(tmp_path):
    app = tmp_path / "BambuStudio.app"
    presets = {
        "machine": {"name": MACHINE, "printable_area": ["0x0", "256x0", "256x256", "0x256"], "printable_height": "256"},
        "process": {"name": "0.20mm Standard @Test", "layer_height": "0.2"},
        "filament": {"name": "Test PLA @Test", "filament_type": ["PLA"]},
    }
    for kind, preset in presets.items():
        folder = app / "Contents/Resources/profiles/BBL" / kind
        folder.mkdir(parents=True)
        (folder / f"{kind}.json").write_text(json.dumps(preset | {"instantiation": "true", "compatible_printers": [MACHINE]}))
    (app / "Contents/Info.plist").write_bytes(plistlib.dumps({"CFBundleShortVersionString": "02.09.02.62"}))
    put_stand_in(app)
    return app


@pytest.fixture
def quiet_studio(tmp_path):
    """The stand-in with the presets of the installed Bambu Studio, which the test has to need."""
    app = tmp_path / "Quiet.app"
    app.joinpath("Contents").mkdir(parents=True)
    (app / "Contents/Resources").symlink_to(REAL_STUDIO / "Contents/Resources")
    (app / "Contents/Info.plist").symlink_to(REAL_STUDIO / "Contents/Info.plist")
    put_stand_in(app)
    return app


def put_stand_in(app: Path) -> None:
    program = app / "Contents/MacOS/BambuStudio"
    program.parent.mkdir(parents=True)
    program.write_text(f"#!{sys.executable} -I\n" + Path(__file__).with_name("stand_in_slicer.py").read_text())
    program.chmod(0o755)


@pytest.fixture
def project(tmp_path, fake_studio):
    """A project folder whose printer.toml points at the stand-in slicer."""
    root = tmp_path / "project"
    (root / "designs").mkdir(parents=True)
    (root / "printer.toml").write_text(PRINTER_TOML.format(studio=fake_studio))
    return root


def set_mode(studio: Path, mode: str) -> None:
    (studio / "Contents/MacOS/mode").write_text(mode)
