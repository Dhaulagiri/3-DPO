import pytest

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
