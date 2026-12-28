<p align="center"><img src="docs/images/icon.svg" width="128" alt="3-DPO icon: an orange printed part with dimension marks in a speech bubble"></p>

<h1 align="center">3-DPO</h1>

<p align="center">Describe a part and 3D print it on your Bambu Lab printer</p>

<p align="center"><a href="https://github.com/Dhaulagiri/3-DPO/releases/latest"><img src="https://img.shields.io/github/v/release/Dhaulagiri/3-DPO?label=Download%20for%20macOS&amp;logo=apple&amp;color=blue" alt="Download the latest version for macOS"></a></p>

3-DPO is a Mac app for Bambu Lab printers. Describe what you need to Claude or Codex, or start from a picture. The app builds the design, lets you inspect and adjust it in 3D, then slices it and opens the file in Bambu Connect. You click Send there.

![A bumblebee in yellow, black and cream, shown sliced up to layer 205 of 300 so that its infill can be seen, with the prime tower behind it, beside its print time, filament in grams, print quality and measurements](docs/images/app-demo.png)

*The demo on the [project's page](https://3dpo.brianrunnells.com). The layers, time and filament come from a real slice for a Bambu Lab P2S.*

Claude or Codex writes each design as [build123d](https://build123d.readthedocs.io) code: a Python file you can read and edit. 3-DPO checks the geometry, slices it with Bambu Studio's engine in the background, and opens the result in Bambu Connect. You click Send there.

How the code is laid out and checked is in [docs/architecture.md](docs/architecture.md).

## Requirements

- A Mac with Apple silicon, running macOS 27 or later
- Bambu Studio and Bambu Connect, both free from Bambu Lab, with Bambu Connect signed in
- Claude Code or Codex, signed in with your own account. The app runs it for you and uses that account; you never work in it directly.

## Getting the app

Download the disk image from [the latest release](https://github.com/Dhaulagiri/3-DPO/releases/latest), open it and drag 3-DPO into your Applications folder. The second time you open it, it asks whether to check for updates automatically; 3-DPO > Check for Updates… also checks. What changed in each version is in [CHANGELOG.md](CHANGELOG.md).

The first time it opens, it checks for Bambu Studio, Bambu Connect and Claude Code or Codex, and says where to get any that are missing.

### Building it yourself

To build it from this repository you also need Xcode and [mise](https://mise.jdx.dev), which installs the versions of Python, uv, XcodeGen, Node and pnpm in `mise.toml`:

```
mise install
uv sync
git config core.hooksPath .githooks
(cd app && xcodegen generate)
xcodebuild -project app/3-DPO.xcodeproj -scheme 3-DPO -derivedDataPath app/build -destination 'platform=macOS' build
open app/build/Build/Products/Debug/3-DPO.app
```

The `git config` line makes git remake the Xcode project after a pull, a checkout or a commit, so a project open in Xcode always has every source file. A copy built this way does not check for updates.

## Making a design

1. Choose File > New. To start without an agent, pick one of the ready-made designs in the window and change its sizes in the Design tab.
2. Describe the object with its measurements, for example "A small-parts tray, 4 × 2.5 × 1 in, with three compartments", and press Return. Or drop a picture on the window or on the app's Dock icon and say what to make from it: a logo or a drawing to trace, a photo of an object to copy, or a sketch with its sizes written on it.
3. Turn the design to look at it. Click a face to ask for a change to it, or change a measurement in the Design tab.
4. The print time and filament appear beside the design after each change. Print Quality in the Design tab chooses between Draft, Standard, Fine and Strong. When they look right, click Send to Bambu Connect, then click Send there to start the print.

## Without the app

The app is built on a command-line toolkit, `3dpo`, which you can also use on its own. It needs uv and Bambu Studio. Open this folder in Claude Code or Codex and ask for a design, and the agent follows the `design-print` skill. Or run the steps yourself:

```
uv run 3dpo new cable-clip      # start designs/cable-clip/part.py
uv run 3dpo build cable-clip    # export, check, draw out/preview.png
uv run 3dpo slice cable-clip    # slice for the printer in printer.toml
uv run 3dpo slice cable-clip --quality strong   # or draft, standard, fine
uv run 3dpo slice cable-clip --copies 4         # several of it on one bed
uv run 3dpo slice cable-clip --with fox-keychain:2   # other designs beside it
uv run 3dpo send cable-clip     # open the sliced file in Bambu Connect
uv run 3dpo presets             # list filaments and processes
uv run 3dpo trace badge logo.png --width 50   # trace a picture into designs/badge/logo.outline.json
```

The sections below are about the toolkit.

## Setup

`printer.toml` names the printer, nozzle, build plate and default filament. Edit it when your setup changes.

`ams_slots` under `[printer]` says how many filaments the printer can change between. Left out it is 4, for one AMS; 0 is a printer without an AMS.

`quality` under `[defaults]` is `standard`, `draft`, `fine` or `strong`. Left out it is `standard`, which slices with `process`. The others choose the layer height, walls and infill themselves: with a 0.4 mm nozzle, Draft has 0.24 mm layers, 2 walls and 10% infill, Fine has 0.12 mm layers, 2 walls and 15%, and Strong has 0.20 mm layers, 5 walls and 30%. `3dpo slice --quality` chooses for one slice.

## Pictures

`3dpo trace` turns a picture, such as a logo or a drawing, into outlines with their holes, at the width or height you give in mm. It writes them beside the design's `part.py` as `<picture>.outline.json`, and the design reads that file, not the picture:

```python
from threedpo import outlines

logo = outlines.load("logo.outline.json").scaled(width=WIDTH)
with BuildPart() as model:
    with BuildSketch():
        insert(logo.faces())
    extrude(amount=THICKNESS)
```

It traces what differs from the picture's background, or what is opaque in a picture with a clear background. `--invert`, `--threshold` and `--transparency` change that. It reads PNG, JPEG, GIF, BMP, TIFF and WebP.

It reads SVG too, and takes the drawing's own shapes instead of tracing pixels: paths, basic shapes, strokes, groups, transforms, `use`, clip paths and simple style sheets. Overlapping shapes are joined, and white on top of a darker shape cuts it. A drawing with something that has no exact edge, such as text that is not turned into outlines, an embedded picture, a mask or a blur, is refused, and the message says what to do. Tracing a PNG of it always works.

## Several colors

A design can be several bodies, each with a name and a color, and each is printed in its own filament from the AMS. The preview shows the colors, and `3dpo slice` says what each filament uses, how often the printer changes between them, and how much filament the changes waste. That depends on where the colors are. `designs/bumblebee` has its stripes, its collar and its wings in bands right across it, so each band costs one change, and only its face shares layers with another color. It takes 1 hour 29 minutes and 37.3 g, with 23 changes that waste 18.8 g. With wings that reach 8 mm further up, beside the head, it took 2 hours 40 minutes and 59.4 g, with 63 changes that wasted 40.2 g; that was sliced before purging into the infill, described next, was turned on.

A print in several filaments is sliced with Bambu Studio's setting "Flush into objects' infill" (`flush_into_infill`) on, so part of what is purged at a change goes into the object's infill, where it cannot be seen. How much is purged at each change stays Bambu Studio's own value. The saving is small, 0.3 g for the bumblebee, because a layer has little infill beside what one change purges. With transparent or very light walls the mixed colors inside may show through; `--set flush_into_infill=0` turns it off. A print in one filament is sliced as before, and an imported project keeps its designer's choice.

A body is printed in the default filament and in the color the design gives it. To print it in another without changing the design, name the body in `printer.toml`. In a document of the app that is the design's own file; in this folder it goes for every design with a body of that name.

```toml
[bodies]
horns = { colour = "#FFFFFF" }
pupils = { colour = "#1A1A1A", filament = "Bambu PLA Matte" }
```

The colors only say which filament is which. You match them to what is loaded in the AMS when you send, in Bambu Connect.

## How sending works

The printer stays in normal cloud mode, so Bambu Handy keeps working. Bambu Connect is the only sanctioned way for third-party software to start a print in that mode, and it needs you to confirm the import and click Send. Fully unattended printing would need the printer in LAN Only + Developer Mode, which this project does not use.

## Limits

One bed holds one design, several copies of it, or several designs side by side, in up to as many filaments in all as the AMS has slots. An object too big for the bed can be cut into pieces that print separately, with `3dpo slice --split`. An imported model starts in one filament, and the agent can give pieces of it colors of their own. An imported project sliced with its designer's settings keeps the filaments its designer gave it, and each can be given another color. The slicer runs with its own settings folder under `.3dpo/`, so presets you customized inside Bambu Studio are not picked up; use `--set` or `printer.toml` instead.

## Contributing

[CONTRIBUTING.md](CONTRIBUTING.md) says how to set up, check a change and send it. Report a security problem privately, as [SECURITY.md](SECURITY.md) describes.
