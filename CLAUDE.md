# 3-DPO

Design anything in build123d, slice it for a Bambu Lab printer without the slicer GUI, and hand it to Bambu Connect.

- To design or print something, follow the `design-print` skill in `.claude/skills/design-print/`.
- Designs live in `designs/<name>/part.py`; everything under `designs/<name>/out/` is generated.
- Run the tests with `uv run pytest`.
- Before changing the code, read `AGENTS.md`: it has the rules that hold everywhere.
- `printer.toml` describes the user's printer. Change it only when they say their setup changed.
