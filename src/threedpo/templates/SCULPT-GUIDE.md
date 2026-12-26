# Sculpting

Read this before you design an animal, a figure, a plant, a face or anything else whose parts flow
into one another. CAD solids only stick together, and look it. Keep build123d for what has flat
faces, holes or sizes that must fit.

## Plan once, build twice

1. In the docstring of `part.py` list the six to twelve things that make the subject what it is, from
   the picture if there is one: the pose, the proportions, and details such as brows, toes, a grin.
2. Choose a pose that sits well on the bed: lying, sitting, or standing on thick legs, with the
   tail and chin low. Keep a detail that needs supports if the look needs it: see step 3 in `AGENTS.md`.
3. Write the whole model, details included. Build it and look at the preview against your list, in
   every view. Fix all you find in one edit and build again. Two or three builds are enough.

## The forms

```python
from threedpo import sculpt as s
```

- `s.ball((x, y, z), r)`, or an egg with `(rx, ry, rz)`.
- `s.limb([(x, y, z, r), ...], wide=1, tall=1)`: a smooth line through the points, as thick as each
  `r`. Legs, tails, necks, snouts, ears, horns, fingers. `wide` stretches it along Y, `tall` along Z.
- `s.blend(a, b, ..., k=2)`: joined, with seams filled over about `k` mm.
- `a.both_sides()`: with its mirror image across Y = 0. `a.both_sides("X")` across X = 0.
- `a.cut(b, k=0)`, and `a.engrave(b, depth)`, which cuts only that deep into the surface.
- `s.sheet([(x, y, z), ...], thickness)`: a line drawn out sideways along Y, to engrave a mouth or a
  seam seen from the side. `across="X"` for a subject that faces -Y.
- `a.at(inside, toward)`: where a line from a point inside `a` comes out of it. Put eyes, scales,
  teeth and spots there instead of working out where the surface is.
- `a.move(x, y, z)`, `a.turn("Z", degrees, about=(x, y, z))`.
- `a.mesh(length=LENGTH)`: the finished solid, cut flat at Z = 0, its longest side `LENGTH`.

What must fit is CAD, added after `mesh`: `part = part - meshdoc.solid(Pos(0, 0, 5) * Cylinder(2.5, 40))`.
For several colours, cut the finished mesh into `meshdoc.bodies`: `build123d_help` with `meshdoc`.

## What makes it look right

- Work from large to small: torso, head and limbs with `k` 2 to 3, then brows, cheeks and paws with
  about 1, then eyes, toes and scales with 0.3 to 0.5. One large `k` for everything melts the details.
- Bury limbs well inside the body, and give shoulders and hips a form of their own.
- Let every line taper and bend. Real outlines have no straight tubes and no plain balls.
- Give it life: a turned tail, a tilted head, an open mouth, a brow over the eye.
- Exaggerate. The nozzle draws 0.4 mm, so a detail needs 0.8 mm across and 0.5 mm of depth or
  height in the finished size. On something small, make fewer and larger toes, teeth and eyes.
- Sink the feet and belly 0.3 to 0.5 mm below Z = 0, so that they are cut to flat soles.

## Parameters and EXPECT

Model at a convenient size and let `LENGTH` set the real one. The coordinates of forms are the
drawing and may stay as numbers; give a parameter to what the user would want to change, such as the
length, the size of the eyes or the number of scales. For `EXPECT` a sculpture needs only the box you
intend, with a `tolerance`, and a wide volume.

## An example

```python
"""An elephant, standing: big ears held out, a domed brow, a curled trunk, thick legs with toes, a thin tail."""

from threedpo import sculpt as s

LENGTH = 60  # 35..150
EYE_SIZE = 1.2  # 0.8..2

EXPECT = {
    "size": (LENGTH, 0.6 * LENGTH, 0.55 * LENGTH),
    "tolerance": 0.05 * LENGTH,
    "volume": (0.06 * LENGTH**3, 0.16 * LENGTH**3),
}
FRONT = "-X"

# large forms
torso = s.blend(s.ball((8, 0, 21), (16, 11.5, 12)), s.ball((17, 0, 20), (9, 10, 11)), k=4)
skull = s.blend(s.ball((-13, 0, 27), (9, 8, 9)), s.ball((-15, 2.8, 32), (5, 4, 4)).both_sides(), k=3)
trunk = s.limb([(-18, 0, 25, 5), (-25, 0, 18, 3.8), (-27, 0, 9, 3), (-29.5, 0, 2, 2.4), (-34.5, 0, 3, 2)])
for x, z in ((-25.5, 17), (-26.6, 13.5), (-27.2, 10)):  # its folds, cut before the tusks are there to be cut too
    trunk = trunk.engrave(s.sheet([(x - 6, 0, z + 2), (x, 0, z), (x + 6, 0, z - 1)], 0.8), 0.4)
legs = [
    s.blend(s.limb([(x, 6, 16, 6), (x - 0.5, 6.8, 7, 4.6), (x - 0.5, 7, 0, 5.2)]), s.ball((x, 6, 17), (7, 5.5, 7)), k=2).both_sides()
    for x in (-1, 18)
]
body = s.blend(torso, skull, trunk, *legs, k=3)

# smaller ones
ear = s.ball((0, 8, 0), (2, 9, 10)).cut(s.ball((-3.2, 8.5, 0), (3, 6.5, 7.5)), k=1.5).turn("Z", -28).move(-9, 5, 26)
tusk = s.limb([(-18, 4, 21, 1.7), (-23, 5, 17.5, 1.5), (-27, 4.8, 18, 0.9)])
tail = s.limb([(25, 0, 25, 1.7), (28.5, 0, 19, 1.3), (28, 0, 12, 1.2), (27, 0, 9.5, 2)])
body = s.blend(body, ear.both_sides(), tusk.both_sides(), tail, k=1.2)

# details, placed on the surface
toes = [s.ball((x + dx, 7 + dy, 0.8), 1.5).both_sides() for x in (-1.5, 17.5) for dx, dy in ((-4.6, -2.4), (-5.2, 0.4), (-4, 3))]
eye = s.ball(body.at((-15, 0, 28), (-0.45, 1, 0.1)), EYE_SIZE).both_sides()
body = s.blend(body, eye, *toes, k=0.4)
part = body.mesh(length=LENGTH)
```
