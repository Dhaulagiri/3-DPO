---
name: design-print
description: Design a 3D-printable object from a description, check it, slice it for the user's Bambu Lab printer, and hand it to Bambu Connect for printing. Use when the user asks to design, model, make or print a physical object or design.
---

# Design an object and send it to the printer

This project turns a description into a print on the user's Bambu Lab printer without opening a slicer. You write the design as build123d code; the `3dpo` command checks it, slices it, and hands the result to Bambu Connect, where the user clicks Send. Run every command from the project root with `uv run 3dpo ...`.

A CAD kernel will happily report a wrong object as valid. The checks in this workflow exist to catch that before plastic is used, so do not skip or weaken them.

## 1. Pin down what the object must be

Work out the purpose, the dimensions that matter, and how the object is loaded or attached. If the object must fit an existing object (a cable, a screw, a shelf edge), you need measured numbers: ask for them instead of guessing. Infer everything that does not affect fit, and say what you assumed.

If the user gave a picture, read "Pictures" below first.

## 2. Start the design, name its parameters and write the expectations first

```
uv run 3dpo new <name>        # creates designs/<name>/part.py
```

Before modelling, fill in the top of `part.py`, as in `designs/cable-clip/part.py`.

**Parameters.** Put every value the user might want to change in the parameters block at the top of the file. Use one `UPPER_CASE = <number>` per line, at module level, before the model. Give each a trailing comment with its sensible range (`# 1.2..4`) and, when it is not mm, its unit (`# deg, 0..45` or `# count, 1..8`). Name derived values in `lower_case` and compute them from parameters; never assign a parameter from an expression. Do not hold parameters in dicts, tuple unpacking, or assignments inside `with` or `for` blocks. Do not leave dimensions as literals in the modelling code. A parameter must do what its name says: a `ROWS` parameter must make that many rows.

These lines become the user's controls in the 3-DPO app, and they are what makes a later "make it 5 mm longer" a one-line change.

**Expectations.** Write `EXPECT` directly below the parameters, as expressions over them:

- `size`: the finished bounding box in mm, from the parameters that set the outer dimensions.
- `volume`: your hand estimate in mm3 (add up the main solids, subtract the main holes), written as arithmetic on the parameters, with a margin: `(0.95 * v, 1.05 * v)`.

Work the formulas out from the requirements, not from the model. An estimate made independently is what catches an object that is the right size but the wrong shape, such as a missing pocket or a boss that became a hole. Written over the parameters, it goes on catching that when a parameter changes. Never adjust `EXPECT` to match the model unless you have found an error in your own arithmetic.

## 3. Model it for printing

Model with build123d from the parameters, and assign the finished shape to `part`. The part prints in the orientation you model it, with Z up.

- An animal, a figure or another organic shape is sculpted, not built from CAD solids. Read `src/threedpo/templates/SCULPT-GUIDE.md` first. Keep its details even if they need supports: slice it with `--set enable_support=1` and tell the user.
- Give it a flat underside that rests on the bed.
- Keep overhangs to 45 degrees or less. Under a ledge use a chamfer, not a fillet; give round profiles straight sides down to the base.
- If the object has a front, such as a creature, a sign or a stand, say which side it faces with `FRONT = "-Y"` below `EXPECT`: `"+X"`, `"-X"`, `"+Y"` or `"-Y"`. The app and the preview then show it from there. Otherwise leave the line out.
- Walls at least 1.2 mm; 2 mm or more for anything that takes load.
- Layers bond weakly to each other. Orient the object so hooks, clips and snap arms flex along the layers, not across them.
- Clearances for parts that mate: about 0.2 mm per side for a sliding fit, 0.1 mm for a press fit. Small holes print slightly undersized, so add 0.2 mm to a hole's diameter.

**Several colours.** Only when the request needs them. Make one body for each piece of colour, cut each out of the one it sits in so that they touch and never overlap, and gather them:

```python
eyes.label, eyes.color = "eyes", Color("black")
part = Compound(children=[body, eyes])
```

- Write `Compound(children=[...])`; without `children=` the names and colours are lost. Cutting, joining and mirroring lose them too, so set the label and colour last.
- Read `src/threedpo/templates/COLOR-GUIDE.md` before you design or change anything in more than one colour. It has layouts that cost little.
- At most four colours, one for each slot of the AMS, and fewer if the request allows. Bodies in the same colour share a filament.
- If you know which filaments are loaded in the printer, for instance because the 3-DPO app listed them, take the colours from those, with their `#RRGGBB` exactly, so the print uses what is loaded. A colour that is not loaded is allowed; tell the user to load it before printing. An object in one piece takes its colour from `colour = "#RRGGBB"` under `[defaults]` in its `printer.toml`.
- Every layer with two colours in it costs about one change of filament, and every change half a gram to a gram and one and a half to two minutes. A band right across the object costs one change however tall it is, so stack the colours in bands, keep details such as a face or lettering within a few shared layers, and start and end each colour where a layer starts. The same colour spread up a tall side costs hours. Read `designs/bumblebee` for how: it takes an hour and a half with 23 changes, just over the 20 above which the check `colour changes` warns, and with wings that share 8 mm more of its height with the head it took 2 hours 40 minutes with 63. After a build read the check `colour changes`, which counts the changes and names the piece that costs most. If it warns, rework the layout, or if the request needs it, tell the user what it costs and offer a cheaper layout.
- A small feature in another colour, such as an eye, costs a change on every layer it passes through: its height sets the cost, not its size. Keep it short, or show it by shape alone.
- Eyes, spots and lettering are inlays in a face that shows, at least 0.6 mm deep and with no line under 0.8 mm wide. Do not wrap an object in a thin shell of colour.
- `EXPECT` is about the whole object. Leave out `solids`.

When you change one copy of a repeated feature, such as one hole of four, give that copy its own parameter: either an absolute value (`CENTER_BOSS_HEIGHT = 12`) or an offset (`CENTER_BOSS_EXTRA = 4`) with a `lower_case` derived value. Do not write `BOSS_HEIGHT + 4` in the model.

The installed build123d is 0.15. If you are unsure of an API, check it (`uv run python -c "from build123d import *; help(CounterSinkHole)"`) instead of guessing.

## 4. Build, check and look

```
uv run 3dpo build <name>
```

This exports `designs/<name>/out/part.step` and `part.stl`, runs the checks, and draws `out/preview.png`. Then:

- An object too big for the printer's build volume fails the check `fits printer`. Make it smaller, or if the user wants it that size, split it when you slice it, as below. One that would take more than 24 pieces is not built at all.
- Read every line of the check report. Fix every `FAIL`. Fix each `WARN` or decide why it is acceptable and tell the user.
- Open `out/preview.png` with the Read tool. It shows top, front and right views with millimetre axes, plus an isometric view, or one from the front if the design marks it. Compare it feature by feature against the request: are the holes where they should be, is anything missing, mirrored or upside down?

Repeat steps 3 and 4 until the design is right, and look at the preview of the last build before you finish. Find everything that is wrong in one look and fix it in one edit: two or three builds are usual.

## 5. Slice

```
uv run 3dpo slice <name>
uv run 3dpo slice <name> --filament "Bambu PETG HF" --process "0.16mm Standard"
uv run 3dpo slice <name> --set sparse_infill_density=30% --set wall_loops=3
uv run 3dpo slice <name> --set enable_support=1
uv run 3dpo slice <name> --copies 4
uv run 3dpo slice <name> --with <other> --with <another>:2
uv run 3dpo slice <name> --quality strong
```

`--quality` is `draft`, `standard`, `fine` or `strong`. Standard is the process in `printer.toml`. With a 0.4 mm nozzle, Draft prints 0.24 mm layers with 10% infill and is quicker, Fine prints 0.12 mm layers and takes much longer, and Strong prints 5 walls and 30% infill. Other nozzles get layers that suit them, and if the printer has no preset for a choice the command says so. Use the one the user asks for. Otherwise choose Strong for an object that takes load, such as a hook or a bracket, or Fine where small details or shallow curves show, and tell the user which you chose and why. Strong is stronger than Standard, but never state or imply how much weight an object holds.

If the user wants several of the same object, pass `--copies` and leave the design as one object: do not repeat it in `part.py`. The time and the filament are then for all of them. If they do not all fit on the bed, nothing is sliced and the message says how many do.

If the user wants different designs in one print, such as a tray and its lid, pass `--with` for each of the others, with `:N` for N copies of it. They are printed beside the design in one file, with the same printer, plate, print quality and supports, and each keeps its own colors. The same filament in the same color shares a slot. If they need more filaments than the printer can change between, or do not all fit, nothing is sliced and the message says why.

The printer, nozzle, build plate and default filament come from `printer.toml`. `uv run 3dpo presets` lists the filaments and processes available. `--set` overrides any slicer setting by its Bambu Studio key; an unknown key gets suggestions. The default filament is whatever `printer.toml` names, so if the user mentions a different material, pass `--filament`.

For a design in several colours the slicer also reports each filament's use, the number of changes, and how much of the filament is wasted on them. Tell the user the waste. Such a design is sliced with `flush_into_infill` on: part of what is purged goes into the object's infill. That saves little, so it does not replace a layout with few changes. If the walls are transparent and the mixed colours inside would show, turn it off with `--set flush_into_infill=0`.

### Split what is too big

When an object is too big for the printer and the user wants it that size, do not cut it up in `part.py`. Slice it with `--split`: it chooses the fewest flat cuts, makes holes and loose pegs that line the pieces up, and slices each bed into a print file of its own.

```
uv run 3dpo slice <name> --split                    # cuts chosen for you
uv run 3dpo slice <name> --split --cut x=0 --cut x=120   # or yours, in the design's own mm
uv run 3dpo send <name> --bed 2                     # each bed is sent by itself, when the user asks
```

Tell the user the pieces, the beds, the time of each and the total, and every `note`, such as a joint too thin for pegs that has to be glued by eye. `--pegs tight` or `--pegs loose` changes the fit of the pegs if a printed one did not suit.

### Try a fit first

When parts must fit, such as a lid on its box or a peg in a hole, offer a fit test piece before a long print: a small print with the same fit at five clearances. Give the design a parameter whose name ends in `CLEARANCE`, the gap on each side in mm, and write `designs/<name>/fit_test.py` as `src/threedpo/templates/FIT-GUIDE.md` shows. Where that guide names a tool of the app, use these commands:

```
uv run 3dpo fit-test <name>              # builds, checks and slices it; the design stays as it is
uv run 3dpo fit-test <name> --around 0.4 # another range, for when all were too tight or too loose
uv run 3dpo send <name> --fit-test       # only when the user asks to print it
uv run 3dpo fit-test <name> --fits 3     # the piece with 3 dots fitted: sets the design's clearance to it
```

Look at `out/fit-test/preview.png`, and tell the user the clearance of each number of dots, the print time, and that another filament or color may fit differently. Ask how it fitted only after they say it has printed. After `--fits`, build and slice the design again.

## 6. Show the user, then hand off

Tell the user what you built: key dimensions, assumptions, any accepted warnings, print time and material. Show `out/preview.png`.

If the user asked for a print, hand it off:

```
uv run 3dpo send <name>
```

This opens the sliced file in Bambu Connect. It refuses a file that was sliced before the design last changed or was built; slice again and it goes through. The user confirms the import there, picks the filament slot, or matches each colour to the slot it is loaded in, and clicks Send. Nothing prints until they do, and this project cannot see the printer, so never say the print has started. Remind them to check that the plate is clear and the right filament is loaded.

If the user only asked for a design, stop after showing it and offer the hand-off.

## Pictures

Look at each picture the user gives you before anything else: open it with the Read tool, or view_image in Codex. It is usually one of four kinds.

**A logo, an icon or a drawing to make into a shape**, such as a keychain, a sign, a raised badge, a stamp, a stencil or a cookie cutter. Never redraw it by eye or rebuild it from circles and boxes: trace it. If the user gave no size, ask for one and stop there. Then:

```
uv run 3dpo trace <name> <picture> --width 50      # or --height
```

This writes `designs/<name>/<picture>.outline.json` beside `part.py` and says how many pieces and holes it found. After that the design no longer needs the picture. If the count is not what the picture shows, because it took the background, lost a thin line or kept specks, run it again with `--invert` or another `--threshold` (0 black to 1 white).

If the user has the logo as an SVG, trace the SVG: its own outlines are exact. Overlapping shapes are joined and white on top cuts; `--threshold` cuts lighter colours too, and `--transparency shape` takes everything drawn. Read the whole line it prints, which says what was left out or joined. If it refuses the SVG, because of text or an embedded picture for example, tell the user what it said, and trace a PNG of it if they have one.

Read the outline in `part.py`:

```python
from build123d import *
from threedpo import outlines

WIDTH = 50  # 10..150
THICKNESS = 3  # 1.2..8

logo = outlines.load("logo.outline.json").scaled(width=WIDTH)
volume = logo.area * THICKNESS
with BuildPart() as model:
    with BuildSketch():
        insert(logo.faces())
    extrude(amount=THICKNESS)
part = model.part
```

`logo.faces()` are build123d faces on the XY plane, centred on the origin, with their holes. `logo.width`, `logo.height` and `logo.area` (mm2) are for `EXPECT`, and `logo.mirrored()` is the outline turned over. Import `outlines` after build123d, which has a `trace` of its own. Choose what to build from the request, and say what you chose:

- Keychain: the shape raised 1 to 1.5 mm on a base plate 3 mm thick that follows the outline 2 to 3 mm out (`offset` in the sketch), with a tab and a ring hole about 5 mm across at the top, and 2.5 mm of plate round the hole. If the pieces stay apart, join them with the plate.
- Sign or badge: a plate, the shape raised 1 to 2 mm on it, or in a second colour.
- Stamp: the outline mirrored, raised 2 to 3 mm on a block, with a handle or a knob on the back.
- Stencil: the shape cut through a sheet 1.2 to 2 mm thick with a margin round it. Say which islands, such as the middle of an O, would fall out, and leave bridges if the user wants them.
- Cookie cutter: a wall 0.8 to 1.2 mm thick and 12 to 15 mm tall along the outer edge, with a flange at the top for the hand. Small holes and details of the picture do not cut.

**An animal, a figure or another organic shape** to make in the round. Do not trace it. Read `src/threedpo/templates/SCULPT-GUIDE.md`, take the proportions from the picture as shares of its length, and compare the preview with the picture after each build.

**A photo of an object** to copy or replace, such as a broken clip or a bracket. Do not trace a photo. Look for something of known size in it: a ruler, a coin (a US quarter is 24.26 mm across, a 1 euro coin 23.25 mm) or a card (85.60 x 53.98 mm). A photo is foreshortened, so sizes taken from it are rough. Ask the user for the one or two measurements that decide whether the object fits, such as a hole's diameter or the gap a clip grips, rather than guessing them. Take the rest from the photo, and say which sizes you measured from it and which you assumed.

**A sketch with sizes written on it.** Use the written sizes, not the proportions of the drawing where the two disagree. Ask about any size the design needs that is missing or that you cannot read, and do not guess those.

Give sizes to the user in the units they use.

## If your shell is sandboxed

Some agents run commands in a sandbox that cannot write outside this folder. Two things then need care:

- **`uv run` is refused because it cannot write its cache.** Keep the cache inside the project: `UV_CACHE_DIR=.3dpo/uv-cache uv run 3dpo ...`.
- **Slicing fails and the message mentions a sandbox.** Bambu Studio's engine cannot finish inside a sandbox. Ask to run that one `3dpo slice` command outside it. The printer presets are not at fault, and the `T65535` line in the slicer's log is printed on successful slices too, so do not change settings to make it go away.

The first build in a sandbox takes about ten seconds longer than later ones, while the preview's font cache is built under `.3dpo/`.

## Limits

- One object per design, in as many filaments as the AMS has slots. An imported mesh is in one.
- Nothing in several colours has been printed yet, or sent through Bambu Connect.
- Dimensional accuracy is unproven until an object is printed and measured. For anything that must fit, suggest a fit test piece first.
