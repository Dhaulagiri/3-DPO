"""Resize a finished design evenly. `mesh_edit.scale` writes this step at the end of a part.py:

    from threedpo import resize

    part = resize.scaled(part, RESIZE_PERCENT / 100)
    EXPECT = resize.scaled_expect(EXPECT, RESIZE_PERCENT / 100)

A design made from a model file has the same step from `meshdoc`, whose shapes this takes too.
"""

from build123d import Color, Compound

from .bodies import bodies_of, inside
from .design import SIZE_TOLERANCE_MM, is_mesh

PERCENT = "RESIZE_PERCENT"  # the step's parameter, which moves every face
ORIGIN = (0, 0, 0)


def scaled(shape, factor: float):
    """The shape at `factor` times its size, measured from the origin, so that what stood on the bed
    still does. Flat and round faces stay so, and bodies keep their labels and colours."""
    if factor <= 0:
        raise ValueError("the size must be more than zero")
    shape = getattr(shape, "part", shape)  # a BuildPart context
    if is_mesh(shape) or type(shape).__module__ == "threedpo.meshdoc":
        from . import meshdoc  # not loaded for a CAD design

        return meshdoc.scaled(shape, factor)
    bodies = bodies_of(shape)
    if not bodies:
        return shape.scale(factor, about=ORIGIN)
    # As one, because bodies that touch can share a face, which would otherwise become two.
    together = Compound([body.shape for body in bodies]).scale(factor, about=ORIGIN)
    children = [Compound.cast(wrapped) for wrapped in inside(together.wrapped)]
    for child, body in zip(children, bodies, strict=True):
        child.label = body.label
        if body.colour:
            child.color = Color(body.colour)
    return Compound(label=shape.label, children=children)


def scaled_expect(expect: dict, factor: float) -> dict:
    """What EXPECT says of the design at `factor` times its size."""
    new = dict(expect)
    if "size" in new:
        new["size"] = tuple(v * factor for v in new["size"])
        # An estimate that was a little off is off by as much more in a larger object.
        new["tolerance"] = new.get("tolerance", SIZE_TOLERANCE_MM) * max(factor, 1)
    if "volume" in new:
        new["volume"] = tuple(v * factor**3 for v in new["volume"])
    return new
