"""Gather the notes in changes/ for a release (changes/README.md says how they are written).

    python3 scripts/release/changes.py next <version>
        The version the notes ask for after <version>.
    python3 scripts/release/changes.py write <version> <notes.md> <notes.html>
        Adds the release to CHANGELOG.md, writes its notes as Markdown for the GitHub release and
        as HTML for the update window, and removes the notes it used.
"""

import datetime
import html
import pathlib
import re
import sys

repo = pathlib.Path(__file__).resolve().parents[2]
folder = repo / "changes"
kinds = ("major", "feature", "fix")
headings = {"major": "Changed", "feature": "New", "fix": "Fixed"}


def fail(message: str) -> None:
    sys.exit(f"changes: {message}")


def notes() -> list[tuple[pathlib.Path, str, str]]:
    found = []
    for path in sorted(folder.glob("*.md")):
        if path.name == "README.md":
            continue
        match = re.fullmatch(r"---\nkind: *(\w+)\n---\n(.+?)\n*", path.read_text(), re.S)
        if not match:
            fail(f"{path.name} is not written as changes/README.md shows.")
        kind, text = match[1], " ".join(match[2].split())
        if kind not in kinds:
            fail(f"{path.name} has the kind {kind!r}; it is one of {', '.join(kinds)}.")
        found.append((path, kind, text))
    return found


def next_version(version: str) -> str:
    major, minor, patch = (int(part) for part in version.split("."))
    asked = {kind for _, kind, _ in notes()}
    if not asked:
        fail("There are no notes in changes/, so there is nothing to release.")
    if "major" in asked:
        return f"{major + 1}.0.0"
    if "feature" in asked:
        return f"{major}.{minor + 1}.0"
    return f"{major}.{minor}.{patch + 1}"


def write(version: str, markdown: pathlib.Path, page: pathlib.Path) -> None:
    found = notes()
    groups = [(kind, [text for _, k, text in found if k == kind]) for kind in kinds]
    groups = [(kind, texts) for kind, texts in groups if texts]
    if groups:
        body = "\n\n".join(f"### {headings[kind]}\n\n" + "\n".join(f"- {text}" for text in texts) for kind, texts in groups)
        page_body = "".join(
            f"<h3>{headings[kind]}</h3><ul>" + "".join(f"<li>{html.escape(text)}</li>" for text in texts) + "</ul>"
            for kind, texts in groups
        )
    else:
        body = "The first release."
        page_body = f"<p>{body}</p>"
    markdown.write_text(body + "\n")
    page.write_text(f"<!DOCTYPE html>\n<meta charset=\"utf-8\">\n{page_body}\n")

    changelog = repo / "CHANGELOG.md"
    title = "# Changes\n\nWhat changed in each release of the 3-DPO app, newest first.\n"
    old = changelog.read_text().removeprefix(title) if changelog.exists() else ""
    entry = f"\n## {version}, {datetime.date.today().isoformat()}\n\n{body}\n"
    changelog.write_text(title + entry + old)
    for path, _, _ in found:
        path.unlink()


if __name__ == "__main__":
    match sys.argv[1:]:
        case ["next", version]:
            print(next_version(version))
        case ["write", version, markdown, page]:
            write(version, pathlib.Path(markdown), pathlib.Path(page))
        case _:
            sys.exit(__doc__)
