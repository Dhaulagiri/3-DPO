# Designing in several colours

Read this before you design or change anything in more than one colour. It is about what colour
costs and how to lay it out so that it costs little.

## What costs, and what does not

The printer has one nozzle. It finishes a layer in every colour that layer needs before it starts the
next. Each change takes one and a half to two minutes and wastes half a gram to a gram: what is
flushed, and the tower the nozzle is wiped on, which has to reach the last change.

- A layer in one colour costs nothing. A layer in two costs one change, in three two.
- So **the number of layers that hold a second colour is the cost**. How large the coloured area is
  makes no difference: a 2 mm spot on a wall costs as much as a stripe all round it.
- Layers are 0.2 mm. Colour through 10 mm of height is 50 changes: over an hour, and 25 g purged.
- Two pieces of one colour at the same height cost no more than one.

Up to a dozen changes is cheap. Above 20, half an hour or more, the check `colour changes` warns.

## Choose what is cheap by nature

Decide on the subject and its pose before the colours. The cheap ones have markings that are bands
when the part stands on the bed, or colour that sits where that colour is already in use: a bee's
stripes round an upright body, a mushroom's cap, a lighthouse, a sign lying on its back. Do not take
a shape whose features run up its height and cut flat bands across them. It prints cheaply and looks
wrong. If the natural colouring is costly, say so and offer another pose, another subject or one colour.

## Small features that run through many layers

An eye, a button or a nose in another colour costs a change on every layer it passes through, however
small it is. **Its height sets its cost, not its size.** Two black eyes 4.8 mm tall in a yellow head
are in 24 layers: 24 changes, about 40 minutes and 14 g of filament purged, for eyes that weigh a
fraction of a gram. One eye costs the same as two, and so do eyes half as wide. Eyes 2.4 mm tall cost
half. Before you add such a feature, divide its height by 0.2 mm. Then do one of these:

- Put it at a height where its colour is already printed beside the colour round it: eyes level with
  a black stripe across the back cost nothing more. A stripe all the way round would swallow them.
- Keep it short: wide, low eyes, or sleepy ones that are a line 0.8 mm tall, which is 4 changes.
- Make it the colour of what surrounds it, and show it by its shape, raised or sunk 0.8 mm. It is free.
- If the user wants it tall and in its own colour, build it, and say plainly what it adds in time and
  filament and what the cheaper way would look like. Let them choose.

## Patterns

Each is a whole part. Give a real one parameters and `EXPECT` as usual.

### A band right across

The whole cross-section changes colour, so no layer has two. The band can be as thick as you like.

```python
base = Pos(0, 0, 5) * Cylinder(15, 10)
band = Pos(0, 0, 13) * Cylinder(15, 6)
top = Pos(0, 0, 18) * Cylinder(15, 4)
base.label, base.color = "base", Color("#6FA36B")
band.label, band.color = "band", Color("#F4E3BC")
top.label, top.color = "top", Color("#6FA36B")
part = Compound(children=[base, band, top])  # 2 changes
```

Colour from one height up, such as a cap or a raised rim on a plate, is a single change. Keep a piece
inside its band: a bee whose cream wings were as tall as its cream collar took 23 changes and an hour
and a half. With wings that reached 8 mm further, beside the yellow head, it took 63 and 2 h 40 min.

### Spots or lettering in a flat top

Let them in 0.6 mm deep, which is three layers. Any number of them costs the same.

```python
plate = Pos(0, 0, 2) * Box(50, 20, 4)
spots = Pos(0, 0, 3.7) * (Pos(-15, 0, 0) * Cylinder(4, 0.6) + Pos(15, 0, 0) * Cylinder(4, 0.6))
plate = plate - spots
plate.label, plate.color = "plate", Color("white")
spots.label, spots.color = "spots", Color("black")
part = Compound(children=[plate, spots])  # 3 changes
```

If the picture belongs on a side, ask whether the part could lie on its back: then the side is the top.

### An inlay on a sloped or upright face

It costs one change for every 0.2 mm of its height, so make it low and wide, not tall. A sunken or
raised shape in the main colour also shows, and is free.

```python
wedge = extrude(Plane.XZ * Polygon((0, 0), (40, 0), (40, 6), (0, 20), align=None), 15, both=True)
slope = Plane((20, 0, 13), x_dir=(0, 1, 0), z_dir=(14, 0, 40))
mark = extrude(slope * Rectangle(24, 4), -0.8)  # 24 mm across the slope and 4 mm up it
wedge = wedge - mark
wedge.label, wedge.color = "wedge", Color("#6FA36B")
mark.label, mark.color = "mark", Color("#2B303B")
part = Compound(children=[wedge, mark])  # 10 changes
```

### Features that share their layers

Put coloured features at the same height and in the same colour. The eyes in front and the stripe
behind are both 14 to 16 mm up. With the stripe lower down they would cost twice as much.

```python
body = Pos(0, 0, 10) * Box(20, 20, 20)
eyes = Pos(0, -9.6, 15) * (Pos(-4, 0, 0) * Box(3, 0.8, 2) + Pos(4, 0, 0) * Box(3, 0.8, 2))
stripe = Pos(0, 9.6, 15) * Box(20, 0.8, 2)
body = body - eyes - stripe
body.label, body.color = "body", Color("#6FA36B")
eyes.label, eyes.color = "eyes", Color("#2B303B")
stripe.label, stripe.color = "stripe", Color("#2B303B")
part = Compound(children=[body, eyes, stripe])  # 10 changes
```

### A tall feature with a coloured cap

Colour only the end of a horn, a post or a knob, above everything else on the part. Up there it is
alone in its layers. Cut several of them off at one height.

```python
block = Pos(0, 0, 5) * Box(30, 30, 10)
horn = Pos(0, 0, 20) * Cone(6, 2, 20)
tip = horn & Pos(0, 0, 35) * Box(20, 20, 20)  # what is above 25 mm
body = block + (horn - tip)
body.label, body.color = "body", Color("#6FA36B")
tip.label, tip.color = "tip", Color("#F4E3BC")
part = Compound(children=[body, tip])  # 1 change
```

### An imported model

Its pieces are meshes. Cut each out of the model with `^` and `-`, so that they touch and never
overlap, and gather them with `meshdoc.bodies`. Do not turn the mesh into CAD for this.

```python
from threedpo import meshdoc
part = meshdoc.box(30, 30, 10) + meshdoc.cylinder(5, 10, z0=10)  # stands for the imported model
cap = part ^ meshdoc.box(20, 20, 4, z0=16)  # what of the model is in the box
part = meshdoc.bodies(meshdoc.Body("body", "#6FA36B", part - cap), meshdoc.Body("cap", "black", cap))  # 1 change
```

## Reading the check

`3dpo_build` counts the changes from the layers each body is in. After `colour changes` it says which
piece accounts for how many: that many go if the piece takes the main colour, or shares its layers
with colour that stays. Pieces of one colour in the same layers are counted together, since moving
one of them saves nothing while the others stay. Work on the piece with the most first.

When what the user asked for has to cost a lot, build it, and tell them in one sentence what the
colour adds in time and filament and what a cheaper layout would look like. Then it is their choice.
