"""Write the notices for everything a released app carries that others made.

    <runtime>/bin/python3 -I -B notices.py <python-build> <the app's licence> <file to write>

scripts/bundle-python.sh runs it with the interpreter it is about to ship. `<python-build>` is the
unpacked python-build-standalone archive with the packages installed in its `install` folder.

It reads what each package says about itself and copies its licence texts. It stops when a package
has no licence text, has a licence nobody has read yet, or brings libraries of others that nobody
has looked at: then read it, and add it to `PLAIN` or to `CONDITIONS` below.
"""

import json
import re
import sys
from importlib.metadata import Distribution, distributions
from pathlib import Path

# Licences that ask for one thing: that the copyright notice and the licence text go along.
PLAIN = {
    "0BSD", "Apache-2.0", "Apache 2.0", "BSD-2-Clause", "BSD-3-Clause", "BSD License", "CC0-1.0", "CNRI-Python", "ISC",
    "Apache Software License", "ISC License (ISCL)", "MIT", "MIT License", "MIT-CMU", "PSF-2.0", "Python-2.0",
    "Python Software Foundation License", "Zlib", "bzip2-1.0.6", "X11",
}

# What a package's metadata leaves out, from reading its licence file.
UNDECLARED = {"ocpsvg": "Apache-2.0"}

# What asks for more than that, or has others' libraries in it: what it is, and what is done about it.
CONDITIONS = {
    "nanocct": (
        "The Open CASCADE geometry kernel (OCCT 8.0.2), and the bindings Python uses it through",
        """The kernel is under the GNU Lesser General Public License 2.1, with the Open CASCADE exception,
which covers only what the bindings take from its header files. 3-DPO uses the kernel unchanged, as separate
dynamic libraries: python/lib/python3.12/site-packages/nanocct/.dylibs/libTK*.dylib inside the app's
Contents/Resources. Its source is at https://github.com/Open-Cascade-SAS/OCCT, tag V8_0_2, and is also
beside the app on 3-DPO's release page, https://github.com/Dhaulagiri/3-DPO/releases. You may change the
kernel, put your own build of those libraries in their place, and take the app apart to find out why
your build does not work. macOS then wants the app signed again. In Terminal, sign the libraries you replaced and
Contents/Resources/python/bin/python3 with "codesign --force --sign -", and then the app; if you leave out
"--options runtime" for python3, it accepts libraries signed by anyone.

The same package has FreeImage 3.19.15 (nanocct/.dylibs/libFreeImage.dylib), used under the FreeImage Public
License 1.0 and unchanged. Its source is at https://github.com/danoli3/FreeImage, tag 3.19.15.

Portions of this software are copyright (C) 1996-2026 The FreeType Project (https://freetype.org). All rights
reserved. This software is based in part on the work of the Independent JPEG Group.""",
    ),
    "scipy": (
        "SciPy, with the run-time libraries of the GNU Fortran compiler",
        """scipy/.dylibs has libgfortran and libgcc_s, under the GNU General Public License 3 with the GCC Runtime
Library Exception, which lets programs of any license use and carry them, and libquadmath, under the GNU Lesser
General Public License 2.1 or later. They are unchanged and are separate dynamic libraries, which you may replace
as described for Open CASCADE above. Their source is at https://gcc.gnu.org/git/gcc.git (GCC 13.4.0), and is
also beside the app on 3-DPO's release page, https://github.com/Dhaulagiri/3-DPO/releases. The text of the
Lesser General Public License 2.1 is printed below under nanocct.""",
    ),
    "certifi": (
        "Mozilla's list of certificate authorities",
        """Under the Mozilla Public License 2.0, and unchanged. Its source is the file itself,
certifi/cacert.pem, and https://github.com/certifi/python-certifi.""",
    ),
    "pillow": (
        "Pillow, with the picture libraries it uses",
        """Portions of this software are copyright (C) The FreeType Project (https://freetype.org), used under the
FreeType License. This software is based in part on the work of the Independent JPEG Group. The other libraries
in PIL/.dylibs are under licenses that ask only for their notices, which are in Pillow's license text below.""",
    ),
    "lib3mf": (
        "lib3mf, which reads and writes 3MF files",
        "Under the BSD 3-Clause License. The library in it is the same project's own.",
    ),
    "matplotlib": (
        "Matplotlib, with its fonts",
        """Matplotlib is under a license of its own like Python's. It is unchanged. The DejaVu and STIX fonts in it are
under licenses that let them be passed on with a program, but not sold on their own.""",
    ),
    "build123d": (
        "build123d, with a font",
        """build123d is under the Apache License 2.0. The font Relief SingleLine in it is under the SIL Open Font
License 1.1, which lets it be passed on with a program, but not sold on its own.""",
    ),
    "tzdata": ("The time zone database", "Under the Apache License 2.0; the database itself is in the public domain."),
}

RULE = "=" * 88


def licence_of(package: Distribution) -> str:
    """The licence a package names, as briefly as it does."""
    data = package.metadata
    if named := UNDECLARED.get(package.name.lower()) or data.get("License-Expression"):
        return named
    if classifiers := [c.split(" :: ")[-1] for c in data.get_all("Classifier") or [] if c.startswith("License :: OSI Approved ::")]:
        return " AND ".join(classifiers)
    return (data.get("License") or "").strip().split("\n")[0]


def home_page(package: Distribution) -> str:
    links = dict(link.split(", ", 1) for link in package.metadata.get_all("Project-URL") or [])
    for wanted in ("source", "source code", "repository", "github", "homepage", "home"):
        for name, link in links.items():
            if name.lower() == wanted:
                return link
    return package.metadata.get("Home-page") or f"https://pypi.org/project/{package.name}/"


def licence_files(package: Distribution) -> list[Path]:
    """Every licence and notice the package installed, whether beside its metadata or in its code."""
    found = []
    for file in package.files or []:
        named = re.match(r"(licen[sc]e|copying|notice|ofl)", file.name, re.IGNORECASE)
        in_metadata = ".dist-info/licenses/" in file.as_posix()
        if (named and file.suffix not in {".py", ".pyc", ".h"}) or in_metadata:
            path = Path(package.locate_file(file))
            if path.is_file():
                found.append(path)
    return found


def main(build: Path, own_licence: Path, out: Path) -> None:
    install = build / "install"
    [site] = install.glob("lib/python3.*/site-packages")
    packages = sorted(distributions(path=[str(site)]), key=lambda p: p.name.lower())
    problems, listed, texts = [], [], []

    # The interpreter, and the libraries in the parts of it that are still there.
    interpreter = json.loads((build / "PYTHON.json").read_text())
    texts.append(("Python", [build / interpreter["license_path"]]))
    listed.append(f"Python {interpreter['python_version']}: {' AND '.join(interpreter['licenses'])}. https://www.python.org")
    libraries = {}
    for name, variants in interpreter["build_info"]["extensions"].items():
        for variant in variants:
            shipped = name in sys.builtin_module_names or list(site.parent.glob(f"lib-dynload/{name}.*so"))
            if shipped and variant.get("license_paths"):
                for path in variant["license_paths"]:
                    library = path.split("LICENSE.")[1].removesuffix(".txt")
                    libraries[library] = (build / path, " AND ".join(variant["licenses"]))
    for library, (path, licence) in sorted(libraries.items()):
        texts.append((f"{library}, in Python", [path]))
        listed.append(f"{library}, in Python: {licence}")
        if unknown := set(licence.split(" AND ")) - PLAIN:
            problems.append(f"{library} (in Python) is under {', '.join(unknown)}")

    for package in packages:
        key, licence = package.name.lower(), licence_of(package)
        files = licence_files(package)
        if not files:
            problems.append(f"{package.name} has no license text")
        if key not in CONDITIONS:
            if not licence or set(re.split(r" AND | OR ", licence)) - PLAIN:
                problems.append(f"{package.name} is under {licence or 'a license it does not name'!r}")
            if [f for f in package.files or [] if f.suffix == ".dylib"]:
                problems.append(f"{package.name} has others' libraries in it")
        listed.append(f"{package.name} {package.version}: {licence}. {home_page(package)}")
        texts.append((f"{package.name} {package.version}", files))
    if missing := CONDITIONS.keys() - {p.name.lower() for p in packages}:
        problems.append(f"no longer among the packages: {', '.join(sorted(missing))}")
    if problems:
        sys.exit("The notices are not complete:\n  " + "\n  ".join(problems))

    parts = [
        "3-DPO AND THE SOFTWARE IN IT",
        "3-DPO itself is under the MIT License:",
        own_licence.read_text().strip(),
        "It contains the software below, made by others. Each part stays under its own license. 3-DPO also works with "
        "programs that are not part of it and that you install yourself, such as Bambu Studio.",
        RULE + "\nPARTS WITH CONDITIONS OF THEIR OWN\n" + RULE,
    ]
    parts += [f"{title}\n\n{text}" for title, text in CONDITIONS.values()]
    parts += [RULE + "\nEVERYTHING IN THE APP\n" + RULE, "\n".join(listed), RULE + "\nLICENSE TEXTS\n" + RULE]
    printed: dict[str, str] = {}
    for name, files in texts:
        for file in files:
            text = file.read_text(encoding="utf-8", errors="replace").strip()
            label = f"--- {name}: {file.name}"
            if text in printed:
                parts.append(f"{label}\nThe same text as {printed[text]}, above.")
            elif text:
                printed[text] = f"{name}: {file.name}"
                parts.append(f"{label}\n\n{text}")
    out.write_text("\n\n".join(parts) + "\n", encoding="utf-8")
    print(f"Notices for Python, {len(libraries)} libraries in it and {len(packages)} packages.")


if __name__ == "__main__":
    main(*map(Path, sys.argv[1:]))
