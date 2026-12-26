# Making a fit test piece

Read this when the user asks for a fit test piece, a test print of a fit or a sample to try first, or
says that parts of an earlier print were too tight or too loose. It is a small print with the same fit as the
design, at five clearances in steps. The user prints it, sees which one fits, and picks it in the
window under Print. The app then sets the design's clearance to that one, without you.

You write only `designs/<name>/fit_test.py`, beside `part.py`. Leave `part.py` as it is: the test piece
never becomes the design. If the design has no parameter whose name ends in `CLEARANCE` and that
sets the fit, give it one first, as the gap on each side in millimetres, and build.

```python
from build123d import *
from threedpo import fittest

CLEARANCE = "LID_CLEARANCE"  # the parameter of part.py to try
HOW = "Press the loose box onto each lid."  # one sentence for the user

SMALL = {"LENGTH": 16, "WIDTH": 16, "HEIGHT": 6}


def piece(clearance):  # the side that the clearance changes
    return fittest.design(**SMALL, LID_CLEARANCE=clearance).lid.part


def mate():  # the other side, printed once
    return fittest.design(**SMALL).box.part
```

- `fittest.design(...)` runs `part.py` with some parameters set to other values and gives everything
  it names: `.part`, `.lid`, `.WALL`. The code of the design itself then makes the sample. Pass
  `clearance` to it, never a number of your own.
- **The same fit.** Keep the clearance, wall thickness, corner radius, depth of engagement and the way
  up of the design. A hole or a peg keeps its real diameter, and a snap its real arm. Only make smaller
  what does not touch the fit, such as the length of a box, or cut the design down to the part that
  mates: `fittest.design(...).part & Pos(...) * Box(...)`. A lid that fits over long straight walls may
  bind more than a small sample shows. Say so.
- **Which side is `piece`.** The one whose size the clearance changes in `part.py`. The other is `mate`.
- If the design mates with a thing the user has, such as a cable or a shelf, leave `mate` out and say
  in `HOW` what to try in each place.
- Each piece is one solid. Its frontmost edge (-Y) has to be on the bed, since a rail 1.2 mm high joins
  the pieces there, with one to five raised dots that number them, one for the tightest. The app
  adds the rail and the dots: do not number the pieces yourself. Turn a piece so that its mating
  side does not face the rail.
- Keep it small: about 16 to 20 mm for each piece and under 10 mm tall. Aim for less than 20 minutes.

Then call `3dpo_fit_test`. It builds, checks and slices the piece, and shows it to the user under Print
with the clearance of each number. Look at the preview. If it takes 30 minutes or more, make it smaller.
To try another range, give the tool `around_mm`, the clearance in the middle.

When you reply, say in a sentence or two what the piece tries, how long it prints and what to do with it:
send it from Print in the Design tab, then pick there the one that fitted. Say that another
filament, or another colour of it, can fit differently, so it should be printed in what the design
will be printed in. Never say that it has been printed: nobody but the user knows.

If the user tells you in words which one fitted, set the parameter in `part.py` to that piece's clearance.
If they were all too tight or too loose, call the tool again with `around_mm` beyond that end.
