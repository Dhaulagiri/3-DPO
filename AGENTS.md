# 3-DPO

Design a part in build123d, slice it for a Bambu Lab printer without the slicer GUI, and hand it to Bambu Connect.

- To design or print a part, read `.claude/skills/design-print/SKILL.md` and follow it step by step. It is written for any agent, not only Claude.
- Designs live in `designs/<name>/part.py`; everything under `designs/<name>/out/` is generated.
- Run the tests with `uv run pytest`.
- Tool versions are in `mise.toml` (Node in `site/.node-version`); `mise install` gets them. Change a version there, not on its own somewhere else.
- `printer.toml` describes the user's printer. Change it only when they say their setup changed.
- Never start a print. `uv run 3dpo send <name>` opens Bambu Connect, where the user clicks Send; run it only when the user asks for a print.

## Changing the code

How the code is laid out and checked is in `docs/architecture.md`. Every commit is one logical change and passes `scripts/check.sh`. These rules hold everywhere:

1. **Do not start a print.** Hand-off stops at Bambu Connect. No code path sends a job to the printer, and no test opens a `bambu-connect://` link. The link opener is passed in. The real one is created only in the app target; everywhere else, including every test, gets the fake from `TestSupport`.
2. **Never run `3dpo send` without `--dry-run`** in tests or scripts.
3. **Do not write a client that presents itself to Bambu's cloud or MakerWorld as official Bambu software, and do not work around a login or download restriction.** No scripted or automated access to MakerWorld. Do not register for or handle the `bambustudioopen` link scheme. Do not store signed download links.
4. **Do not reproduce private keys or certificates** found in Bambu software, and do not use the certificate extracted from Bambu Connect.
5. **Keep other people's work out of the repository.** No downloaded MakerWorld models, and no pictures of them, in commits. Tests that need a mesh or a project file generate one.
6. **Keep personal details out of the repository:** no account names, email addresses, user ids or home-folder paths in code, fixtures, screenshots or recordings. Show paths inside a document as `./` and the home folder as `~`. Scrub a new recording with `scripts/redact_recording.py` before committing it, including the lists of skills, plugins and servers that an agent prints when it starts.
7. **Treat downloaded files as untrusted.** Inspect them in their own empty folder and never execute anything from them. Python that reads them runs as the environment's interpreter with `-I`, not through `uv run`, and in a process separate from the one that holds the document.
8. **Do not ask for Accessibility or Screen Recording permission** as a side effect of a test. UI tests that need a permission are started by a person.
9. **Live agent runs use the person's own Claude or Codex plan.** Tests play back recorded sessions. A live run is only for recording new fixtures and for the milestone run in `scripts/acceptance.sh`.

## Site

`site/` is the public page at https://3dpo.brianrunnells.com, an Astro static site with its own exact-pinned `package.json`.

- Check it with `cd site && pnpm install --frozen-lockfile && pnpm check && pnpm test && pnpm build`; output goes to `site/dist`.
- Vercel hosts it: Root Directory `site`, Node from `site/.node-version`. Nothing deploys from a local machine.
- It has its own design, but keeps the breadcrumb to brianrunnells.com, meets WCAG 2.2 AA, and is complete without JavaScript.
- Describe only what already works.

## In a sandboxed shell

Your commands may run in a sandbox that cannot write outside this folder.

- Run the toolkit as `UV_CACHE_DIR=.3dpo/uv-cache uv run 3dpo ...`, so that uv's cache is inside the project.
- `3dpo slice` cannot finish inside the sandbox, because Bambu Studio's engine stops there without a result. When its error mentions a sandbox, ask to run that command outside it. Do not change the printer presets or slicer settings to work around it: they are not the cause.
