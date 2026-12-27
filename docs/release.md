# The released app

`scripts/release-build.sh` builds the app as it is released, with its own Python inside it, into `app/build/release/3-DPO.app`. `scripts/release-notarize.sh` then has Apple notarize it and puts it in a disk image. `scripts/release.sh` does both as part of a release, below. The check runs none of them.

## What is inside

`scripts/bundle-python.sh` puts the runtime together: Python 3.12.16 from python-build-standalone (the version and checksum are pinned in the script), the packages in `uv.lock`, each checked against its sum there, and `src/threedpo`. It goes in `Contents/Resources/python`. It is about 407 MB of the app's 421 MB, and the app is about 143 MB zipped. Apple silicon only.

- Left out: pip, Tcl/Tk, headers, tests, editor hints, and the `threejs_materials` pictures of wood and metal (86 MB), which are for drawing parts and which the toolkit does not use.
- Every module is compiled when the bundle is made, and the app starts Python with `-B`. A module compiled later would be a new file in the app and would break its signature.
- The repository's `printer.toml` is not in it. A new design starts with the app's usual printer.
- The script stops if anything inside names a folder on the Mac that built it, or would load a library from outside the app and macOS.

A released app looks for Python only inside itself, unless `THREEDPO_PYTHON` or `THREEDPO_ROOT` names another. A development build has none inside and uses the repository's environment.

## Signing

The argument is the identity: `scripts/release-build.sh "Developer ID Application: …"`. Everything is signed from the inside out with the hardened runtime. With an identity the interpreter gets no entitlement, because every library has the same team. Signed ad hoc there is no team, so the interpreter alone gets `com.apple.security.cs.disable-library-validation`; without it Python can load none of its packages, which was tried. Nothing needs an exception for generated code.

The app is `io.github.dhaulagiri.3dpo`, after the GitHub account the repository is under, and its extensions and helpers are named under it. A design is the type `io.github.dhaulagiri.3dpo.design`. Changing either after a release would leave people's settings and files behind.

### The certificate

Only the Apple Developer account holder can make a Developer ID certificate. In Xcode, Settings › Accounts, choose the team, Manage Certificates, and from + choose Developer ID Application. It goes into the login keychain with its private key, and `security find-identity -v -p codesigning` lists it. Keep a copy of it with its key (exported as .p12) somewhere safe: Apple allows only a few, and an app signed with a lost one cannot be updated under the same signature. Its name, which the person's legal name is part of, can be read from any copy of the app.

### Notarizing

notarytool signs in with an app-specific password for the Apple account (made at account.apple.com, Sign-In and Security), saved once in the keychain under the name the script uses:

```sh
xcrun notarytool store-credentials "3-DPO notary" --apple-id <the account's email> --team-id <the team>
```

`scripts/release.sh` runs both scripts for a release. Either can also be run by hand, `scripts/release-build.sh "Developer ID Application"` and then `scripts/release-notarize.sh`.

The app is notarized first and its ticket stapled to it, so a copy taken out of the disk image opens without asking Apple. Then the disk image is signed, notarized and stapled. It is `app/build/release/3-DPO-<version>.dmg`. If Apple refuses either, the script prints Apple's log of why.

## Releases and updates

A release is made on the owner's Mac, which has the keys, from `main` with nothing changed:

```sh
scripts/release.sh
scripts/release.sh --publish
```

The first command gathers the notes in `changes/` (`changes/README.md` says how one is written), and adds them to `CHANGELOG.md`. It takes the day's date as the version, raises the build number by one, commits both into `app/project.yml` as "3-DPO <version>", builds, signs and notarizes, and makes a draft release on GitHub. Nobody but the repository's owner sees a draft. Try its disk image, then publish it with the second command, which pushes the commit to `main`, tags it `v<version>` and publishes the draft. If the first command stops on the way, the release commit is only on this Mac, and the script says how to take it away. If the second stops, run it again: it carries on from what is already pushed and tagged.

A release has three marks:

- **The version** is the date it was made ready, such as `2026.12.27`, with no zeros in front (`2027.1.5`). A second release that day is `2026.12.27.1`. The first release, 0.1.0, came before this.
- **The build number** goes up by one with each release. Sparkle compares it, and nothing else, to tell which release is newer.
- **The commit** is written into the app by `scripts/release-build.sh`, and the About window shows it after the version: "Version 2026.12.27 (c707d3d)".

Whether an app can open a design saved by a newer one is not told from the version but from `PackageLayout.revision`.

The app finds updates with [Sparkle](https://sparkle-project.org) 2.11.1, which is in `app/project.yml` and only in the app target. Only a released app has the Info.plist entries it needs, which `scripts/release-build.sh` writes: the address of the list of releases, `appcast.xml` on the newest GitHub release, the public half of the key the updates are signed with (`scripts/release/sparkle-public-key`), and three that say what is checked. Without the first two, as in every other build and every launch with stand-ins, Sparkle does not start and Check for Updates… is greyed out. Sparkle asks the person on the second launch whether to look for updates by itself, about once a day, and installs one only when they agree.

Each update is checked twice before it is installed: its EdDSA signature against the key in the app, before it is unpacked, and its code signature against the app's own team. The list of releases is signed with the same key and names the app, and a copy released after 0.1.0 takes no list that is not or does not; `scripts/release.sh` stops if the one it made is not signed. Sparkle's `generate_appcast` signs the list because the app asks for it, so a list changed by hand has to be made again. The private half of the key is in the login keychain, under the account `3-DPO`, where Sparkle's `generate_appcast` finds it. Keep the copy exported from it (`generate_keys --account 3-DPO -x <file>`) with the certificate's .p12: without the key, no installed copy will accept another update.

The list of releases has only the newest one. It also has an update from the release before, which carries only the files that changed, so a release that leaves Python alone is a few megabytes rather than the whole disk image. A copy older than that downloads the whole image.

The sources of the LGPL libraries (`scripts/release/sources.txt`) are downloaded once into `app/build/release-sources`, checked against their sums and put beside every release.

Xcode's own download of Sparkle hung on the owner's Mac, while curl fetched the same file at once. If it hangs again, put the file Sparkle's `Package.swift` names, after checking its sum against the one there, into `~/Library/Caches/org.swift.swiftpm/artifacts/` under the name Xcode's lock file in `$TMPDIR` has, without `.lock`.

## Programs the app installs for a person

The setup window and Settings offer to install Bambu Studio, Claude Code and Codex when they are missing. None of them is in the app. Each is fetched from its maker after the person agrees to that one install, with the address and, for an agent, the command in front of them. The addresses, commands and team identifiers are in `EngineBridge/Install/MakerDownloads.swift`. **Read the pages below again before each release.**

All read on 2026-12-24:

| Program | Fetched from | Where that was found |
|---|---|---|
| Bambu Studio | The one Mac disk image in the newest release, from `https://api.github.com/repos/bambulab/BambuStudio/releases/latest`. On that day v02.09.02.65, 255,390,572 bytes | Bambu Lab's own GitHub releases. Its download page refuses automatic reading (403), and that was not worked around. |
| Claude Code | `https://claude.ai/install.sh`, run as `/bin/bash install.sh` | `https://code.claude.com/docs/en/setup` |
| Codex | `https://chatgpt.com/codex/install.sh`, run as `CODEX_NON_INTERACTIVE=1 /bin/sh install.sh` | `https://learn.chatgpt.com/docs/config-file/environment-variables` |

The makers' pages pipe the script straight into the shell; the app saves the same script first and runs it unchanged.

**Bambu Connect is not downloaded.** Bambu Lab gives no lasting address for the newest version, so a button opens its page, `https://wiki.bambulab.com/en/software/bambu-connect`, in the person's browser, and they install it from there. When they come back to 3-DPO it looks whether anything that was missing is there now. It does not check who signed a program the person installed. That page refused automatic reading (402), so open it by hand before a release and see that it still offers the Mac version.

### Who signed them

| Maker | Apple team | Identifiers | Where that was found |
|---|---|---|---|
| Bambu Lab (Shanghai Lunkuo Technology Co., Ltd) | `T3UBR9Y3B2` | `com.bambulab.bambu-studio` | Read from the signature of a genuine installed copy |
| Anthropic PBC | `Q6L2SF6YDW` | `com.anthropic.claude-code` | Stated on Anthropic's setup page, and the same in a genuine copy |
| OpenAI OpCo, LLC | `2DC432GLL2` | `codex` | Read from a genuine copy; OpenAI's pages do not state it |

### What is checked

- Only HTTPS, and only from the hosts listed for that program, each time a server passes the download on. Each download has a new, empty folder of its own, deleted afterwards.
- Bambu Studio is also compared with the SHA-256 sum GitHub gives for the file.
- An app's signature must be whole, from that team and identifier, and notarized by Apple. This is checked in the disk image before anything is copied, and again on the copy before it appears under its name. If it fails, nothing is copied and the download is deleted.
- An agent's installer is a script, which carries no signature, so what vouches for it is that it came over HTTPS from its maker's address. It runs as the person, with no administrator rights, no terminal to ask for a password in, and none of the app's own environment. The program it leaves is checked like an app before 3-DPO uses it, and is removed if it fails. Until it has passed, 3-DPO will not use it, even after a restart.
- **What that does not cover:** the script fetches the program by itself, and Anthropic's also runs it once to finish the install. That happens before 3-DPO can check the signature. Anthropic's script compares the program with a sum Anthropic publishes.
- Something already at that place is never replaced, moved or stopped.

No real download or install has been made with this code. The tests and `THREEDPO_SCRIPTED_INSTALL` use files made on the spot. The signature check has been tried on genuine copies of the three programs, which pass, and on a program signed by nobody in particular, which does not. Before a release, install each program on a Mac or a new user account that has none of them.

## How the app uses an agent

It runs the person's own installed and unmodified program, under the account they signed in to with that program. It has no sign-in of its own and never opens the file a sign-in is kept in.

### The Codex folder

The app keeps Codex's settings and conversations apart from the person's own, in `~/Library/Application Support/3-DPO/Codex`, by setting `CODEX_HOME`, which OpenAI documents (`https://learn.chatgpt.com/docs/config-file/environment-variables`, read 2026-12-24). The app used to put a link there to the sign-in in `~/.codex/auth.json`. No page of OpenAI's describes such a link, and its page on signing in for automation warns against sharing one `auth.json` between jobs that run at once. So the link is gone, and one left by an earlier version is removed without touching the file it led to.

Codex documents a sign-in as belonging to its `CODEX_HOME`, so a person signs in once for 3-DPO, with Codex's own command, which Settings shows:

    CODEX_HOME="$HOME/Library/Application Support/3-DPO/Codex" codex login

The app only looks whether an `auth.json` is there. It does not open it.

### A person's own API key

A key is kept in the login Keychain, one item for each agent, not synchronized. It is read when an agent starts and handed to that one process, as its maker documents (read 2026-12-24):

- **Claude Code**: `ANTHROPIC_API_KEY` in its environment, which it always uses when run with `-p` (`https://code.claude.com/docs/en/authentication`). `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB=1` tells it to keep the key from the commands and tool servers it starts, so from the app's tool relay too (`https://code.claude.com/docs/en/env-vars`). macOS can let other programs run by the same person read a process’s environment. The sandbox that designs are built in does not.
- **Codex**: over its input, with `account/login/start` of type `apiKey` (`https://learn.chatgpt.com/docs/app-server`). `cli_auth_credentials_store = "ephemeral"` keeps it in that process's memory (`https://learn.chatgpt.com/docs/auth`). These sessions have a folder of their own, `3-DPO/Codex with API key`.

If a key is chosen and none is saved, the agent does not start. It does not fall back to the sign-in, which would spend something the person did not choose.

The key is not written anywhere else. Tests look for a made-up one in the saved document, the session's record, the working folder, the traffic recording, the arguments and the environment of the workers that build and slice. Another test holds the places where the code can read the key to three: the Keychain and the two agents. What an agent prints has the key taken out before anything else sees it, unless the agent spells it out over several messages.

No real key has been used, and the Keychain code has not been run: tests keep keys in memory.

### Which model an agent uses

The app names no model itself. Each agent's program is asked which there are, once in a run of the app, when a window or Settings first shows the choice. That starts the program and closes it again. It is sent no prompt. "Default" asks for no model, as before there was a choice. All read on 2026-12-24:

| | Claude Code | Codex |
|---|---|---|
| The list | `models` in its answer to `initialize`, documented as `supportedModels()` (`https://code.claude.com/docs/en/agent-sdk/typescript`) | `model/list` (`https://learn.chatgpt.com/docs/app-server`) |
| Choosing | `--model` (`https://code.claude.com/docs/en/model-config`) | `model` in `thread/start` and `thread/resume` |
| Changing in the middle | "To resume on a model you choose, pass `--model`" | Resuming with another model "emits a warning and applies a one-time model-switch instruction on the next turn" |
| Back to the default | `--model default`, because a resumed session keeps the model it was saved on | The entry `model/list` marks `isDefault` |
| A model it cannot use | `CLAUDE_CODE_DISABLE_MODEL_ACCESS_FALLBACK=1` makes the request fail and not move to another model. The error is `model_not_found`. | The app looks for the model in `model/list`, hidden ones included, before it starts the conversation |
| Another model answers anyway | `model_refusal_fallback`, when a safety check moves the request | `model/rerouted` |

Claude Code can take a model before it lists it, so Settings also takes one by its identifier. Codex turns down what it does not list, so there it is not offered. Settings also has Claude's effort, passed as `--effort` when one is chosen.

So a change applies from the next request and the conversation goes on, with both. The app ends the agent's program and starts it again with the same conversation. In the last case of the table the conversation says which model answered.

Two things are less certain. Anthropic documents the list for its SDK, and the app reads the same message without the SDK, as it does everything else Claude Code says. OpenAI documents no error of its own for a model turned down in the middle of a request, so the app takes an error that names the chosen model for one.

None of this has been tried with the real services: stand-ins answer as the pages say.

## Trying it

`THREEDPO_SCRIPTED=1` with `THREEDPO_SCRIPTED_ENGINE=1` plays the recorded agent and builds and slices for real. The other variables are in `app/App/ScriptedRun.swift` and `ScriptedHandoff.swift`. Copy the app out of the repository first, and take the copy off this Mac's lists afterwards with `scripts/unregister.sh <app>`.

## Licenses

`scripts/release/notices.py` writes the notices from the packages' own metadata and license files. They are in the app as `ThirdPartyNotices.txt` and as `Credits.rtf`, which the standard About window shows. The script stops at a license nobody has read yet.

This is a reading of the licenses by the people building the app, not legal advice. Most ask only that their notice goes along. The rest:

| What | License | What shipping it asks of 3-DPO |
|---|---|---|
| Open CASCADE kernel (in `nanocct`) | LGPL 2.1; its exception covers only what is taken from its headers | Say it is there and under what license, include the text, keep it as separate libraries a person can replace, allow taking the app apart to debug such a change, and give its source, as a copy or by equal access from the same place. |
| `libquadmath` (in SciPy) | LGPL 2.1 or later | The same. |
| `libgfortran`, `libgcc_s` (in SciPy) | GPL 3 with the GCC Runtime Library Exception | The exception lets any program carry them. Include the text. |
| FreeImage (in `nanocct`) | FreeImage Public License 1.0, chosen over the GPL | Include the text and say where the source is. |
| `certifi` | MPL 2.0 | Say where the source is. Changes to the file itself would have to be published. |
| FreeType (in `nanocct` and Pillow) and the JPEG library | FreeType License; IJG | Credit them by name in the documentation. |
| DejaVu, STIX and Relief SingleLine fonts | Bitstream Vera and SIL Open Font licenses | Include the texts; do not sell the fonts on their own. |

None of them changes the license of 3-DPO's own code.

Each GitHub release carries, beside the disk image, the source archives for the LGPL libraries the app ships: Open CASCADE and the GCC release that `libquadmath` comes from, in the exact versions bundled. The notices in the app say so and name the release page. A release is not complete without them.
