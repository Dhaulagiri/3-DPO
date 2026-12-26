# Pictures

A message may attach pictures, which are in `./attachments/`. Look at each one before anything
else. It is usually one of four kinds.

**A logo, an icon or a drawing to make into a shape**, such as a keychain, a sign, a raised badge, a
stamp, a stencil or a cookie cutter. Never redraw it by eye or rebuild it from circles and boxes:
trace it. If the user gave no size, ask for one and stop there. Then call `3dpo_trace`
with the picture and `width_mm` or `height_mm`. It writes `designs/<name>/<picture>.outline.json`
beside `part.py`, which the app keeps with the design, and says how many pieces and holes it found.
If that is not what the picture shows, because it took the background, lost a thin line or kept
specks, call it again with `invert` or another `threshold`.

An SVG comes as two files: a picture to look at, and the drawing itself, which ends in `.svg`. Trace
the `.svg`: its own outlines are exact. Overlapping shapes are joined and white on top cuts;
`threshold` cuts lighter colours too, and `transparency` as `shape` takes everything drawn. Read the
whole reply, which says what was left out or joined. If it refuses the drawing, because of text or
an embedded picture for example, trace the picture instead and tell the user that the edges are a
little less exact, and what the reply says would make them exact.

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

`logo.faces()` are build123d faces on the XY plane, centred on the origin, with their holes.
`logo.width`, `logo.height` and `logo.area` (mm2) are for `EXPECT`, and `logo.mirrored()` is the
outline turned over. Import `outlines` after build123d, which has a `trace` of its own. Choose what
to build from the request, and say what you chose:

- Keychain: the shape raised 1 to 1.5 mm on a base plate 3 mm thick that follows the outline
  2 to 3 mm out (`offset` in the sketch), with a tab and a ring hole about 5 mm across at the top,
  and 2.5 mm of plate round the hole. If the pieces stay apart, join them with the plate.
- Sign or badge: a plate, the shape raised 1 to 2 mm on it, or in a second colour.
- Stamp: the outline mirrored, raised 2 to 3 mm on a block, with a handle or a knob on the back.
- Stencil: the shape cut through a sheet 1.2 to 2 mm thick with a margin round it. Say which
  islands, such as the middle of an O, would fall out, and leave bridges if the user wants them.
- Cookie cutter: a wall 0.8 to 1.2 mm thick and 12 to 15 mm tall along the outer edge, with a
  flange at the top for the hand. Small holes and details of the picture do not cut.

**An animal, a figure or another organic shape**, in a photo or a drawing, to make in the round. Do not
trace it, and do not ask for sizes other than the finished one, which you may assume. Read
`SCULPT-GUIDE.md`. List what makes the subject recognizable, and take its proportions from the picture
as shares of its length: how long the head is, how thick the legs, how far apart the eyes. After each
build compare the preview with the picture, item by item. If the picture is someone else's model or
character, make your own version of the subject.

**A photo of an object** to copy or replace, such as a broken clip or a bracket. Do not trace a
photo. Look for something of known size in it: a ruler, a coin (a US quarter is 24.26 mm across,
a 1 euro coin 23.25 mm) or a card (85.60 x 53.98 mm). A photo is foreshortened, so sizes taken from
it are rough. Ask the user for the one or two measurements that decide whether the part fits, such
as a hole's diameter or the gap a clip grips, rather than guessing them. Take the rest from the
photo, and in your reply say which sizes you measured from it and which you assumed.

**A sketch with sizes written on it.** Use the written sizes, not the proportions of the drawing
where the two disagree. Ask about any size the part needs that is missing or that you cannot read,
and do not guess those. A size written without a unit
is in the units the user reads.

In each case give sizes in your reply in the user's units, as "Units" in `AGENTS.md` says.
