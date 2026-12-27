# Architecture

3-DPO has two parts: a Python toolkit, `3dpo`, that builds, checks and slices a design, and a Mac app built on top of it. The app runs one Python worker per open document and talks to it in JSON lines, as described in [worker-protocol.md](worker-protocol.md).

The layers of a sliced print are read from its G-code only when someone asks to see them, by a third process that has no network and can write to one folder. The time and filament of a slice never wait for it. The app gets the layers as a binary file, described in `docs/worker-protocol.md`, and drops them together with the print file as soon as the design changes.

## Layout

```
src/threedpo/              the Python toolkit and its worker
  starters/                the ready-made designs a new window offers, each with a picture drawn from it
tests/                     toolkit tests
designs/                   example designs; designs/<name>/out/ is generated
app/
  project.yml              XcodeGen spec; the Xcode project is generated from it, and again by .githooks/ after git changes files
  App/                     app target: document class, app delegate
  ToolRelayHelper/         the helper the agent launches to reach the app's tools
  Packages/ThreeDPOKit/    one Swift package, one target per module
    Sources/Core/            shared types, protocols, and the model the views read and act on
    Sources/DesignDocument/  file package, history, undoable edits
    Sources/AgentKit/        agent sessions for Claude and Codex
    Sources/EngineBridge/    worker client, build and slice, tool server
    Sources/ToolRelay/       what the helper does, as a library
    Sources/ToolRelayCLI/    the helper's command line
    Sources/Viewport/        Metal view, camera, picking
    Sources/MeshImport/      reading model files: metadata and licenses
    Sources/BambuCloud/      the user's Bambu account: signing in, and the filaments in their AMS
    Sources/Session/         one design's life: turns, builds, iterations
    Sources/AppUI/           SwiftUI views and menu commands
    Sources/TestSupport/     scripted agent, fake engine, fake link opener, recorded sessions
    Tests/<Module>Tests/
  Extensions/Thumbnail/    Finder thumbnail
  Extensions/Preview/      Quick Look preview
  UITests/                 XCUITest
scripts/                   the check, the milestone run, release builds and their helpers
site/                      the project's web page
```

One package with a target per module keeps almost all code testable with `swift test` and out of the Xcode project file. The app target stays thin, and the project file is generated from `project.yml`.

## What a module may import

| Module | May import |
|---|---|
| Core | nothing |
| DesignDocument, AgentKit, EngineBridge, Viewport, MeshImport, BambuCloud | Core |
| ToolRelay | Core |
| ToolRelayCLI | ToolRelay |
| Session | Core, DesignDocument, AgentKit, EngineBridge, MeshImport |
| AppUI | Core, Viewport |
| TestSupport | Core, AgentKit, EngineBridge |
| App target | everything |

`Package.swift` declares the same dependencies, and `Tests/ArchitectureTests` reads every source file and fails if a module imports one it may not. Change the table, the manifest and that test together.

`BambuCloud` is Swift and not part of the toolkit because the account is the app's, not a design's: one connection serves every open window, and its pass is kept in the Keychain, which only the app reaches. It uses no library: its web requests go through `URLSession`, and the printer's reports come over MQTT 3.1.1, of which it needs four packets, on a `Network.framework` connection. It only reads. It asks the printer for its state once per connection and then listens, and it sends Bambu's cloud nothing but its own name, `3-DPO/<version>`, as `AGENTS.md` rule 3 asks.

The user's notes on how their prints went (`Core/PrintNotes.swift`) belong to the person and not to a design. The app keeps them in `Print notes.json` in its own folder in Application Support, and `Session` puts the relevant ones straight into a prompt: anything it kept for later in its `SessionRecord` would be saved in the document and shared with it. Only the app target names that file, so tests and launches with stand-ins keep notes in memory. The last fit test piece that was sent of each design, with the user's answer, is kept in the same file.

A fit test piece is a small print that tries one clearance of a design at five steps. Only the design's code knows where its parts meet, so an agent writes `fit_test.py` beside `part.py`, and `threedpo.fittest` does the rest: the steps, the rail, the dots that number them and the checks. `Session+FitTest` makes the piece in a folder and an engine of its own, from copies, so the design, its history and its print file are never touched. The script is saved with the design's source files and makes no iteration. Its print file and its job in Bambu Connect are named as a fit test piece.

An object that is too big for the printer can be cut into pieces. The design stays whole, in its code and for the agent. Where it is cut is a `SplitChoice` beside the code, saved as `split.json` in the document, and `threedpo.split` makes the pieces, their peg holes and the loose pegs from the built solid after every build. The cuts are always numbers and never move by themselves: if a changed object cannot be cut there, `state.splitProblem` says so and nothing is sliced until the user moves the cuts or asks for new ones. `Session+Split` slices the beds one after the other, and each is a `BedPrint` with a file of its own. `state.printFile` is `nil` meanwhile, because no one file is the whole object, and copies, added designs and a designer's own settings wait until it is printed in one piece again.

`AppUI` never imports `Session`. The views read a `DesignState` and call a `DesignActions` protocol, both defined in `Core`; `Session` provides them and tests provide fixtures. `MeshImport` only reads files. Running a mesh operation goes through the worker, and storing attribution goes through the document, and both of those are done by `Session`.

## Checks

`scripts/check.sh` is the one command that says a commit is good. It runs the toolkit's tests, the Swift package's tests and the app's build, and builds the UI tests without running them.

Its steps run side by side: the toolkit's tests while the package is built, then the app's build beside the package's tests, where each test target and each suite of the window's tests has a process of its own. It prints one line for each with how long it took, goes on after a failure, and prints the output of whatever failed at the end. A test that measures time is marked `timed` in pytest, or is in a suite called `…TimedTests` in the package, and runs by itself once the rest has finished, because it fails on a busy Mac. `uv run pytest` alone still runs every toolkit test, one after another.

`Tests/ArchitectureTests` also reads the package's sources for mistakes that have been made more than once, such as starting a process without `ChildProcess` or reading a file as a mapping. `AGENTS.md` lists each of these rules with the check that enforces it.

Tests never start a real agent or print. Agent sessions are played back from recordings in `Sources/TestSupport/Fixtures`; `scripts/redact_recording.py` scrubs a new recording before it is committed, and `--check` says whether one is clean.

Most tests slice with a stand-in for Bambu Studio (`tests/stand_in_slicer.py`). A few slice with the real program, because only it can show what Bambu Studio does with a project, such as whether it flushes between two colours of one filament. They skip themselves where Bambu Studio is not installed. When a question about the slicer comes up, answer it with one more of these tests, not by slicing by hand.

GitHub checks every push and pull request too (`.github/workflows/check.yml`), with the Bambu Studio version the toolkit is written against installed (`.github/actions/bambu-studio`), so the real-slice tests run there as well. At every push the toolkit's tests and the real slices run on an Intel Mac with macOS 26, which GitHub has plenty of. The whole of `scripts/check.sh` needs macOS 27, which only GitHub's Apple-chip Macs have, and those are often all busy, so it runs there only when started by hand from the Actions tab (Check, Run workflow). It runs on the owner's Mac before every merge. GitHub also runs the site's own checks at every push, which `scripts/check.sh` does not. Upgrading Bambu Studio means changing its version in that action and on the Mac together.

### The UI tests

They do the nine steps of the milestone run with the mouse and keyboard, then run the system's own accessibility audit. `scripts/check.sh` builds them but does not run them, because macOS asks for authentication and the tests take over the screen.

Save your designs and quit 3-DPO first: the tests stop at once if it is open. Then, in the repository's folder:

    (cd app && xcodegen generate) && xcodebuild -project app/3-DPO.xcodeproj -scheme 3-DPO -derivedDataPath app/build -destination 'platform=macOS' test

macOS asks for your password or Touch ID, perhaps twice. 3-DPO then opens and closes several times and works by itself; leave the mouse and keyboard alone until Terminal has its prompt back. No agent is started, nothing is sliced, Bambu Connect does not open and nothing prints. Designs called "Block" stay in Open Recent; their files are in `/private/tmp` and can be thrown away.

### Launching with stand-ins

`app/App/AppEnvironment.swift` and the `Scripted…` files beside it say what each variable does: `THREEDPO_SCRIPTED` for the stand-ins, `THREEDPO_SCRIPTED_PROMPT` and `THREEDPO_SCRIPTED_REPORT` for a report on the window and the menus, `THREEDPO_SCRIPTED_INTENTS` to run the Shortcuts actions, and `THREEDPO_SCRIPTED_FILES` for the UI tests' folder. The stand-ins are in the released app as well, because the release is tried with them (`docs/release.md`). Any launch in which something is a stand-in, or in which links are recorded and not opened, has "Test" on its Dock icon.

### The milestone run

`scripts/acceptance.sh claude|codex <report-folder>` runs these steps inside the app with a live agent; `--rehearse` plays the agent's part with a stand-in. A live run uses your own Claude or Codex plan.

1. New design from the prompt "A small-parts tray, 100 x 60 x 25 mm, with three compartments." The design appears, every check passes, and time, grams and meters show.
2. Raise one parameter with its stepper. A new iteration appears and the figures update within 3 seconds.
3. Click a face, choose Ask About This, and ask for a change to that feature. `scripts/acceptance/features.py` checks that the feature changed as asked and that the design's outer size did only what was expected.
4. Go back two iterations. A new iteration appears on top; none is removed.
5. Undo, then redo.
6. Save, quit, reopen. History, conversation and the current design are as they were.
7. Wait for the print file, then press Send to Bambu Connect with the fake link opener in place. The sliced file exists, and the opener received the right Bambu Connect link.
8. Open a generated STL and ask for a 2 mm base. Checks pass.
9. Open a generated design that overhangs and press Turn On Tree Supports. The design is sliced again, the figures say "with supports", the filament goes up, and the overhang check stops warning. No agent turn.

### Other scripts

- `scripts/viewport-benchmark.sh` measures the 3D view on a dense object from `scripts/viewport-parts`. It needs a screen that is awake.
- `scripts/quicklook.sh` checks that the Finder can draw, preview and open a saved design.
- `scripts/unregister.sh` takes a built copy of the app off the Mac's lists again.
- `scripts/release.sh` makes a release: `scripts/release-build.sh` builds the app, `scripts/release-notarize.sh` has it notarized and puts it in a disk image, and Sparkle offers it to installed copies; see [release.md](release.md).
- `site/scripts/export_slices.py` slices what the site's demo shows, in each print quality, and writes its figures and layers. Run it when one of those designs or the starting tray changes, or when slicing does.
- `scripts/social-card.sh` draws the site's social card again from the home page. Run it when the heading, the introduction or the demo changes.
