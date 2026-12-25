# 3-DPO

Describe a part to an AI coding agent, and get it onto a Bambu Lab printer without opening Bambu Studio.

The agent writes the part as [build123d](https://build123d.readthedocs.io) code. `3dpo` checks the geometry, draws a preview, slices it with Bambu Studio's engine running headless, and opens the result in Bambu Connect, where you click Send.

This repository holds the command-line toolkit (`3dpo`) and the Mac app being built on top of it. How the code is laid out and checked is in [docs/architecture.md](docs/architecture.md).

## Using it

Open this folder in Claude Code and ask for a part, for example "design a clip that holds a 7 mm cable and screws to my desk, then print it". The `design-print` skill takes it from there.

The same steps by hand:

```
uv run 3dpo new cable-clip      # start designs/cable-clip/part.py
uv run 3dpo build cable-clip    # export, check, draw out/preview.png
uv run 3dpo slice cable-clip    # slice for the printer in printer.toml
uv run 3dpo send cable-clip     # open the sliced file in Bambu Connect
uv run 3dpo presets             # list filaments and processes
```

## Requirements

- macOS with [uv](https://docs.astral.sh/uv/)
- Bambu Studio installed (only its engine is used; the app never opens)
- Bambu Connect installed and signed in

## Setup

`printer.toml` names the printer, nozzle, build plate and default filament. Edit it when your setup changes.

`ams_slots` under `[printer]` says how many filaments the printer can change between. Left out it is 4, for one AMS; 0 is a printer without an AMS.

## Several colours

A design can be several bodies, each with a name and a colour, and each is printed in its own filament from the AMS. The preview shows the colours, and `3dpo slice` says what each filament uses, how often the printer changes between them, and how much filament the changes waste. That depends on where the colours are: `designs/horned-dinosaur` takes 38 minutes and 17.9 g in one colour. In three it first took 4 hours 52 minutes and 87 g, of which 68 g was waste. With its cream moved into whole layers it takes 1 hour 26 minutes and 31.9 g, of which 14.2 g is waste.

A body is printed in the default filament and in the colour the design gives it. To print it in another without changing the design, name the body in `printer.toml`. In a document of the app that is the design's own file; in this folder it goes for every design with a body of that name.

```toml
[bodies]
horns = { colour = "#FFFFFF" }
pupils = { colour = "#1A1A1A", filament = "Bambu PLA Matte" }
```

The colours only say which filament is which. You match them to what is loaded in the AMS when you send, in Bambu Connect.

## How sending works

The printer stays in normal cloud mode, so Bambu Handy keeps working. Bambu Connect is the only sanctioned way for third-party software to start a print in that mode, and it needs you to confirm the import and click Send. Fully unattended printing would need the printer in LAN Only + Developer Mode, which this project does not use.

## Limits

One part per print, in one filament or in up to as many as the AMS has slots. An imported mesh is in one. The slicer runs with its own settings folder under `.3dpo/`, so presets you customised inside Bambu Studio are not picked up; use `--set` or `printer.toml` instead.
