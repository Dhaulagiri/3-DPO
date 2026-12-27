# 3-DPO

Design anything in build123d, slice it for a Bambu Lab printer without the slicer GUI, and hand it to Bambu Connect.

- To design or print something, read `.claude/skills/design-print/SKILL.md` and follow it step by step. It is written for any agent, not only Claude.
- Designs live in `designs/<name>/part.py`; everything under `designs/<name>/out/` is generated.
- Run the tests with `uv run pytest`.
- Tool versions are in `mise.toml` (Node in `site/.node-version`); `mise install` gets them. Change a version there, not on its own somewhere else.
- `printer.toml` describes the user's printer. Change it only when they say their setup changed.
- Never start a print. `uv run 3dpo send <name>` opens Bambu Connect, where the user clicks Send; run it only when the user asks for a print.

## Changing the code

How the code is laid out and checked is in `docs/architecture.md`. Every commit is one logical change and passes `scripts/check.sh`. A change people using the app would notice adds a note in `changes/`, as `changes/README.md` shows; it is what the next release tells them. These rules hold everywhere:

1. **Do not start a print.** Hand-off stops at Bambu Connect. No code path sends a job to the printer, and no test opens a `bambu-connect://` link. The link opener is passed in. The real one is created only in the app target; everywhere else, including every test, gets the fake from `TestSupport`.
2. **Never run `3dpo send` without `--dry-run`** in tests or scripts.
3. **Do not write a client that presents itself to Bambu's cloud or MakerWorld as official Bambu software, and do not work around a login or download restriction.** No scripted or automated access to MakerWorld. Do not register for or handle the `bambustudioopen` link scheme. Do not store signed download links.
4. **Do not reproduce private keys or certificates** found in Bambu software, and do not use the certificate extracted from Bambu Connect.
5. **Keep other people's work out of the repository.** No downloaded MakerWorld models, and no pictures of them, in commits. Tests that need a mesh or a project file generate one.
6. **Keep personal details out of the repository:** no account names, email addresses, user ids or home-folder paths in code, fixtures, screenshots or recordings. Show paths inside a document as `./` and the home folder as `~`. Scrub a new recording with `scripts/redact_recording.py` before committing it, including the lists of skills, plugins and servers that an agent prints when it starts.
7. **Treat downloaded files as untrusted.** Inspect them in their own empty folder and never execute anything from them. Python that reads them runs as the environment's interpreter with `-I`, not through `uv run`, and in a process separate from the one that holds the document.
8. **Do not ask for Accessibility or Screen Recording permission** as a side effect of a test. UI tests that need a permission are started by a person.
9. **Live agent runs use the person's own Claude or Codex plan.** Tests play back recorded sessions. A live run is only for recording new fixtures and for the milestone run in `scripts/acceptance.sh`.

### Rules a check enforces

Each of these is easy to break from inside one file, and most were broken more than once before the check was added. Breaking one fails `scripts/check.sh`, and the check's message says what to use instead. When a mistake keeps coming back, add a row here together with the check that stops it, not a row without one.

| Rule | What enforces it |
|---|---|
| A module imports only what the table in `docs/architecture.md` allows. | `ArchitectureTests/ImportTableTests.swift` |
| Nothing in the views is animated, colored text is only a symbol's, and nothing opens with `DisclosureGroup`. | `ArchitectureTests/AccessibilityRulesTests.swift` |
| Claude changes files without a card only in the design's working folder, never its own settings, reads no settings it finds, gets no flag that skips cards, and has no shell. Codex's commands read and change only the working folder and a temporary folder of their own, have no internet, and ask the user for anything more. Codex is not started unless it says it took those limits. | `AgentKitTests/AgentPolicyTests.swift` |
| Only `ChildProcess` in Core starts a process or writes to one. Agents and workers are started, read and stopped the same way. | `ArchitectureTests/ProcessRulesTests.swift` |
| A design's queued work changes the document only with the ticket its job was given, and none runs once the design is closed. | `SerialWork.Ticket` can be made only by the queue; `ArchitectureTests/QueuedWorkRulesTests.swift` |
| No file is read as a mapping, and only `DesignPackage+Files.swift` touches a `FileWrapper`'s raw contents. | `ArchitectureTests/FileReadingRulesTests.swift` |
| A mesh file whose numbers cannot be true is refused when it is read. | `ViewportMesh.init(data:)`, and its tests in `CoreTests` |
| Every slice is checked against the AMS slots by `too_many_filaments` in `config.py`, and Bambu Studio is never started with more filaments than that. | `headless.run`; `tests/test_project_slice.py`, `tests/test_slicer.py` |
| A document the first release saved opens in every later version. A change that lets a document hold what an earlier app cannot read raises `PackageLayout.revision`, so that the earlier app says the document is newer and not that it is damaged. | `DesignDocumentTests/Fixtures/v0.1.0.3dpo`, saved by that release and never written again; `DesignDocumentTests/PackageTests.swift`, `SessionTests/DocumentTests.swift` |
| A mesh that replaces another keeps the camera. The 3D view is fitted to a new mesh only when the design marks it with `DesignState.meshShownWhole`, as it does for an imported model or one that was resized. | `ViewportView` fits a new mesh only then. Apart from Zoom to Fit, the view is fitted in `WindowModel` alone: when the part's size changes a great deal, when the number of copies changes, and when another bed is shown. |

## Site

`site/` is the public page at https://3dpo.brianrunnells.com, an Astro static site with its own exact-pinned `package.json`.

- Check it with `cd site && pnpm install --frozen-lockfile && pnpm check && pnpm build && pnpm test`; output goes to `site/dist`, and one test reads the pages there.
- `site/vercel.json` has the headers every file is sent with. The pages have no script or handler written into them and load nothing from another site, and the headers refuse both, so a change that needs either changes that file as well.
- Vercel hosts it: Root Directory `site`, Node from `site/.node-version`. Nothing deploys from a local machine.
- It has its own design, but keeps the breadcrumb to brianrunnells.com, meets WCAG 2.2 AA, and is complete without JavaScript.
- Describe only what already works.

## In a sandboxed shell

Your commands may run in a sandbox that cannot write outside this folder.

- Run the toolkit as `UV_CACHE_DIR=.3dpo/uv-cache uv run 3dpo ...`, so that uv's cache is inside the project.
- `3dpo slice` cannot finish inside the sandbox, because Bambu Studio's engine stops there without a result. When its error mentions a sandbox, ask to run that command outside it. Do not change the printer presets or slicer settings to work around it: they are not the cause.
