import zipfile

import model_files
import numpy as np
import pytest

from threedpo.modelfile import MAIN_MODEL, ModelFileError, copy_3mf, plain_text, read_model


def test_credit_is_read_and_user_ids_are_not(tmp_path):
    model = read_model(model_files.knob_3mf(tmp_path))

    assert model.attribution == {
        "title": "Test Knob & Dial",
        "designer": "Generated Designer",
        "profile_author": "Generated Profile Author",
        "licence": "BY-NC-ND",
        "design_model_id": "TEST0123456789",
        "design_profile_id": "42",
    }
    assert "100000000" not in repr(model.attribution)


def test_a_file_without_credit_has_none(tmp_path):
    item = model_files.Item("Plain", [model_files.Part(model_files.box(5, 5, 5))])
    path = model_files.write_3mf(tmp_path / "plain.3mf", model_files.Project([item]))

    assert read_model(path).attribution is None
    assert read_model(path).description is None
    assert read_model(model_files.knob_stl(tmp_path)).attribution is None


def test_description_is_words_only(tmp_path):
    assert read_model(model_files.knob_3mf(tmp_path)).description == "A knob.\nFits an 8 mm shaft."
    assert plain_text("See https://makerworld.bblmw.com/a.3mf?key=1 &amp; enjoy") == "See & enjoy"


def test_parts_keep_what_they_are_for(tmp_path):
    [parts] = read_model(model_files.knob_3mf(tmp_path)).objects

    assert [part.subtype for part in parts] == ["normal_part", "negative_part"]


def test_project_lists_plates_and_filaments(tmp_path):
    assert read_model(model_files.project_3mf(tmp_path)).project == {
        "plates": [{"index": 1, "name": "Two colours", "objects": 1}, {"index": 2, "name": None, "objects": 1}],
        "filaments": [
            {"slot": 1, "name": "Bambu PLA Basic @BBL X1C", "colour": "#FF0000"},
            {"slot": 2, "name": "Bambu PLA Matte @BBL X1C", "colour": "#0000FF"},
        ],
        "layer_commands": 0,
    }
    assert read_model(model_files.knob_3mf(tmp_path)).project is None


def test_commands_added_at_layers_are_counted_whatever_the_case_of_their_file(tmp_path):
    path = model_files.commands_3mf(tmp_path)
    assert read_model(path).project["layer_commands"] == 1

    odd = tmp_path / "odd.3mf"
    with zipfile.ZipFile(path) as old, zipfile.ZipFile(odd, "w") as new:
        for name in old.namelist():
            new.writestr(name.replace("custom_gcode_per_layer", "Custom_GCode_Per_Layer"), old.read(name))
    assert read_model(odd).project["layer_commands"] == 1


def test_two_entries_the_slicer_would_take_for_one_are_refused(tmp_path):
    path = model_files.commands_3mf(tmp_path)
    with zipfile.ZipFile(path, "a") as archive:
        archive.writestr("Metadata\\Project_Settings.config", "{}")

    with pytest.raises(ModelFileError, match="two parts under one name"):
        read_model(path)


def test_text_stl_reads_the_same_as_binary(tmp_path):
    soup = model_files.triangles(model_files.box(10, 20, 30))
    binary = model_files.write_stl(tmp_path / "binary.stl", soup)
    text = tmp_path / "text.stl"
    facets = "".join("facet normal 0 0 0\nouter loop\n" + "".join(f"vertex {x} {y} {z}\n" for x, y, z in t) + "endloop\nendfacet\n" for t in soup)
    text.write_text(f"solid box\n{facets}endsolid box\n")

    [[a]], [[b]] = read_model(binary).objects, read_model(text).objects
    assert len(a.vertices) == 8
    assert np.array_equal(a.vertices[a.faces], b.vertices[b.faces])


def repack(source, target, **changes):
    """Copy a zip with some entries' text changed by a function."""
    with zipfile.ZipFile(source) as old, zipfile.ZipFile(target, "w") as new:
        for name in old.namelist():
            text = old.read(name).decode()
            new.writestr(name, changes[name](text) if name in changes else text)
    return target


@pytest.mark.parametrize(
    "spoil",
    [
        lambda xml: xml.replace("<model ", '<!DOCTYPE x [<!ENTITY a "b">]><model ', 1),
        lambda xml: xml[:200],
        lambda xml: xml.replace('objectid="3"', 'objectid="99"'),
        lambda xml: xml.replace('transform="1 0 0', 'transform="nan 0 0'),
        lambda xml: xml.replace('transform="1 0 0', 'transform="1 0'),
    ],
    ids=["entities", "cut short", "missing object", "not a number", "short matrix"],
)
def test_a_damaged_or_hostile_3mf_is_refused(tmp_path, spoil):
    bad = repack(model_files.knob_3mf(tmp_path), tmp_path / "bad.3mf", **{MAIN_MODEL: spoil})

    with pytest.raises(ModelFileError) as refusal:
        read_model(bad)
    assert refusal.value.kind == "request"


def test_an_object_inside_itself_is_refused(tmp_path):
    def loop(xml):
        return xml.replace('p:path="/3D/Objects/object_1.model" objectid="1"', 'objectid="3"')

    bad = repack(model_files.knob_3mf(tmp_path), tmp_path / "loop.3mf", **{MAIN_MODEL: loop})

    with pytest.raises(ModelFileError, match="nested too deeply"):
        read_model(bad)


@pytest.mark.parametrize("name, content", [("a.stl", b"\0" * 300), ("a.stl", b"solid\nvertex 1 2\n"), ("a.3mf", b"PK"), ("a.obj", b"v 1 2 3")])
def test_other_files_are_refused(tmp_path, name, content):
    (tmp_path / name).write_bytes(content)

    with pytest.raises(ModelFileError):
        read_model(tmp_path / name)


def test_a_copied_project_names_nobody_by_id(tmp_path):
    source = model_files.project_3mf(tmp_path)
    copy = tmp_path / "copy" / "model.3mf"
    copy_3mf(source, copy)

    with zipfile.ZipFile(source) as before, zipfile.ZipFile(copy) as after:
        assert after.namelist() == before.namelist()
        assert b"1000000001" in before.read(MAIN_MODEL)
        everything = b"".join(after.read(name) for name in after.namelist())
    assert b"UserId" not in everything and b"1000000001" not in everything and b"1000000002" not in everything
    assert read_model(copy).attribution == read_model(source).attribution
