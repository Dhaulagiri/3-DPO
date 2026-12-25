# The released app

`scripts/release-build.sh` builds the app as it is released, with its own Python inside it, into `app/build/release/3-DPO.app`. The check never runs it. Notarisation, the disk image and updates are not part of it yet.

## What is inside

`scripts/bundle-python.sh` puts the runtime together: Python 3.12.16 from python-build-standalone (the version and checksum are pinned in the script), the packages in `uv.lock`, each checked against its sum there, and `src/threedpo`. It goes in `Contents/Resources/python`. It is about 407 MB of the app's 421 MB, and the app is about 143 MB zipped. Apple silicon only.

- Left out: pip, Tcl/Tk, headers, tests, editor hints, and the `threejs_materials` pictures of wood and metal (86 MB), which are for drawing parts and which the toolkit does not use.
- Every module is compiled when the bundle is made, and the app starts Python with `-B`. A module compiled later would be a new file in the app and would break its signature.
- The repository's `printer.toml` is not in it. A new design starts with the app's usual printer.
- The script stops if anything inside names a folder on the Mac that built it, or would load a library from outside the app and macOS.

A released app looks for Python only inside itself, unless `THREEDPO_PYTHON` or `THREEDPO_ROOT` names another. A development build has none inside and uses the repository's environment.

## Signing

The argument is the identity: `scripts/release-build.sh "Developer ID Application: …"`. Everything is signed from the inside out with the hardened runtime. With an identity the interpreter gets no entitlement, because every library has the same team. Signed ad hoc there is no team, so the interpreter alone gets `com.apple.security.cs.disable-library-validation`; without it Python can load none of its packages, which was tried. Nothing needs an exception for generated code.

## Trying it

`THREEDPO_SCRIPTED=1` with `THREEDPO_SCRIPTED_ENGINE=1` plays the recorded agent and builds and slices for real. The other variables are in `app/App/ScriptedRun.swift` and `ScriptedHandoff.swift`. Copy the app out of the repository first, and take the copy off this Mac's lists afterwards with `scripts/unregister.sh <app>`.

## Licences

`scripts/release/notices.py` writes the notices from the packages' own metadata and licence files. They are in the app as `ThirdPartyNotices.txt` and as `Credits.rtf`, which the standard About window shows. The script stops at a licence nobody has read yet.

This is a reading of the licences by the people building the app, not legal advice. Most ask only that their notice goes along. The rest:

| What | Licence | What shipping it asks of 3-DPO |
|---|---|---|
| Open CASCADE kernel (in `nanocct`) | LGPL 2.1; its exception covers only what is taken from its headers | Say it is there and under what licence, include the text, keep it as separate libraries a person can replace, allow taking the app apart to debug such a change, and give its source, as a copy or by equal access from the same place. |
| `libquadmath` (in SciPy) | LGPL 2.1 or later | The same. |
| `libgfortran`, `libgcc_s` (in SciPy) | GPL 3 with the GCC Runtime Library Exception | The exception lets any program carry them. Include the text. |
| FreeImage (in `nanocct`) | FreeImage Public License 1.0, chosen over the GPL | Include the text and say where the source is. |
| `certifi` | MPL 2.0 | Say where the source is. Changes to the file itself would have to be published. |
| FreeType (in `nanocct` and Pillow) and the JPEG library | FreeType License; IJG | Credit them by name in the documentation. |
| DejaVu, STIX and Relief SingleLine fonts | Bitstream Vera and SIL Open Font licences | Include the texts; do not sell the fonts on their own. |

None of them changes the licence of 3-DPO's own code.

Each GitHub release carries, beside the disk image, the source archives for the LGPL libraries the app ships: Open CASCADE and the GCC release that `libquadmath` comes from, in the exact versions bundled. The notices in the app say so and name the release page. A release is not complete without them.
