import os
import sys

import pytest

from threedpo import cli
from threedpo.connect import ConnectError, hand_off, import_url


def test_import_url_encodes_the_path_and_name(tmp_path):
    file = tmp_path / "my part.gcode.3mf"

    url = import_url(file, "my part")

    assert url.startswith("bambu-connect://import-file?path=%2F")
    assert "my%20part.gcode.3mf" in url
    assert url.endswith("&name=my%20part&version=1.0.0")


def test_hand_off_refuses_a_missing_file(tmp_path):
    with pytest.raises(ConnectError, match="Run `3dpo slice` first"):
        hand_off(tmp_path / "missing.gcode.3mf", "missing", tmp_path)


def test_an_app_that_is_not_running_is_not_found(tmp_path):
    from threedpo.connect import is_running

    assert not is_running(tmp_path / "Nothing.app")


def run(monkeypatch, project, *arguments) -> None:
    monkeypatch.chdir(project)
    monkeypatch.setattr(sys, "argv", ["3dpo", *arguments])
    cli.main()


def later(file, seconds: int = 60) -> None:
    """Gives a file a date after every file there is now, as one written later would have."""
    at = file.stat().st_mtime_ns + seconds * 1_000_000_000
    os.utime(file, ns=(at, at))


def test_send_refuses_a_print_file_from_before_the_design_changed(project, monkeypatch, capsys):
    run(monkeypatch, project, "new", "widget")
    run(monkeypatch, project, "slice", "widget")
    capsys.readouterr()
    run(monkeypatch, project, "send", "widget", "--dry-run")
    assert "widget.gcode.3mf" in capsys.readouterr().out

    folder = project / "designs" / "widget"
    (folder / ".DS_Store").write_bytes(b"")  # the Finder's, which is no change to the design
    later(folder / ".DS_Store")
    run(monkeypatch, project, "send", "widget", "--dry-run")

    later(folder / "part.py")
    with pytest.raises(SystemExit, match="part.py changed after widget.gcode.3mf was sliced.*Run `3dpo slice widget` again"):
        run(monkeypatch, project, "send", "widget", "--dry-run")


def test_send_refuses_a_print_file_from_before_the_last_build(project, monkeypatch, capsys):
    run(monkeypatch, project, "new", "widget")
    run(monkeypatch, project, "slice", "widget")
    # A slice that is refused for a failing check gets as far as the build, and so does `build`.
    run(monkeypatch, project, "build", "widget")
    later(project / "designs" / "widget" / "out" / "part.stl")

    with pytest.raises(SystemExit, match="widget was built again after widget.gcode.3mf was sliced"):
        run(monkeypatch, project, "send", "widget", "--dry-run")
