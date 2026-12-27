# Contributing

Bug reports and pull requests are welcome. For anything larger than a fix, open an issue first so the approach can be agreed before you write it. Security problems go through [SECURITY.md](SECURITY.md), not a public issue.

## Setting up

You need a Mac with Apple silicon and macOS 27, Xcode, and [mise](https://mise.jdx.dev). The README's "Building it yourself" section has the commands. The toolkit alone needs only `mise install` and `uv sync`.

## Before you open a pull request

1. Read [AGENTS.md](AGENTS.md). It has the rules that hold everywhere, such as never starting a print, keeping other people's models and personal details out of the repository, and treating downloaded files as untrusted. They apply to people as much as to agents.
2. Make each commit one logical change, with a plain sentence as its message that says what is true after it, such as "The check fails when the app does not build".
3. Run `scripts/check.sh`. It runs the toolkit's tests, builds the app and runs the app's tests. `uv run pytest` runs the toolkit's tests alone. For the site, the commands are under "Site" in AGENTS.md.
4. If people using the app would notice the change, add a note in `changes/`, as [changes/README.md](changes/README.md) shows.

[docs/architecture.md](docs/architecture.md) says how the code is laid out and how it is checked.

## Designs

The designs under `designs/` are the project's own examples. Please do not add models downloaded from MakerWorld or elsewhere, or pictures of them, even where their license would allow it.

## License

The project is under the MIT License, in [LICENSE](LICENSE). By contributing you agree that your work is released under it.
