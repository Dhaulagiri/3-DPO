"""The parts of the acceptance run that are not the app's: the model file, the score, the report.

    report.py model <folder>                          make model.stl and overhang.stl, plain shapes of our own
    report.py write <folder> <agent> [--example] [--rehearsal] [--stand-in-slicer]
                                                      score what the app saved, write report.json and report.md

Run by scripts/acceptance.sh with the toolkit's Python environment. `write` always writes a report,
whatever is missing, and exits with 0 only if every step passed.
"""

import argparse
import json
import re
import sys
import traceback
import zipfile
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
CLOSE = 0.06  # mm: the scorer's own "changed by the asked amount"
SLOW = 60  # seconds: tool calls longer than this have not been seen to work


# --- words ---------------------------------------------------------------------------------------

def inches(mm: float) -> str:
    return f"{mm / 25.4:.2f}"


def size(numbers) -> str:
    if not numbers:
        return "no size"
    return f"{' × '.join(inches(n) for n in numbers)} in ({' × '.join(f'{n:.4g}' for n in numbers)} mm)"


def length(mm: float) -> str:
    return f"{inches(mm)} in ({mm:.4g} mm)"


def took(seconds: float) -> str:
    return f"{seconds:.1f} seconds" if seconds < 90 else f"{int(seconds // 60)} min {int(seconds % 60)} s"


def figures(part: dict) -> str:
    shown = part.get("figures", {}).get("shown")
    return shown or "no print figures"


def checks(part: dict) -> str:
    found = part.get("checks", [])
    failed = [c["name"] for c in found if c["status"] == "fail"]
    doubtful = [c["name"] for c in found if c["status"] in ("warn", "stale")]
    if not found:
        return "no checks"
    text = f"{len(failed)} of {len(found)} checks failed" if failed else f"all {len(found)} checks passed"
    return text + (f" ({', '.join(doubtful)} with a warning)" if doubtful else "")


# --- step 3: did the clicked feature change as asked? --------------------------------------------

def spans(stl: Path, axis: int, point) -> list[tuple[float, float]]:
    """The stretches of material along a line through `point` in the direction of `axis`."""
    import numpy as np
    import trimesh

    triangles = trimesh.load(stl, force="mesh").triangles
    u, v = [a for a in range(3) if a != axis]
    # Off the exact point, so that the line does not run along an edge between two triangles.
    x, y = point[u] + 0.0137, point[v] + 0.0071
    a, b, c = triangles[:, 0], triangles[:, 1], triangles[:, 2]
    whole = (b[:, u] - a[:, u]) * (c[:, v] - a[:, v]) - (c[:, u] - a[:, u]) * (b[:, v] - a[:, v])
    kept = np.abs(whole) > 1e-9
    a, b, c, whole = a[kept], b[kept], c[kept], whole[kept]
    s = ((x - a[:, u]) * (c[:, v] - a[:, v]) - (c[:, u] - a[:, u]) * (y - a[:, v])) / whole
    t = ((b[:, u] - a[:, u]) * (y - a[:, v]) - (x - a[:, u]) * (b[:, v] - a[:, v])) / whole
    hit = (s >= 0) & (t >= 0) & (s + t <= 1)
    where = a[hit, axis] + s[hit] * (b[hit, axis] - a[hit, axis]) + t[hit] * (c[hit, axis] - a[hit, axis])
    levels = sorted(set(where.round(4).tolist()))
    return list(zip(levels[::2], levels[1::2]))


def score(folder: Path) -> dict:
    """The face-selection trial's scorer, and the thickness of the clicked divider or floor.

    The scorer knows holes, slots, bosses and the outer size. For a face it says whether anything
    but the face changed, and not whether the face did, so its thickness is measured beside it.
    """
    sys.path.insert(0, str(Path(__file__).parent))
    import features
    from build123d import import_step

    case = json.loads((folder / "3-case.json").read_text())
    before, after = (features.features(import_step(folder / f"3-{name}.step")) for name in ("before", "after"))
    result = features.score(before, after, case)

    asked = case["thickness"]
    axis, point = asked["axis"], asked["point"]
    old, new = (spans(folder / f"3-{name}.stl", axis, point) for name in ("before", "after"))
    at = point[axis]
    # A divider that is thicker is still where it was, or nearly.
    here = min(range(len(old)), key=lambda i: max(old[i][0] - at, at - old[i][1], 0))
    middle = sum(old[here]) / 2
    now = min(new, key=lambda s: max(s[0] - middle, middle - s[1], 0), default=None)
    was = old[here][1] - old[here][0]
    problems = list(result["problems"])
    result.update(was=was, now=None, others_changed=False)
    if now is None:
        problems.append(f"the {asked['kind']} is gone")
    else:
        result["now"] = now[1] - now[0]
        if abs(result["now"] - was - asked["change"]) > CLOSE:
            problems.append(f"the {asked['kind']} went from {length(was)} to {length(result['now'])} thick, and {length(asked['change'])} more was asked for")
        thick = lambda found, but: sorted(round(b - a, 1) for a, b in found if (a, b) != but)  # noqa: E731
        result["others_changed"] = thick(old, old[here]) != thick(new, now)
    return {**result, "ok": not problems, "problems": problems}


# --- the steps, in words -------------------------------------------------------------------------
# Each says what was seen, from the evidence the app wrote, and may add problems of its own.

def new_design(seen, step, folder):
    part = seen.get("part", {})
    return f"The tray is {size(part.get('size'))}, {checks(part)}, and it would take {figures(part)}. The agent's turn took {took(seen['turn']['seconds'])}."


def stepper(seen, step, folder):
    name = seen["parameter"].replace("_", " ").capitalize()
    return f"{name} went from {length(seen['from'])} to {length(seen['to'])} with one press, and the new print figures were there after {seen['seconds']:.1f} seconds: {figures(seen['part'])}."


def ask_about_face(seen, step, folder):
    result = seen["score"] = score(folder)
    step["problems"] += [f"Measured afterwards: {p}." for p in result["problems"]]
    kind = "compartment's floor" if seen.get("feature") == "floor" else "divider"
    if result["now"] is None:
        return f"The clicked {kind} was {length(result['was'])} thick."
    text = f"The clicked {kind} went from {length(result['was'])} to {length(result['now'])} thick. The tray is {size(seen['part']['size'])}."
    if result["others_changed"]:
        text += " Other walls in line with it changed as well."
    return text + f" The agent's turn took {took(seen['turn']['seconds'])}."


def go_back(seen, step, folder):
    return f"Iteration {seen['from']} went back to iteration {seen['to']}. The list now has {len(seen['part']['iterations'])}, with the new one on top."


def undo_redo(seen, step, folder):
    def at(name):
        return f"iteration {seen[name]['current']}, {size(seen[name]['size'])}"
    return f"Undo went from {at('before')} to {at('afterUndo')}. Redo came forward to {at('afterRedo')}."


def reopen(seen, step, folder):
    if step["problems"]:
        text = "The design opened again."
    else:
        text = f"The history ({len(seen['part']['iterations'])} iterations), the conversation and the part are as they were."
    asked = seen.get("followUp")
    if not asked:
        return text + " The agent was not asked anything afterwards."
    reply = " ".join(asked.get("reply", "").split())
    knew = knows_size(reply, asked["size"])
    text += f" Asked for the tray's outer size, the agent {'gave it correctly' if knew else 'did not give it correctly'}: “{reply[:300] or 'no answer'}”"
    text += " It was still in the same conversation" if asked["sameConversation"] else " It had started a new conversation"
    text += ", and nothing said before was repeated." if asked["repeatedNothing"] else ", and earlier parts of the conversation were repeated or changed."
    asked["knewTheSize"] = knew
    return text + "".join(f" {p}" for p in asked.get("problems", []))


def knows_size(reply: str, numbers) -> bool:
    """Whether the reply has each of the three sizes in it, in inches or in millimetres."""
    said = [float(n) for n in re.findall(r"\d+(?:\.\d+)?", reply)]
    return bool(numbers) and all(any(abs(s - mm / 25.4) <= 0.02 or abs(s - mm) <= 0.5 for s in said) for mm in numbers)


def print_file(seen, step, folder):
    # The toolkit builds the same link by itself.
    from threedpo.connect import import_url

    file = Path(seen["file"])
    if seen.get("links") != [import_url(file, seen["name"])]:
        step["problems"].append("The link is not the one the toolkit gives for this file.")
    try:
        with zipfile.ZipFile(file) as sliced:
            if not step.get("standInSlicer") and not any(n.endswith(".gcode") and sliced.getinfo(n).file_size for n in sliced.namelist()):
                step["problems"].append("There is nothing to print in the sliced file.")
    except (OSError, zipfile.BadZipFile):
        step["problems"].append("The sliced file could not be read.")
    good = "The link for Bambu Connect was the right one, and was written down and not opened." if not step["problems"] else ""
    return f"The print file for “{seen['name']}” was made: {seen['figures']}. {good}".strip()


def model_file(seen, step, folder):
    before, after = seen["imported"].get("size"), seen["part"].get("size")
    return (f"The model opened at {size(before)}. With its base it is {size(after)}, {length(seen['grewBy'])} taller, {checks(seen['part'])}, "
            f"and it would take {figures(seen['part'])}. The agent's turn took {took(seen['turn']['seconds'])}.")


def supports(seen, step, folder):
    before, after = seen["before"], seen.get("part")
    text = f"A T-shaped part, {size(before['size'])}. "
    area = overhang(before)
    text += f"Its arms overhang {area / 25.4**2:.1f} sq in ({area:.0f} mm²). " if area else "No overhang was measured. "
    if not after:
        return text + f"Without supports it would take {figures(before)}."
    text += f"With Tree supports turned on it went from {figures(before)} to {figures(after)}"
    green = any(c["name"] == "overhangs" and c["status"] == "ok" for c in after["checks"])
    return text + (", and the overhang check turned green." if green else ".")


def overhang(part: dict) -> float:
    """The square millimetres the overhang check found, from its words: "600 mm2 overhangs more than…"."""
    detail = next((c["detail"] for c in part.get("checks", []) if c["name"] == "overhangs"), "")
    found = re.match(r"(\d+) mm2 ", detail)
    return float(found[1]) if found else 0


# --- one starter example -------------------------------------------------------------------------

GUIDE = "COLOR-GUIDE.md"


def example(seen, step, folder):
    part = seen.get("part", {})
    colours = len({b["colour"] for b in part.get("bodies", [])}) or 1
    pieces = f"{len(part['bodies'])} pieces in {colours} colors" if part.get("bodies") else "one piece in one color"
    return (f"“{seen['turn']['prompt']}” made a part of {size(part.get('size'))}, {pieces}, {checks(part)}, and it would take {figures(part)}. "
            f"The agent's turn took {took(seen['turn']['seconds'])}.")


def colour_lines(seen: dict, tools: list[dict]) -> list[str]:
    """What the colours of the example cost, and whether the agent looked at the guide to them."""
    part = seen.get("part", {})
    figures, estimate = part.get("figures", {}), part.get("estimate")
    lines = ["", "## Its colors", ""]
    if part.get("bodies"):
        lines += ["| Piece | Color | Filament number |", "|---|---|---|"]
        lines += [f"| {b['label']} | {b['colour'] or 'none'} | {b['slot']} |" for b in part["bodies"]]
    else:
        lines.append("The part is in one color.")
    if filaments := figures.get("filaments"):
        lines += ["", "| Filament | Color | Used | Of that, purged |", "|---|---|---|---|"]
        lines += [f"| {f['name']} | {f['colour'] or 'none'} | {f['grams']:.1f} g | {f['purged']:.1f} g |" for f in filaments]
        lines += ["", f"The print takes {took(figures['seconds'])} and {figures['grams']:.1f} g. It has {figures['changes']} color changes, "
                  f"which take {took(figures['changeSeconds'])} of that time, and {figures['purged']:.1f} g is purged at them."]
    if estimate:
        lines += ["", f"Before slicing the app estimated {estimate['changes']} changes, {estimate['minutes']:.0f} min and {estimate['grams']:.0f} g purged."]
        lines += [f"- {p['label']}: about {p['changes']} of the changes" for p in estimate["pieces"] if p["changes"]]

    guide = seen.get("guide", {})
    opened = [c for c in tools if GUIDE in c["what"]]
    told = "The agent was told about the guide to colors" if guide.get("wasNamed") and guide.get("wasThere") else "**The agent was not told about the guide to colors**"
    if any(c["state"] == "ok" for c in opened):
        first = next(i for i, c in enumerate(tools) if GUIDE in c["what"])
        edits = [i for i, c in enumerate(tools) if c["tool"] in ("Edit", "MultiEdit", "Write")]
        when = "" if not edits else ", before it changed the design" if first < edits[0] else ", after it had begun to change the design"
        lines += ["", f"{told} (`{GUIDE}`) **and opened it**{when}."]
    else:
        lines += ["", f"{told} (`{GUIDE}`). **It was not seen to open it.** Look for the file's name in the list of tools below."]
    return lines


# The number, the app's name for the step, the launch it belongs to, its title, and its words.
STEPS = [
    (1, "new-design", "new", "Design a tray from a description", new_design),
    (2, "stepper", "new", "Make it taller with the arrows beside a number", stepper),
    (3, "ask-about-face", "new", "Click a part of it and ask for a change there", ask_about_face),
    (4, "go-back", "new", "Go back two iterations", go_back),
    (5, "undo-redo", "new", "Undo, then redo", undo_redo),
    (6, "reopen", "reopened", "Save, quit and open it again", reopen),
    (7, "print-file", "reopened", "Get the print file and send it", print_file),
    (8, "model-file", "model", "Open a model file and add a base", model_file),
    (9, "supports", "model", "Turn on supports for a part that overhangs", supports),
]
EXAMPLE_STEPS = [
    (1, "example", "example", "Make one of the starter examples", example),
    (2, "example-print-file", "example", "Get its print file and send it", print_file),
]
RESULTS = {"passed": "Pass", "failed": "**Fail**", "notRun": "**Not done**"}


# --- the report ----------------------------------------------------------------------------------

def read_phase(folder: Path, name: str) -> dict:
    try:
        return json.loads((folder / f"phase-{name}.json").read_text())
    except (OSError, ValueError):
        return {}


def gather(folder: Path, stand_in_slicer: bool = False, planned=STEPS) -> tuple[list[dict], dict[str, dict]]:
    """Every step with its result and its words, whether or not the app got to it."""
    phases = {name: read_phase(folder, name) for name in dict.fromkeys(s[2] for s in planned)}
    steps = []
    for number, name, phase, title, describe in planned:
        found = next((s for s in phases[phase].get("steps", []) if s["name"] == name), None)
        step = {"number": number, "name": name, "state": "notRun", "problems": [], "evidence": {}, **(found or {}), "title": title, "seen": "", "standInSlicer": stand_in_slicer}
        if found is None:
            step["problems"] = ["The app ended before it got to this step."]
        elif step["state"] == "started":
            step.update(state="failed", problems=["The app ended, or was stopped, in the middle of this step."])
        elif step["evidence"] and step["state"] != "notRun":
            already = len(step["problems"])
            try:
                step["seen"] = describe(step["evidence"], step, folder)
            except Exception:
                step["trace"] = traceback.format_exc()
                # A step that failed half way has not seen everything there is to say.
                if not already:
                    step["problems"].append("What the step saw was not complete enough to judge it: see report.json.")
            if step["problems"]:
                step["state"] = "failed"
        steps.append(step)
    return steps, phases


def markdown(steps, phases, agent: str, rehearsal: bool, stand_in_slicer: bool = False) -> str:
    who = {"claude": "Claude", "codex": "Codex"}[agent]
    passed = sum(s["state"] == "passed" for s in steps)
    model = next((p["model"] for p in phases.values() if p.get("model")), "")
    lines = [f"# 3-DPO acceptance run with {who}" + (" (rehearsal)" if rehearsal else ""), ""]
    if rehearsal:
        lines += [f"**No agent took part.** A stand-in played {who}'s part with answers written beforehand. " + ("Building was real, and the print figures are made up." if stand_in_slicer else "Building and slicing were real."), ""]
    elif model:
        lines += [f"The agent was {who}, using {model}.", ""]
    lines += [f"**{passed} of {len(steps)} steps passed.** Nothing was printed, and Bambu Connect was not opened.", "", "| | Step | Result | What was seen |", "|---|---|---|---|"]
    for s in steps:
        seen = " ".join([s["seen"], *([] if s["state"] == "passed" else s["problems"])]).replace("|", "/").replace("\n", " ").strip()
        lines.append(f"| {s['number']} | {s['title']} | {RESULTS[s['state']]} | {seen} |")

    calls = [c for p in phases.values() for c in p.get("tools", [])]
    slow = [c for c in calls if c["seconds"] > SLOW]
    for s in steps:
        if s["name"] == "example" and s["evidence"].get("part"):
            lines += colour_lines(s["evidence"], calls)
    lines += ["", "## How long the agent's tools took", ""]
    if calls:
        lines.append(f"The agent used its tools {len(calls)} times. The longest took {took(max(c['seconds'] for c in calls))}.")
        lines.append(f"**{len(slow)} took more than a minute**, which had not been seen to work before:" if slow else "None took more than a minute, so longer waits are still untried.")
        lines += ["", "| What it did | Time | Result |", "|---|---|---|"]
        results = {"ok": "done", "failed": "failed", "running": "did not finish"}
        lines += [f"| {c['what'].replace('|', '/')[:120]} | {took(c['seconds'])}{' **(over a minute)**' if c in slow else ''} | {results[c['state']]}{': ' + c['reason'].replace('|', '/') if c.get('reason') else ''} |" for c in calls]
    else:
        lines.append("The agent used no tools.")

    asked = [q for p in phases.values() for q in p.get("permissions", [])]
    lines += ["", "## What the agent asked permission for", ""]
    lines += [f"- {q['what']}: {q['answer']}" for q in asked] or ["Nothing."]

    pictures = [(s, name) for s in steps for name in s["evidence"].get("pictures", [])]
    if pictures:
        lines += ["", "## Pictures", ""]
        lines += [f"![Step {s['number']}: {s['title']}]({name})\n" for s, name in pictures]
    return "\n".join(lines).replace(str(Path.home()), "~") + "\n"


def write(folder: Path, agent: str, rehearsal: bool, stand_in_slicer: bool = False, planned=STEPS) -> int:
    steps, phases = gather(folder, stand_in_slicer, planned)
    whole = {"agent": agent, "rehearsal": rehearsal, "passed": all(s["state"] == "passed" for s in steps), "steps": steps,
             "phases": {name: {k: v for k, v in p.items() if k != "steps"} for name, p in phases.items()}}
    (folder / "report.json").write_text(json.dumps(whole, indent=2, ensure_ascii=False))
    (folder / "report.md").write_text(markdown(steps, phases, agent, rehearsal, stand_in_slicer))
    for s in steps:
        print(f"  {s['number']}. {s['title']}: {RESULTS[s['state']].strip('*')}")
    return 0 if whole["passed"] else 1


def make_model(folder: Path) -> int:
    """A round post on a plate, 1.57 x 1.18 x 0.79 in (40 x 30 x 20 mm), and a T whose arms reach
    0.59 in (15 mm) out from its stem with nothing under them."""
    from build123d import Align, Box, BuildPart, Cylinder, Locations, export_stl

    bottom = (Align.CENTER, Align.CENTER, Align.MIN)
    with BuildPart() as model:
        Box(40, 30, 6, align=bottom)
        Cylinder(8, 20, align=bottom)
    with BuildPart() as tee:
        Box(10, 10, 12, align=bottom)
        with Locations((0, 0, 12)):
            Box(40, 10, 3, align=bottom)
    made = [export_stl(model.part, str(folder / "model.stl")), export_stl(tee.part, str(folder / "overhang.stl"))]
    return 0 if all(made) else 1


def main() -> int:
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("model").add_argument("folder", type=Path)
    writing = commands.add_parser("write")
    writing.add_argument("folder", type=Path)
    writing.add_argument("agent", choices=["claude", "codex"])
    writing.add_argument("--example", action="store_true")
    writing.add_argument("--rehearsal", action="store_true")
    writing.add_argument("--stand-in-slicer", action="store_true")
    asked = parser.parse_args()
    return make_model(asked.folder) if asked.command == "model" else write(asked.folder, asked.agent, asked.rehearsal, asked.stand_in_slicer, EXAMPLE_STEPS if asked.example else STEPS)


if __name__ == "__main__":
    sys.exit(main())
