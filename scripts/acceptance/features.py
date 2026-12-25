"""Recognise holes, slots and bosses on a rebuilt part, and score an edit against the case's expectation.

Features (all with vertical axes, which is what the trial parts use):
  hole  - concave cylinder faces on one axis whose sweeps add up to ~360 degrees: x, y, d
  slot  - two concave half-cylinders of the same radius: x, y (midpoint), length (end to end), width
  boss  - convex full cylinder: x, y, d, ztop
plus the part's bounding box.
"""

from __future__ import annotations

import math
from collections import defaultdict

from build123d import GeomType

TOL = 0.02  # mm, "unchanged"
TARGET_TOL = 0.06  # mm, "changed by the asked amount"


def _vertical(f) -> bool:
    try:
        d = f.axis_of_rotation.direction
        return abs(abs(d.Z) - 1) < 1e-6
    except Exception:
        return False


def _sweep(f) -> float:
    bb = f.bounding_box()
    length = bb.size.Z
    return math.degrees(f.area / (f.radius * length)) if length > 1e-6 else 0


def features(part) -> dict:
    groups = defaultdict(lambda: {"sweep": 0.0, "faces": [], "z0": 1e9, "z1": -1e9})
    bosses = []
    for i, f in enumerate(part.faces()):
        if f.geom_type != GeomType.CYLINDER or not _vertical(f):
            continue
        p = f.axis_of_rotation.position
        bb = f.bounding_box()
        conv = f.convexity.name.lower()
        if conv == "concave":
            key = (round(p.X, 3), round(p.Y, 3), round(f.radius, 4))
            g = groups[key]
            g["sweep"] += _sweep(f)
            g["faces"].append(i)
            g["z0"] = min(g["z0"], bb.min.Z)
            g["z1"] = max(g["z1"], bb.max.Z)
        elif conv == "convex" and _sweep(f) > 300:
            bosses.append({"x": round(p.X, 3), "y": round(p.Y, 3), "d": round(2 * f.radius, 4),
                           "ztop": round(bb.max.Z, 3), "faces": [i]})
    holes, halves = [], []
    for (x, y, r), g in groups.items():
        if g["sweep"] > 300:
            holes.append({"x": x, "y": y, "d": round(2 * r, 4), "faces": g["faces"]})
        elif 150 < g["sweep"] < 210:
            halves.append({"x": x, "y": y, "r": r, "faces": g["faces"]})
    slots, used = [], set()
    for i, a in enumerate(halves):
        if i in used:
            continue
        best, bd = None, 1e9
        for j, b in enumerate(halves):
            if j == i or j in used or abs(a["r"] - b["r"]) > 1e-4:
                continue
            d = math.hypot(a["x"] - b["x"], a["y"] - b["y"])
            if d < bd:
                best, bd = j, d
        if best is None:
            continue
        used |= {i, best}
        b = halves[best]
        slots.append({"x": round((a["x"] + b["x"]) / 2, 3), "y": round((a["y"] + b["y"]) / 2, 3),
                      "length": round(bd + 2 * a["r"], 4), "width": round(2 * a["r"], 4),
                      "faces": a["faces"] + b["faces"]})
    box = part.bounding_box()
    return {"hole": holes, "slot": slots, "boss": bosses,
            "bbox": {"xmin": box.min.X, "xmax": box.max.X, "ymin": box.min.Y, "ymax": box.max.Y,
                     "zmin": box.min.Z, "zmax": box.max.Z}}


def _strip(f):
    return {k: v for k, v in f.items() if k != "faces"}


def find(feats, kind, near):
    """The feature of a kind nearest to (x, y)."""
    cands = feats[kind]
    if not cands:
        return None
    return min(cands, key=lambda f: math.hypot(f["x"] - near[0], f["y"] - near[1]))


def score(before: dict, after: dict, case: dict) -> dict:
    """case["target"] = {"kind", "near": [x, y]}; case["expect"] = changes to the target, e.g.
    {"d": 1.0} (delta), {"x": -5} (delta), {"removed": true}, {"ztop": 4}, {"length": 4};
    case.get("bbox") = expected bbox deltas, e.g. {"xmax": 10, "xmin": 0}."""
    problems = []
    kind = case["target"]["kind"]
    target = find(before, kind, case["target"]["near"]) if kind != "face" else None
    exp = case["expect"]
    matched_after = set()

    if target is not None:
        if exp.get("removed"):
            if any(math.hypot(f["x"] - target["x"], f["y"] - target["y"]) < 0.5 for f in after[kind]):
                problems.append("target still present")
        else:
            want = {k: target[k] + v for k, v in exp.items() if k in target}
            cand = min(after[kind], key=lambda f: sum(abs(f[k] - want[k]) for k in want) +
                       sum(abs(f[k] - target[k]) for k in ("x", "y") if k not in want), default=None)
            if cand is None:
                problems.append("target missing")
            else:
                matched_after.add(id(cand))
                for k in want:
                    if abs(cand[k] - want[k]) > TARGET_TOL:
                        problems.append(f"target {k} {target[k]} -> {cand[k]}, wanted {want[k]:.4g}")
                for k in ("x", "y", "d", "width", "length", "ztop"):
                    if k in target and k not in want and k not in case.get("free", []):
                        if abs(cand[k] - target[k]) > TOL:
                            problems.append(f"target {k} changed {target[k]} -> {cand[k]} (not asked)")
    # every other feature must survive unchanged
    for k in ("hole", "slot", "boss"):
        for f in before[k]:
            if target is not None and k == kind and f is target:
                continue
            same = [g for g in after[k] if id(g) not in matched_after and
                    all(abs(g[a] - f[a]) <= TOL for a in f if a not in ("faces",))]
            if same:
                matched_after.add(id(same[0]))
            else:
                problems.append(f"other {k} at ({f['x']}, {f['y']}) changed or missing: {_strip(f)}")
        extra = [g for g in after[k] if id(g) not in matched_after]
        if extra:
            problems.append(f"new {k}(s): {[_strip(g) for g in extra]}")
    for key, delta in case.get("bbox", {}).items():
        if abs(after["bbox"][key] - (before["bbox"][key] + delta)) > TARGET_TOL:
            problems.append(f"bbox {key} {before['bbox'][key]:.3f} -> {after['bbox'][key]:.3f}, wanted {before['bbox'][key] + delta:.3f}")
    return {"ok": not problems, "problems": problems}
