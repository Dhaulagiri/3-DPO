"""Bambu Studio system presets, resolved into the flat form its command line accepts.

A system preset names a parent (`inherits`) and optional fragments (`include`).
The command line does not resolve either, so each preset is merged here:
parent first, then fragments, then the preset's own keys.
"""

import difflib
import json
from pathlib import Path

KINDS = ("machine", "process", "filament")


class PresetError(Exception):
    pass


class PresetLibrary:
    def __init__(self, profiles_dir: Path):
        if not profiles_dir.is_dir():
            raise PresetError(f"Bambu Studio presets not found at {profiles_dir}.")
        self.profiles_dir = profiles_dir
        self._tables: dict[str, dict[str, dict]] = {}  # not `functools.cache`, which would keep every library ever made

    def _table(self, kind: str) -> dict[str, dict]:
        if kind not in self._tables:
            table = {}
            for path in (self.profiles_dir / kind).rglob("*.json"):
                data = json.loads(path.read_text())
                table[data.get("name", path.stem)] = data
            self._tables[kind] = table
        return self._tables[kind]

    def flatten(self, kind: str, name: str) -> dict:
        table = self._table(kind)
        if name not in table:
            raise PresetError(f"No {kind} preset named '{name}'.")
        preset = table[name]
        merged = {}
        if preset.get("inherits"):
            merged.update(self.flatten(kind, preset["inherits"]))
        for fragment in preset.get("include", []):
            merged.update(self.flatten(kind, fragment))
        merged.update(preset)
        merged.pop("include", None)
        merged["inherits"] = ""
        merged["from"] = "system"
        return merged

    def compatible(self, kind: str, machine: str) -> list[str]:
        """Names of the selectable presets of this kind that list the machine."""
        return sorted(
            name
            for name, preset in self._table(kind).items()
            if preset.get("instantiation") == "true"
            and machine in preset.get("compatible_printers", [])
        )

    def resolve(self, kind: str, wanted: str, machine: str) -> str:
        """Match a full preset name, or a short one such as 'Bambu PLA Basic'."""
        candidates = self.compatible(kind, machine)
        if wanted in candidates:
            return wanted
        matches = [name for name in candidates if name.startswith(f"{wanted} @")]
        if len(matches) == 1:
            return matches[0]
        if matches:
            raise PresetError(f"'{wanted}' matches several {kind} presets: {', '.join(matches)}.")
        near = difflib.get_close_matches(wanted, [n.split(" @")[0] for n in candidates], n=5)
        hint = f" Did you mean: {', '.join(dict.fromkeys(near))}?" if near else ""
        raise PresetError(f"No {kind} preset '{wanted}' for {machine}.{hint}")


def use_supports(process: dict, supports: str) -> None:
    """Set a flattened process preset to print with "tree" or "normal" supports, or with "none"."""
    process["enable_support"] = "0" if supports == "none" else "1"
    if supports != "none":
        process["support_type"] = f"{supports}(auto)"


def supports_in(process: dict) -> str:
    """Which supports a process prints with: "none", "tree" or "normal"."""
    if str(process.get("enable_support", "0")) != "1":
        return "none"
    # "hybrid(auto)" is an older name for a kind of tree.
    return "normal" if str(process.get("support_type", "")).startswith("normal") else "tree"


def purge_into_infill(process: dict) -> None:
    """Set a flattened process preset to print part of what is purged at each change of filament as the
    part's infill, where it cannot be seen. Bambu Studio calls this "Flush into objects' infill". It is off
    unless it is set, and none of its presets has it. How much is purged stays as it was."""
    process["flush_into_infill"] = "1"


def apply_overrides(presets: dict[str, dict], overrides: dict[str, str]) -> None:
    """Set each key on whichever preset defines it, keeping the value's shape."""
    for key, value in overrides.items():
        owner = next((presets[kind] for kind in ("process", "filament", "machine") if key in presets[kind]), None)
        if owner is None:
            known = [k for preset in presets.values() for k in preset]
            near = difflib.get_close_matches(key, known, n=5)
            hint = f" Did you mean: {', '.join(near)}?" if near else ""
            raise PresetError(f"Unknown setting '{key}'.{hint}")
        current = owner[key]
        owner[key] = [value] * len(current) if isinstance(current, list) else value


def cannot_share(bambu_studio: Path, filaments: list[dict]) -> str:
    """Why these flattened filament presets cannot be printed on one plate, or "". It goes by the list
    Bambu Studio itself refuses a plate by: materials that print hot, such as ABS, do not go with those
    that print cool, such as PLA. Without that list nothing is said, and Bambu Studio decides."""
    try:
        known = json.loads((bambu_studio / "Contents/Resources/info/filament_info.json").read_text())
        hot, cool = set(known["high_temp_filament"]), set(known["low_temp_filament"])
    except (OSError, ValueError, KeyError, TypeError):
        return ""

    def kind(preset: dict) -> str:
        return str((preset.get("filament_type") or [""])[0])

    hottest = next((preset for preset in filaments if kind(preset) in hot), None)
    coolest = next((preset for preset in filaments if kind(preset) in cool), None)
    if not hottest or not coolest:
        return ""
    return (
        f"{hottest['name'].split(' @')[0]} and {coolest['name'].split(' @')[0]} cannot be printed on one plate: {kind(hottest)} prints much"
        f" hotter than {kind(coolest)}. Print them separately, or choose materials that go together."
    )
