# The geometry worker's protocol

The app keeps one warm Python process per open document to build, measure and slice its design. This document is the contract between the two sides: the Python side is in `src/threedpo`, and the Swift side is `EngineBridge`. Change both sides in the same commit, because each builds against it.

## Starting the worker

The app starts the worker as the environment's own interpreter with `-I`, never through `uv run`, so that neither a design folder nor a downloaded file can shadow the worker's modules:

```
<environment>/bin/python -I -m threedpo.worker
```

A released app carries the interpreter, the toolkit and its packages inside itself, in `Contents/Resources/python`, and starts that one with `-B` as well. Python would otherwise add the modules it compiles to the app, which breaks the app's signature. They are compiled when the app is built.

Its working folder is the design's working folder. That folder is the agent's, and is outside the document package.

When it has finished importing, the worker writes one line and then waits for requests:

```json
{"ready": true, "import_seconds": 2.41, "protocol": 1}
```

`protocol` is this document's version. A client that sees a number it does not know stops and says so.

## What the worker may and may not do

A design is ordinary Python and a model file comes from elsewhere, so the worker that handles them runs in a macOS sandbox. `WorkerSandbox` in `EngineBridge` holds the rules and is the only place that knows how they are applied. If the sandbox cannot be set up, the worker is not started and nothing is built.

| | Inside the sandbox |
|---|---|
| Network | None, including this Mac's own ports and sockets. |
| Other programs | None can be started, signaled or inspected. |
| Writing | `designs/<name>/` in the working folder, and a temporary folder that the app makes for this engine. Plain files and folders only, no links. |
| Reading | The rest of the working folder, the Python environment with its interpreter, the toolkit's source, Bambu Studio's presets, and the fonts that come with macOS. |
| Environment | Only what the app sets. `HOME` and `TMPDIR` are the temporary folder. |

A design that tries anything else gets an error from the system, which is a `build` error whose message says that designs run in a sandbox. `mesh_out` and `source` have to be in a folder from the table: the app copies a model file from elsewhere before it asks for `import_mesh`.

Slices go to a second worker outside the sandbox. Bambu Studio cannot draw the pictures for a sliced file inside one, and although the toolkit draws them itself, it falls back on Bambu Studio's own when that fails. The app sends that worker no request but `slice`, which runs no design code.

The layers of a print are read by a third process, `threedpo.layers`, inside the sandbox again: see "The layers of a print".

`THREEDPO_BAMBU_STUDIO` in the environment says which Bambu Studio to use, and wins over `printer.toml`. The app always sets it, because an agent can write `printer.toml` and the program is started outside the sandbox.

## Messages

- One JSON object per line in each direction, UTF-8, no line breaks inside an object.
- Every request has an integer `id` and an `op`. Every reply repeats the `id` and has `ok`.
- The worker answers requests one at a time, in the order they arrive.
- Standard output carries only protocol lines. Anything a design or a library prints is discarded, so it cannot corrupt the stream. Standard error is free text, and the client keeps its tail for error messages.
- Standard input carries only requests. A design that reads it finds it at its end, so it cannot take a request off the stream.

A reply to a request that worked:

```json
{"id": 7, "ok": true, "...": "the fields listed for that operation"}
```

A reply to one that did not:

```json
{"id": 7, "ok": false, "error": "ValueError: WALL = 40 leaves no solid", "trace": "…", "kind": "build"}
```

`kind` says what went wrong:

| `kind` | Meaning | What the client does |
|---|---|---|
| `build` | The design's own code raised, or made no solid. | Reports "does not build" and keeps the last good design. |
| `slice` | The slicer failed. | Reports the message. |
| `request` | The request was malformed or named something that does not exist. | Treats it as a bug. |
| `internal` | Anything else. | Reports the message. |

After any error the worker carries on, and the next request works. That includes a parameter value that does not build.

An older worker sends neither `protocol` nor `kind`. A client reads a missing `kind` on `live` or `full` as `build`.

Paths in requests and replies are absolute. They are for the two processes only: nothing in a reply is stored in a document or shown to the user without the home folder being shortened to `~`.

A parameter value is the bare JSON value: a number, `true` or `false`, a string, or an array of numbers.

## Sizes in text

Some reply fields are sentences that a person may read as well as the agent: a check's `detail`, a face's `label` and `text`, a mesh operation's `summary`, a `param_faces` `note`, and `error`. They are always in millimeters. The app rewrites their sizes when it shows them to someone who has chosen inches (`DisplayUnits.text(fromToolkit:)` in `Core`) and sends the agent the text as it came. So that it can find them, every size is written in one of these forms:

| | Form | Example |
|---|---|---|
| Length | number, space, `mm` | `z = 25 mm`, `⌀4.20 mm hole`, `radius +0.05 mm` |
| Size | sides joined by ` x `, one unit at the end | `100.00 x 60.00 x 25.00 mm` |
| Point or movement | numbers in brackets, one unit after them | `(12.00, -8.00, 30.00) mm` |
| Range | two numbers joined by `..`, or by `-` if neither is negative, one unit at the end | `-50.0..50.0 mm`, `900-1100 mm3` |
| Area | number, space, `mm2` | `6000.0 mm2` |
| Volume | number, space, `mm3` | `31400 mm3` |

- A size never goes without its unit, even beside another that has one: `x -50.0..50.0 mm, y -30.0..30.0 mm`.
- The space is what tells a size from a name. `0.20mm Standard @BBL P2S` is a preset and is left alone.
- Numbers have a decimal point and no thousands separators. An exponent, as in `1e-05`, is allowed.
- A number without a unit is a count, a ratio, a direction or a face's number. Angles say `degrees`.

`tests/test_written_sizes.py` holds the toolkit's own text to this. An error raised by a design's code says whatever the code says.

## Bodies and filaments

A design is one solid in one filament, or several bodies in several colors. A body is a shape with a `label` and a `color`, gathered with the others in one compound: `part = Compound(children=[block, dot])`. A compound inside that one is a single body too, unless something in it has a label or a color of its own, and a shape without a label or a color takes them from the compound it is in. A design of fewer than two bodies is a design in one filament, whatever its color.

A design made from an imported mesh has its bodies as meshes instead: `part = meshdoc.bodies(meshdoc.Body("body", "#6FA36B", rest), meshdoc.Body("eyes", "black", eyes))`, each a manifold3d `Manifold` with a label and a colour as `Color` takes it. Its checks, files and replies are those of a CAD design in bodies.

Several replies list the bodies and the filaments they are to be printed in:

```json
{"bodies": [{"label": "block", "colour": "#FFFFFF", "design_colour": "#FFFFFF", "slot": 1},
            {"label": "dot", "colour": "#1A1A1A", "design_colour": "#FF0000", "slot": 2}],
 "filaments": [{"slot": 1, "name": "Bambu PLA Basic", "colour": "#FFFFFF"},
               {"slot": 2, "name": "Bambu PLA Matte", "colour": "#1A1A1A"}]}
```

| Body field | |
|---|---|
| `label` | Its name in the code, or `Body 2` for the second body if it has none. Two bodies can share one. |
| `colour` | The color it is printed in, `#RRGGBB`. `null` if neither the design nor `printer.toml` gives one. |
| `design_colour` | The color the code gives it, or `null`. |
| `slot` | Its filament, 1-based. Bodies in the same filament and color share a slot. |

A design in one filament has no bodies, `[]`, and one filament, whose `colour` is the one `printer.toml` gives it under `[defaults]`, `colour = "#3A6EA5"`, or else `null`. The slice is made in that colour too.

A body is printed in the default filament and in the color from the code, unless `printer.toml` has a choice for its label:

```toml
[bodies]
dot = { colour = "#1A1A1A", filament = "Bambu PLA Matte" }
"left eye" = { colour = "#FFFFFF" }
```

Either may be left out. `colour` is `#RRGGBB`. A label the design does not have is passed over. The file is read again for each request, so after a change to it a `slice` is enough and the design need not be built again. Only the colors in the viewport mesh wait for the next build.

`ams_slots` under `[printer]` is how many filaments the printer can change between, and 4, one AMS, if it is left out. 0 is a printer without an AMS, which prints in one. A design that needs more filaments than there are fails a check.

### What the colors cost

A build says what the colors of a design in bodies will cost, without slicing it. It is an estimate: the changes are counted from the layers each body is in, and each is reckoned at a minute and a half and 0.43 g, with something for the prime tower, which has to reach the last of them, or at what one took in the design's last slice if that had about as many.

```json
{"colour_cost": {"changes": 154, "minutes": 239.6, "grams": 70.8, "main": "body",
                 "bodies": [{"label": "eyes", "layers": 50, "low": 10.32, "high": 20.32, "changes": 32}],
                 "shared": {"labels": ["horns", "spots", "eyes"], "changes": 124}}}
```

| Field | |
|---|---|
| `changes` | How many times the printer will change filament. |
| `minutes`, `grams` | What the changes add to the print, and the filament they purge. |
| `main` | The label of the body in the main color, which is the one in the most layers. |
| `bodies` | One entry for each label, in the design's order: how many layers it is in, from `low` to `high` mm above the bed, and how many `changes` would not be needed if it were in the main color. |
| `shared` | Pieces of one filament that lie in the same layers, and the changes that would not be needed if all of them were in the main color. `null` unless that is much more than any one piece accounts for. |

The entries of `bodies` do not add up to `changes`. Two pieces of one color in the same layers each account for none, because the other would still need them.

It is `null` for a design in one filament. If it has bodies, a full build also has the check `colour changes`, which is a warning above 20 of them.

## The front

A design can say which side of the object is its front, with one line at module level in `part.py`:

```python
FRONT = "-Y"
```

It is one of `"+X"`, `"-X"`, `"+Y"` and `"-Y"`: the way the front faces, as a face's label says it. Anything else is a `build` error that says so. Most designs have no front and leave the line out. It is not a parameter, so `params` does not list it.

`live` and `full` reply with it as `front`, which is `null` for a design that does not say, and the viewport mesh has it in its header. The design that `import_mesh` writes does not say.

An object with a front is first shown, and drawn in pictures, from 20 degrees to the right of its front, as seen by someone facing it, and 20 degrees above the bed. An object without one is shown from the corner between -Y and +X. "Front", "back", "left" and "right" in the app's standard views and in the text about a spot go by the marked front, and where there is none the front is -Y.

## Building

### An object too big for the printer

An object that does not fit the printer's build volume, turned a quarter turn if it fits that way, is built like any other. It fails the check `fits printer`, so it is not sliced as it is, and `split` can cut it into pieces that fit.

`live` and `full` refuse one that would take more than 24 pieces, with a `build` error that gives its size and the printer's: "The part would be 8000 x 10 x 5 mm, too big for the printer’s 256 x 256 x 256 mm build volume even in 24 pieces. Make it smaller." Nothing is written, and the app keeps the last object. `live` does without this when there is no `printer.toml` to say what the printer is.

An object that is split stays whole in its design. See `split`.

### `live`

The slider path. Rebuild with some parameter values replaced, and write the viewport mesh. No checks, no STL, and the code on disk is not changed. The budget is 100 ms for a warm rebuild of the cable clip (the prototype measured 34 ms).

```json
{"id": 1, "op": "live", "design": "/work/designs/tray/part.py", "overrides": {"WALL": 2.0}, "mesh_out": "/work/.app/view-3.pkvm"}
```

| Reply field | |
|---|---|
| `faces` | Number of faces in the mesh. |
| `triangles` | Number of triangles in the mesh. |
| `size` | `[x, y, z]` of the bounding box in mm. |
| `volume` | mm³ for a mesh design, `null` for a CAD design, where it is left to the full build. |
| `bodies`, `filaments` | As under "Bodies and filaments". |
| `colour_cost` | As under "What the colors cost", or `null`. |
| `front` | As under "The front", or `null`. |
| `seconds` | `{"exec": …, "total": …}`. |

### `full`

The toolkit's own build: STEP, STL, every check, the viewport mesh, and on request the four-view `out/preview.png` that the agent looks at, whose front is the design's. The checks are exactly the command line's.

```json
{"id": 2, "op": "full", "workdir": "/work", "name": "tray", "mesh_out": "/work/.app/view-4.pkvm", "render": true, "tweaked": false}
```

`tweaked` says the user has changed parameters since the agent last wrote the code. If the code's `EXPECT` is written as fixed numbers, a size or volume check that then fails is reported with status `stale`, not `fail`.

`project`, which may be left out, is the 3MF project that the design will be sliced from as its designer set it up, as `slice` takes it. The overhang check then goes by the designer's supports instead of those in `printer.toml`, and a warning says to slice with 3-DPO's own settings to add supports.

| Reply field | |
|---|---|
| `name` | The design's name. |
| `size` | `[x, y, z]` in mm. |
| `volume_mm3` | |
| `solids` | Number of separate solids. Bodies that touch are separate. |
| `bodies`, `filaments` | As under "Bodies and filaments". |
| `colour_cost` | As under "What the colors cost", or `null`. |
| `front` | As under "The front", or `null`. |
| `triangles` | Triangles in the STL. |
| `checks` | `[{"name", "status", "detail"}]`, with `status` one of `ok`, `warn`, `fail`, `stale`. |
| `failed` | True if any check has status `fail`. |
| `stl` | Path of `out/part.stl`. For a design in bodies it is all of them joined into one, without colors. |
| `step` | Path of `out/part.step`, or `null` for a mesh design. |
| `preview` | Path of `out/preview.png`, or `null` if `render` was false. |
| `faces`, `viewport_triangles` | Counts for the viewport mesh. |
| `param_faces` | The map from each parameter to the faces it moves, described below. |
| `face_list` | Every face in words, described below. |
| `qualities` | The choices of print quality for the printer, described below. |
| `seconds` | Timings by step, with `total`. |

A design in bodies also leaves `out/bodies/`, which `slice` reads: each body as an STL, and `bodies.json` with their labels and colors.

A build whose code raises is an error reply with `kind` `build`. A build that runs and fails a check is an `ok` reply with `failed` true.

`param_faces` is worked out by nudging each parameter and matching faces between the two builds:

```json
[{"parameter": "HOLE_DIAMETER", "faces": [7, 8], "note": "radius +0.05 mm per +0.1 mm"}]
```

Face numbers are positions in this build's `part.faces()` and mean nothing after the next build. `note` may be `null`. A parameter that moves no face is not listed, and neither is a count, a flag, a text or a tuple. For a mesh design the list is empty.

`face_list` has one entry for each of `part.faces()`, in that order, so an entry's position is its face id. It is what a person who cannot point at the part chooses a face from. `label` is what `describe` answers with for the same face, and `place` is the line of `describe`'s text that tells it from others with the same label:

```json
[{"label": "Flat face facing +Z", "place": "center of area (0.0, 0.0, 25.0) mm; area 6000.0 mm2"}]
```

For a mesh design the list is empty.

`qualities` has one entry each for `draft`, `standard`, `fine` and `strong`, in that order: the preset it is sliced with, the height of a layer in mm, and the walls and infill set on top. `standard` is the process in `printer.toml`, as it is. Not every printer has a preset for every choice. `problem` then says why, and is `""` otherwise:

```json
[{"name": "strong", "process": "0.20mm Standard @BBL P2S", "layer": 0.2, "walls": 5, "infill": 30, "problem": ""}]
```

### `params`

The editable parameters, read from the code without running it.

```json
{"id": 3, "op": "params", "design": "/work/designs/tray/part.py"}
```

| Reply field | |
|---|---|
| `params` | A list of the objects below, in the order they appear in the code. |
| `parametric_expect` | True if `EXPECT` is written as expressions over the parameters. |

| Parameter field | |
|---|---|
| `name` | As in the code. |
| `value` | The literal's value. |
| `type` | `int`, `float`, `bool`, `str` or `vec`. |
| `kind` | `length`, `angle`, `count`, `number`, `flag`, `text` or `vec`. |
| `unit` | `mm`, `deg`, `%`, `count`, or `null`. |
| `range` | `[low, high]` from a trailing comment such as `# 1.2..4`, or `null`. |
| `hint` | The trailing comment, or `null`. |
| `group` | The comment heading this run of parameters, or `null`. |
| `line` | 1-based line of the assignment. |
| `derived` | True for a value computed from other names. Shown read-only or not at all. |
| `internal` | True for a lower-case literal, a modeling detail hidden by default. |

The client offers controls for parameters that are neither `derived` nor `internal`.

A derived value is listed when it is plain arithmetic on other parameters, with the value that arithmetic gives. One that needs the code to run to be known is left out.

### `apply`

Write values into the code, each in place of its literal.

```json
{"id": 4, "op": "apply", "design": "/work/designs/tray/part.py", "overrides": {"WALL": 2.0}}
```

The reply has no fields beyond `ok`.

### `fit_test`

Make the design's fit test piece: a small print that tries one fit of the design at five clearances, each numbered by raised dots. The design's folder has to have a `fit_test.py`, which the agent writes; `threedpo.fittest` says what is in it.

```json
{"id": 18, "op": "fit_test", "workdir": "/work", "name": "box", "around": 0.3, "mesh_out": "/work/.app/view-5.pkvm"}
```

`around` is the clearance in the middle, 0 to 10 mm, and the design's own if it is left out. Everything made goes to `out/fit-test/`. The design's code, its own outputs and what `describe` refers to stay as they are. Anything wrong with the script is a `build` error that names the line.

| Reply field | |
|---|---|
| `parameter` | The design's parameter that is tried. Its name ends in `CLEARANCE`. |
| `clearances` | In mm, tightest first. The piece with one dot has the first. |
| `how` | A sentence for the user on how to try the pieces, from the script. |
| `size` | `[x, y, z]` in mm. |
| `checks` | As for `full`, without those that go by `EXPECT`. |
| `preview` | Path of `out/fit-test/preview.png`. |

`slice` with `"fit_test": true` slices it, as one filament with the design's own print settings, into `out/fit-test/<name>-fit-test.gcode.3mf`.

### `split`

Cut the design into pieces that fit the printer and go back together with loose pegs. `threedpo.split` says how the cuts, the pegs and the way up of each piece are chosen, and why the pegs are loose. The design's code, its own outputs and what `describe` refers to stay as they are.

```json
{"id": 19, "op": "split", "workdir": "/work", "name": "shelf", "cuts": [{"axis": "x", "at": 0.0}], "fit": "normal"}
```

`cuts` are flat, each right through the object at `at` mm along `x`, `y` or `z` in the design's own coordinates, up to 12 of them. Left out or `null`, the fewest that make every piece fit are chosen, or one for an object that fits already. `fit` is how tightly the pegs fit: `tight`, `normal` or `loose`, and `normal` if it is left out. The gap goes by the nozzle in `printer.toml`: 0.15 mm on each side for a 0.4 mm nozzle.

| Reply field | |
|---|---|
| `cuts` | The cuts made, `[{"axis", "at"}]`, in order along x, then y, then z. |
| `bounds` | `[[x, y, z], [x, y, z]]`: the corners of the object, in the same coordinates. |
| `clearance` | The gap on each side of a peg, in mm. |
| `pieces` | One for each piece, up to 24, in the order of their numbers: `number`; `name`, where it is in the object, such as "left, top", going by the front; `size` as it stands on the bed; `volume_mm3`; `turned`, true if it stands on a cut face and not the way up it is in the object; `bed`, from 1; `place`, the middle of it on that bed in mm; `checks`, as for `full` without those that go by `EXPECT`; and `bodies`. |
| `pegs` | One for each size of peg: `across` in mm, `size` as it lies on the bed, `count`, `bed`, `places` and `bodies`. A design in several colors has them in that of its largest body. |
| `joints` | Where two pieces meet: `cut` and `pieces` by number, and `pegs`, how far across each is. An empty list where there is no room for one. |
| `beds` | How many beds it takes. Each is a print of its own. |
| `order` | For toolkit use. |
| `problem` | Why it cannot be printed like this, or `""`: a piece that still does not fit, or that fails a check. The pieces are still there to be shown, and no bed can be sliced. |
| `notes` | Sentences for the user, such as which joints have no pegs because the walls are too thin. |

Everything goes to `out/split/`, which is emptied first. For the 3D view it has `piece-1.pkvm` and so on, each as it stands on the bed with its middle over the origin; `peg-1.pkvm` and so on, one for each entry of `pegs`; and `cut-1.pkvm` and so on, a thin band around the object where it is cut, in the design's own coordinates.

Cuts that cannot be made are a `build` error that says which and why: one that misses the object or is within 5 mm of its end, two less than 5 mm apart, one that leaves a crumb, and cuts that make more than 24 pieces. A mesh design is cut the same way. One whose mesh is not closed is refused.

`slice` with `"bed": 1` slices what is on that bed, into `out/split/bed-1/<name>-bed-1.gcode.3mf`, standing where `split` said. Its reply is for that bed alone.

## Pointing at geometry

Both operations refer to the last thing this worker built, by `live` or `full`.

### `describe`

Describe a clicked face.

```json
{"id": 5, "op": "describe", "face": 12, "point": [10.0, 4.2, 25.0], "normal": [0, 0, 1]}
```

`face` is the face id from the viewport mesh. `point` and `normal` are optional, and so is `spot`, described below.

| Reply field | |
|---|---|
| `label` | A few words for a chip: "Cylindrical face, ⌀4.20 mm hole". |
| `text` | The geometric description sent to the agent (format A). |
| `signature` | `{"type": "cylinder", "vec": […]}`: what identifies the face across rebuilds. |
| `body` | The body the face belongs to, as under "Bodies and filaments", or `null` for a design in one filament. |

For a mesh design there are no CAD faces. The reply describes the clicked point, and the signature is `{"type": "point", "vec": [x, y, z]}`. A mesh design in bodies has one face for each body, so `face` says which body was clicked.

**A spot on the face.** A pin says *where on* a face something is meant. For that the request has `"spot": true` with the `point`:

```json
{"id": 5, "op": "describe", "face": 5, "point": [12.0, 5.0, 10.0], "normal": [0, 0, 1], "spot": true}
```

The reply then has one more field, and the others are as they are without it. `spot` is an object, or `null` if the point is more than 0.5 mm away from that face, which happens when the design has been built again since the point was chosen:

| `spot` field | |
|---|---|
| `point` | The nearest point of the face itself, in mm in the design's own coordinates. The viewport mesh is made of flat triangles, so a click on a round face lies a little inside it. |
| `normal` | The way the surface faces there, of length 1. For a mesh design it is the request's own, or `null`. |
| `text` | What the agent is told about the spot, as lines that begin `- `. |

`text` has, for a designed object:

- the face as in the description above: its number, type, size, place and neighbors, and the body it is on;
- the position and the way the surface faces there;
- on a flat face, the distance to its nearest edge in each direction, by name: left is -X, right +X, front -Y, back +Y, bottom -Z and top +Z. If the design marks another side as its front, left, right, front and back go by that. On a face that slopes, the edge further up is the upper one. Near a rounded corner, where an edge ends before it is level with the spot, the distance is to the line the edge is on, and the text says so. An edge with no such name is told by the face on its other side, and is listed if it is nearer than those with names;
- on a cylinder, the distance from each end along its axis, and the angle around it;
- up to four holes, bosses, fillets and other round faces within 15 mm, nearest first, with the distance to the surface of each. For a hole or a boss, the distance to its axis too;
- the parameters that move the face. They are known after a `full` build and not after a `live` one, and are left out when they are not known.

For a mesh design it has the position, the way the surface faces, and the distances to the six sides of the model's bounding box.

### `resolve`

Find a face again after a rebuild.

```json
{"id": 6, "op": "resolve", "signature": {"type": "cylinder", "vec": [10.0, 4.2, 12.5, 0, 0, 1, 2.1, 330.0]}}
```

| Reply field | |
|---|---|
| `face` | The id of the best match among faces of the same type, or `null` if there is none. |
| `distance` | How far the match is from the signature, or `null` when `face` is `null`. The client may treat a large distance as no match. |

A `point` signature resolves to face 0 on a mesh design.

## Help

### `help`

Python `help()` text for a build123d name, for the agent's help tool.

```json
{"id": 7, "op": "help", "name": "CounterSinkHole"}
```

The reply has `text`, cut to 12,000 characters. An unknown name is an `ok` reply whose text says so.

### `quit`

```json
{"op": "quit"}
```

The worker exits without replying. Closing its standard input does the same.

## Pictures

### `trace`

Traces a picture, such as a logo, into outlines, and writes them beside the design's code as `<picture>.outline.json`, which the design reads with `threedpo.outlines.load`. `picture` is relative to the working folder and must be inside it. Give `width` or `height` in mm, not both. `threshold` (0 to 1), `invert` and `transparency` (`auto`, `shape` or `ignore`) may be left out; `threedpo.outlines.trace` says what they do.

```json
{"id": 17, "op": "trace", "workdir": "/work", "name": "badge", "picture": "./attachments/logo.png", "width": 50}
```

A file of that name that says something else is not replaced: the outline gets a name of its own, such as `logo-2.outline.json`, because an earlier version of the design may read the first.

| Reply field | |
|---|---|
| `file` | The outline file's name, in the design's folder. |
| `summary` | One line on what was traced, its size and the area it covers. |
| `width`, `height`, `area` | In mm and mm². |
| `pieces`, `holes` | How many separate pieces, and how many holes in them. |

A picture that cannot be read, has more than 50,000,000 pixels, or has nothing to trace is a `request` error whose message says which. An SVG is traced by its own shapes; one with something that has no exact outline, such as text, is refused in the same way, and the message says what it is and what to do.

## Slicing

### `slice`

Slice with Bambu Studio's engine, headless and without its icon in the Dock. `slicer.log` in the `out` folder says so when the icon could not be avoided. A slice can take minutes, and the worker answers nothing else meanwhile, so a client that wants live rebuilds to stay quick sends slices to a second worker.

To slice the design's last full build with the process, the filament and the supports in `printer.toml`:

```json
{"id": 8, "op": "slice", "workdir": "/work", "name": "tray"}
```

`supports` under `[defaults]` in that file is `none`, `tree` or `normal`, and `none` if it is left out. `full` reads it too: with supports on, its `overhangs` check is `ok`.

`quality` under `[defaults]` is `standard`, `draft`, `fine` or `strong`, and `standard` if it is left out. Anything but `standard` replaces `process`, and `live` and `full` count the layers for what the colors cost by it. One that the printer has no preset for is a `slice` error that says so. A `project` keeps its designer's settings whatever `quality` says.

A design in more than one filament is sliced with Bambu Studio's `flush_into_infill` on, so that part of what is purged becomes the object's infill. The amount purged at each change is Bambu Studio's own. A design in one filament is sliced without the setting, and a project keeps its designer's choice.

`copies`, 1 to 200 and 1 if left out, prints that many of the object at once, each where `place` says it stands. The reply's `seconds`, `grams` and the rest are for all of them. When they do not all fit, nothing is sliced and the error says how many do. A `project` is sliced in one copy, so `copies` with one is a `request` error.

`with`, which may be left out, lists what else is printed in the same file, beside the design:

```json
{"id": 8, "op": "slice", "workdir": "/work", "name": "design", "title": "Tray", "copies": 1,
 "with": [{"folder": "/kept/3F2A", "copies": 2}]}
```

Each `folder` holds what the app keeps of another design, as under "Pieces on one bed", and `copies` of it are printed, 1 if left out. `title` is what the design itself is called in a message that names what does not fit, and in the print file; `name` if it is left out. Everything stands where `place` says. The printer, the plate, the print quality and the supports are the design's own, from its `printer.toml`, for all of them; each of the others keeps its filaments and colors, and those in the same filament and color share a slot. They are all sliced or none: more filaments together than the printer can change between, materials that cannot share a plate, and more than fits on the bed are each a `slice` error that says which, raised before Bambu Studio starts. A `project` is sliced by itself, so `with` with one is a `request` error.

To slice a 3MF project as its designer set it up, changing only the machine:

```json
{"id": 9, "op": "slice", "workdir": "/work", "name": "tray", "project": "/work/designs/tray/source/model.3mf", "plate": 1, "filaments": {"1": "Bambu PLA Basic", "2": "Bambu PLA Matte"}, "colours": {"2": "#2F5FD0"}}
```

`plate` is 1-based and defaults to 1. `filaments` maps a slot in the project to one of the user's filaments; slots left out keep the project's own. `colours` maps a slot to the colour it is printed in, `#RRGGBB`; slots left out keep the designer's. What is painted in a slot stays in it, in the new colour.

| Reply field | |
|---|---|
| `file` | Path of the `.gcode.3mf`. |
| `seconds` | Print time. |
| `grams`, `metres` | Filament, summed over every filament. |
| `layers` | |
| `copies` | How many of the object the file prints. |
| `with` | What else it prints: `[{"name", "copies"}]`, in the order of the request. `seconds`, `grams` and the rest are for everything. |
| `machine`, `process`, `plate` | The preset names used. |
| `warning` | The slicer's warning, or `""`. |
| `quality` | The print quality it was sliced with. Left out for a project. |
| `supports` | What it was sliced with: `none`, `tree` or `normal`. For a project that is its designer's choice. |
| `filaments` | `[{"slot", "name", "grams", "metres", "colour", "wasted_grams"}]`, one per filament used. `colour` is `#RRGGBB` or `null`. |
| `filament_changes` | How many times the printer changes filament during the print, 0 for one filament. |
| `wasted_grams` | How much of `grams` does not end up in the object or its supports: what is flushed out of the nozzle at each change, and the prime tower. What is purged into the infill is in the object, so it is not counted. Each filament's own share is in `filaments`. |
| `change_seconds` | How much of `seconds` goes on the changes: flushing the nozzle, and the prime tower. |
| `bodies` | As under "Bodies and filaments". Empty for a project. |
| `wall_seconds` | How long the slice took. |

To slice one bed of an object that `split` has cut:

```json
{"id": 9, "op": "slice", "workdir": "/work", "name": "shelf", "bed": 1}
```

It is printed once and by itself, so `bed` with `copies`, `with`, `project` or `fit_test` is a `request` error.

A slicer failure is an error reply with `kind` `slice`. When Bambu Studio reports `T65535`, the message says that the slicer was probably run inside a sandbox.

### `place`

Say where the copies of an object stand on the bed, and how many fit, without slicing. It reads nothing but `printer.toml`, and takes a few milliseconds:

```json
{"id": 10, "op": "place", "workdir": "/work", "size": [40.0, 20.0, 10.0], "copies": 4, "filaments": 1}
```

`size` is the object's, in mm. `filaments` is how many filaments it is printed in, 1 if left out: more than one needs a prime tower, which takes room on the bed.

| Reply field | |
|---|---|
| `fits` | How many fit, up to 200. |
| `offsets` | `[[x, y], …]`: how far each stands from the first, in mm. The first is the object itself, `[0, 0]`, at the front right, and the others are to the left of it and behind it. There are `copies` of them, or `fits` if that is fewer. |

`slice` puts the copies in the same places, with all of them together in the middle of the bed.

With `with`, it says where what is printed beside the object stands too, and whether all of it can be printed:

```json
{"id": 10, "op": "place", "workdir": "/work", "title": "Tray", "size": [100.0, 60.0, 25.0], "copies": 1,
 "filaments": [{"name": "Bambu PLA Basic", "colour": "#FFFFFF"}],
 "with": [{"name": "Lid", "size": [104.0, 64.0, 3.0], "copies": 2, "filaments": [{"name": "Bambu PLA Basic", "colour": "#2F5FD0"}]}]}
```

`filaments` is then a list of what each is printed in, as in a build's reply: `name` and `colour`, which may be `null`. Each entry of `with` has its `size` and `filaments`, the `name` it is called in a message, and its `copies`, 1 if left out. The reply has two more fields:

| Reply field | |
|---|---|
| `fits` | How many of the object itself found room. |
| `with` | For each entry of the request: `{"fits", "offsets"}`. `offsets` are how far the middle of each of its copies stands from the middle of the object itself, `[x, y]` in mm; there are `fits` of them. |
| `problem` | Why nothing would be sliced, as a sentence, or `""`: what does not fit, more filaments together than the printer can change between, or materials that cannot share a plate. |

What stands where is `copies.lay_out_pieces`, for both operations. Several kinds stand in rows from the front right, the object itself first, with the others to its left and behind it, all together in the middle of the bed and clear of the prime tower.

### Pieces on one bed

A print file holds one or more pieces. A piece is whatever is printed as one object with a count: the design, a design added to its print, or one of the parts an object too big for the bed is cut into. Layout and slicing do not know which.

- `copies.Footprint(size, count)` is a piece for the layout, and `copies.lay_out_pieces(room, footprints, filaments, supports)` returns where each stands (`Standing.places`), how many of each found no room (`left_out`) and where the prime tower goes.
- `slicer.Piece(name, model, bodies, printing, copies)` is a piece for the slicer: an STL in one filament, or its bodies as `bodies.saved` reads them, with a `bodies.Printing` that says what it is printed in. `slicer.slice_pieces(config, pieces, out_dir, name)` slices any list of them into `<name>.gcode.3mf`. `slicer.slice_model(..., others=[…])` is the same with the design itself as the first piece.
- Several meshes from one design are sliced by giving `slice_pieces` one `Piece` for each, with the design's own `Printing`. Nothing more is needed for them to share a bed: they are laid out, checked against the AMS slots and refused when they do not fit like any others.

What the app keeps of an added design is a folder that `slicer.Piece.read` reads:

| File | |
|---|---|
| `piece.json` | `{"name", "filament", "colour", "bodies": [{"label", "colour", "filament"}]}`. `filament` is the one it is printed in unless a body names its own. `colour` is that of a design in one filament, or `null`. `bodies` is empty for one. |
| `part.stl` | The design in one filament, standing on the bed. |
| `bodies/1.stl`, … | Each body of a design in several colors, in the order of `bodies`, as a build leaves them in `out/bodies/`. |

Nothing here sends a job to a printer. The file is the end of it.

## The layers of a print

The app shows a sliced file layer by layer. What it shows is read from the G-code in the file, which is what the printer gets, by a process of its own that is started when the layers are asked for and stopped once they are read:

```
<environment>/bin/python -I -m threedpo.layers
```

It speaks this protocol, with `ready`, `quit` and the errors as everywhere, and has one operation. It needs neither build123d nor Bambu Studio, so it starts at once, and it holds up neither a build nor a slice.

### `layers`

```json
{"id": 1, "op": "layers", "file": "/exchange/tray.gcode.3mf", "out": "/exchange/layers.pklr"}
```

The app copies the sliced file to where the sandbox lets the process read it.

| Reply field | |
|---|---|
| `layers` | How many layers there are. |
| `lines` | How many lines of filament `out` has. |
| `seconds` | How long it took. |

The file is untrusted. Up to 1 GiB of G-code is unpacked, up to 20,000 layers are read, and a print that goes more than 1 m from the corner of the bed is refused. The error, of kind `request`, is a sentence for the person.

An arc (`G2`, `G3`) becomes straight pieces within 0.01 mm of it, and corners less than 0.005 mm from a straight line are left out. What the printer does to change filament or to clean its nozzle is not in the file.

At most 2,000,000 lines are written. For a print with more, these are left out, in turn, until the rest are few enough, and the header says so:

1. Corners less than 0.03 mm from a straight line.
2. The inner walls and infill of all but every second layer, or every third, up to every tenth: `insideEvery`.
3. All but every so many whole layers, with those that stay drawn as high as those left out: `layersEvery`.

### The `.pklr` format (version 1)

`Core.PrintLayers` is the Swift reader, and `threedpo.layers` the Python writer. Little-endian binary:

| offset | size | content |
|---|---|---|
| 0 | 4 | magic `PKLR` |
| 4 | 4 | `u32` version, 1 |
| 8 | 4 | `u32` H, byte length of the JSON header (padded with spaces to a multiple of 4) |
| 12 | H | JSON header, UTF-8 |
| 12 + H | 16 × `lineCount` | the lines, in the order they are printed |

A line is a straight piece of filament:

- `u16 × 4`: the x and y it goes from and the x and y it goes to, each `origin + value × unit`, in millimeters from the corner of the bed.
- `u16` layer, 0-based, `u16` width and `u16` height, in thousandths of a millimeter.
- `u8` kind: 0 an outside wall, 1 the rest of the outside, 2 an inner wall or infill, 3 a support, 4 the prime tower, 5 a brim or skirt.
- `u8` filament, the 1-based slot.

Header fields:

- `layers`: `{z, start, count, changes, pause, supports}` for each layer. `z` is the height of its top. Its lines are `start … start + count`. `changes` lists the slots of the filaments changed to while it prints, `pause` says that the printer waits there for the person, and `supports` that some of it is a support.
- `origin`, `unit`, `lineCount`.
- `bounds`: the lowest and the highest x and y of everything.
- `object`: the same for the outside walls alone, which is where the object and its copies stand. The app uses it to put the layers where the 3D view has the object.
- `filaments`, `kinds`: what occurs.
- `insideEvery`, `layersEvery`: 1, or how many layers there are to each one that has its insides, or anything.

## Model files

Model files come from elsewhere and are untrusted. The worker only reads them: it never executes anything from one, and it unpacks a 3MF in its own empty folder.

### `import_mesh`

Read an STL or 3MF and make it the design's source mesh.

```json
{"id": 10, "op": "import_mesh", "source": "/somewhere/model.3mf", "workdir": "/work", "name": "knob", "plate": 2}
```

Of a project with several plates, only the objects on one plate are imported: `plate`, counted from 1, or the first if it is left out. A plate the file does not have, or one with nothing on it, is a `request` error. Plate 1 is written as `source.stl` and any other as `source-plate-<n>.stl`, so that importing another plate of the same project, from its kept copy, leaves what earlier iterations load as it was.

The worker combines the file's normal parts, subtracts its `negative_part` volumes, centers the result in X and Y with its lowest point at z = 0, and writes it as `designs/<name>/source.stl`. It writes a `part.py` that loads that mesh and an `EXPECT` for its size and volume. A model too big for the printer, which would not build, gets the step that `scale` writes, as large as fits. For a 3MF project it also keeps a copy as `designs/<name>/source/model.3mf`, which `slice` can take as `project`.

| Reply field | |
|---|---|
| `triangles`, `size`, `volume_mm3`, `bodies` | Of the combined solid. |
| `repair` | `null` if the mesh was already a closed solid, otherwise `{"volume_change_pct", "accepted"}`. |
| `negative_parts_removed_mm3` | Volume subtracted, or 0. |
| `attribution` | For a 3MF that carries them: `{"title", "designer", "profile_author", "licence", "design_model_id", "design_profile_id"}`, each a string or `null`. Otherwise `null`. |
| `description` | The model's description as plain text, with markup and remote images removed, or `null`. |
| `plate` | The plate that was imported, or `null` for a file with only one. |
| `scaled_to_fit_percent` | `null`, or for a model too big for the printer's build volume, the percentage, rounded down to a tenth, it was scaled to so that it fits. `size` and the others are of the model as it was. |
| `project` | For a sliceable project: `{"plates": [{"index", "name", "objects"}], "filaments": [{"slot", "name", "colour"}], "layer_commands"}`. Otherwise `null`. `layer_commands` counts the places where the designer added G-code, a pause or a change of filament at a layer. Slicing the project keeps them, so the app asks the user first. |

A repair is judged by its effect on the volume, never by the repair tool reporting success. If the volume changes by more than the worker's limit, `accepted` is false, nothing is written, and the reply is an error with `kind` `request`.

The worker keeps no user ids from the file, and no download links.

### `measure`

Measure a mesh design as it stands. Changes nothing.

```json
{"id": 11, "op": "measure", "design": "/work/designs/knob/part.py"}
```

| Reply field | |
|---|---|
| `size`, `volume_mm3`, `triangles`, `bodies` | |
| `flat_bottom_area_mm2` | Area of the flat face the object rests on. |
| `openings` | `[{"axis", "centre", "diameter"}]`: circular openings found in sections along `x`, `y` and `z`. |

### `scale`

```json
{"id": 12, "op": "scale", "design": "/work/designs/knob/part.py", "factor": 1.5}
{"id": 13, "op": "scale", "design": "/work/designs/knob/part.py", "longest_mm": 50}
{"id": 14, "op": "scale", "design": "/work/designs/knob/part.py", "side": "x", "length_mm": 101.6}
```

Give one of `factor`, `longest_mm`, or `side` (`x`, `y` or `z`) with its `length_mm`. Everything scales evenly, holes, walls and clearances included.

Unlike the operations below it, this one works for every design, CAD designs, sculptures and those in several colors included. It measures the object as it is now and adds a step at the end of `part.py`, with the percentage as a parameter: `RESIZE_PERCENT`, or in a design made from a model file `SCALE_PERCENT`, or `LONGEST_SIDE` for `longest_mm`. If the design already ends with such a step, that step's value is changed and no other is added. `EXPECT` follows it. `param_faces` leaves `RESIZE_PERCENT` out, because it moves every face.

An object that would not fit the printer is refused with the `build` error under "An object too big for the printer", and nothing is written. One with no side of at least 1 mm is refused too.

### `add_base`

A slab under the hull of the object's footprint, joined to it.

```json
{"id": 15, "op": "add_base", "design": "/work/designs/knob/part.py", "thickness": 2.0, "margin": 0.0}
```

### `fit_to`

A peg sized to one of the measured openings, less a clearance. `opening` is a position in the list that `measure` returned.

```json
{"id": 16, "op": "fit_to", "design": "/work/designs/knob/part.py", "opening": 0, "clearance": 0.3}
```

`scale`, `add_base` and `fit_to` all work the same way: they rewrite `part.py`, adding the change as code with its values in the parameters block, so that the change is part of the design's history like any other and can be tweaked afterwards. They do not build. Each replies with:

| Reply field | |
|---|---|
| `summary` | One line for the transcript: "Added a 2 mm base." |
| `changed` | True if `part.py` was rewritten. The client then asks for a `full` build. |

## The viewport mesh

`live` and `full` write the mesh to `mesh_out` as a `.pkvm` file, version 1. `Core.ViewportMesh` is the Swift reader and writer, and `threedpo.pkvm` the Python one.

### The `.pkvm` format (version 1)

Little-endian binary:

| offset | size | content |
|---|---|---|
| 0 | 4 | magic `PKVM` |
| 4 | 4 | `u32` version, 1 |
| 8 | 4 | `u32` H, byte length of the JSON header (padded with spaces to a multiple of 4) |
| 12 | H | JSON header, UTF-8 |
| 12 + H | … | binary blobs; each one's `offset` in `buffers` counts from here |

Blobs:

- `positions`: `f32 × 3` per vertex, millimeters, Z up (printer coordinates).
- `normals`: `f32 × 3` per vertex, unit length, pointing out of the solid.
- `indices`: `u32 × 3` per triangle, wound counter-clockwise seen from outside.
- `edgePoints`: `f32 × 3` per point of the edge polylines.

Header fields:

- `cad`: `true` for a build123d design, `false` for a plain mesh.
- `faces`: one entry per CAD face, in face-index order:
  `{index, triStart, triCount, type, area}`. The triangles of face *i* are the contiguous
  range `indices[triStart … triStart+triCount)`; vertices are never shared between faces, so
  normals stay sharp at face boundaries. `type` is the build123d `GeomType` in lower case
  (`plane`, `cylinder`, `cone`, `torus`, `bspline`, …).
- `edges`: `{index, pointStart, pointCount, faces, seam, smooth}`; the polyline is
  `edgePoints[pointStart … pointStart+pointCount)`. `faces` lists the adjacent face indices.
  `seam` marks the closing seam of a periodic face (a cylinder's), which viewers do not draw;
  `smooth` marks a tangent (G1) edge such as a fillet boundary. Edge points coincide with
  mesh vertices, so lines sit exactly on the surface.
- `vertexCount`, `triangleCount`, `edgePointCount`, `buffers`, `bounds`, `units`, `source`,
  and for CAD designs `tolerance` and `angularTolerance` (the tessellation settings).

**Face indices**: face *i* is the *i*-th element of `part.faces()` and edge *j* the *j*-th
element of `part.edges()`, in build123d's own order, so other tools can refer to the same
faces by number as long as they evaluate the same `part.py`.

**Plain meshes** (`cad: false`) have a single face 0 covering every triangle, and their
edges are derived, not true: mesh edges whose dihedral angle exceeds `creaseDegrees`, plus
open boundary edges, each a two-point polyline with `derived: true`.

One rule is fixed here because picking depends on it: **face id = position in `part.faces()`**, in build123d's own order, and each face's triangles are a contiguous run. A mesh design has no CAD faces, so it is written with `cad: false` as a single face 0 covering every triangle and no edges, and is one pick target. A mesh design in bodies is written as one such face for each body, in the order of the bodies.

The mesh of a design in bodies has two more things in its header, and that of any other design has neither: `bodies`, a list of `{"label", "colour"}` as in the replies, and in each entry of `faces` a `body`, the position in that list of the body the face belongs to. A face that two bodies share is inside the part, and belongs to the first of them.

The header of the mesh of a design that marks its front has `front`, one of the four sides under "The front". No other mesh has it.

The tessellation settings for the viewport mesh live in one place in the toolkit. The STL keeps the toolkit's own, finer settings.
