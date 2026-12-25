"""Copy a recorded agent session, removing what identifies the person who recorded it.

usage: python3 scripts/redact_recording.py SRC DST [--name WORD ...] [--map FROM=TO ...]
       python3 scripts/redact_recording.py --check PATH [PATH ...]

SRC is a file or a folder; DST mirrors it. In a `.jsonl` file each line is scrubbed as a JSON value
and written back compactly; every other file is scrubbed line by line as text. Nothing else is
changed.

An agent streams its text and its tool input a few characters at a time, so a path or a name can
be split over several lines of a `.jsonl` file. The pieces of one streamed block are therefore
joined, scrubbed as one string and handed back to the lines they came from. The same is done for
a run of text steps in a scripted session.

What is removed:

- the home folder: any path under `/Users/<name>` or `/home/<name>` is shown from `~`, also where
  it is spelled with dashes as Claude names its project folders, and the per-user temporary folder
  loses its name;
- the name of the person and of the Mac, wherever they still appear: the home folder's name, the
  login, the words of the full name and the computer's names, read from this machine when the script
  runs, plus any `--name`. The person becomes `user` and the Mac `host`. A name that is also an
  ordinary word is replaced wherever it stands alone, so read the result;
- email addresses, account, organisation, user, workspace and installation ids, and the
  subscription plan and the date the login runs out;
- anything shaped like a key or a token;
- the lists an agent prints when it starts (skills, commands, plugins and agents), each replaced
  with a count such as `<24 entries redacted>`; tools and tool servers other than 3-DPO's own
  likewise;
- request ids from the agent's service, the opaque signatures on thinking blocks, and image data,
  which are bulky and say nothing a test needs.

`--map FROM=TO` replaces a literal string first, for paths that only make sense on the recording
machine, such as the harness's own folder.

`--check` reads files that are about to be committed and exits with status 1 if anything above
is still in them. A search only finds what it was told to look for, so read the result as well.
"""

from __future__ import annotations

import argparse
import getpass
import json
import re
import socket
import subprocess
import sys
from pathlib import Path

OUR_SERVER = "3dpo"
PLACEHOLDER = re.compile(r"^<\d+ entr(y|ies) redacted>$")
# Start-up lists that describe the owner's own setup. Replaced wherever the key appears.
LISTS = ("skills", "slash_commands", "commands", "plugins", "agents", "marketplaces", "disabledPluginIds")
ID_KEY = re.compile(
    r"^(stored_login_)?(chatgpt_?)?(account|organi[sz]ation|org|user|workspace|installation|device|machine)_?(uu)?id$", re.I
)
# Values that name the person, their organisation or their Mac, or describe their account.
NAMED_KEYS = {"organization", "organizationName", "email", "emailAddress", "hostname", "subscriptionType", "planType", "plan_type", "credential_expires_at"}
# Keys and tokens by the name they go under, whatever shape they have.
SECRET_KEYS = {"access_token", "refresh_token", "id_token", "apiKey", "api_key", "ANTHROPIC_API_KEY", "OPENAI_API_KEY", "CODEX_API_KEY"}

EMAIL = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}")
HOME = re.compile(r"(?<![\w.-])/(?:Users|home)/(?!Shared\b)[^/\s\"'`:,;)\]}>]+")
TEMP = re.compile(r"/var/folders/[A-Za-z0-9_]{2}/[A-Za-z0-9_]+")
SECRETS = [
    (re.compile(r"sk-(?:ant-)?[A-Za-z0-9_-]{20,}"), "<redacted-key>"),
    (re.compile(r"eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]+"), "<redacted-jwt>"),
    (re.compile(r'("(?:access_token|refresh_token|id_token|apiKey|api_key)"\s*:\s*)"[^"]+"'), r'\1"<redacted>"'),
]
TEXT = [
    (EMAIL, "<redacted-email>"),
    *SECRETS,
    (HOME, "~"),
    (TEMP, "/var/folders/<redacted>"),
    (re.compile(r"\breq_[A-Za-z0-9]{12,}"), "req_<redacted>"),
]
BASE64 = re.compile(r"^[A-Za-z0-9+/=\r\n]{2000,}$")


def machine_names() -> tuple[list[str], list[str]]:
    """The person's names and the Mac's names on the machine running this script."""

    def run(*argv: str) -> str:
        try:
            return subprocess.run(argv, capture_output=True, text=True, timeout=5).stdout.strip()
        except (OSError, subprocess.SubprocessError):
            return ""

    people = {Path.home().name, getpass.getuser(), *run("id", "-F").split(), *run("git", "config", "user.name").split()}
    host = socket.gethostname()
    hosts = {host, host.split(".")[0], run("scutil", "--get", "LocalHostName"), run("scutil", "--get", "ComputerName")}
    def longest_first(names: set[str]) -> list[str]:
        return sorted({n.lower() for n in names if len(n) >= 4}, key=len, reverse=True)

    return longest_first(people), longest_first(hosts)


def alone(word: str) -> re.Pattern:
    """The word where it is not part of a longer one, in any letter case."""
    return re.compile(rf"(?<![A-Za-z]){re.escape(word)}(?![A-Za-z])", re.I)


def substitute(pattern: re.Pattern, replacement, value: str, owners: list[int] | None):
    """Replaces every match. `owners` says which piece of a stream each character came from; a
    replacement belongs to the piece its match began in."""
    out, kept, last, n = [], [], 0, 0
    for m in pattern.finditer(value):
        new = replacement(m) if callable(replacement) else m.expand(replacement)
        out += [value[last:m.start()], new]
        if owners is not None:
            kept += owners[last:m.start()] + [owners[m.start()]] * len(new)
        last, n = m.end(), n + 1
    out.append(value[last:])
    if owners is not None:
        kept += owners[last:]
    return "".join(out), (kept if owners is not None else None), n


class Clean(str):
    """A piece of a stream that was already scrubbed together with its neighbours."""


def fragment(v, blocks: dict):
    """If this line carries a piece of streamed text: which stream, and where the piece is."""
    if not isinstance(v, dict):
        blocks["run"] = blocks.get("run", 0) + 1
        return None
    event = v.get("event")
    if v.get("type") == "stream_event" and isinstance(event, dict):  # Claude
        index, delta = event.get("index"), event.get("delta")
        if event.get("type") == "content_block_start":
            blocks[index] = blocks.get(index, 0) + 1
        if event.get("type") == "content_block_delta" and isinstance(delta, dict):
            for field in ("text", "partial_json", "thinking"):
                if isinstance(delta.get(field), str):
                    return ("block", v.get("parent_tool_use_id"), index, blocks.get(index, 0), field), delta, field
    if "type" not in v and isinstance(event, dict) and event.get("type") in ("textDelta", "thinking") and isinstance(event.get("text"), str):
        return ("step", event["type"], blocks.get("run", 0)), event, "text"  # a scripted session: a run of text steps
    blocks["run"] = blocks.get("run", 0) + 1
    method, params = v.get("method"), v.get("params")
    if isinstance(method, str) and method.lower().endswith("delta") and isinstance(params, dict) and isinstance(params.get("delta"), str):  # Codex
        return (method, params.get("itemId"), params.get("summaryIndex"), params.get("contentIndex")), params, "delta"
    return None


def streams(values: list) -> list[list]:
    """The pieces of each streamed block in a file, as (line number, holder, field), in order."""
    found, blocks = {}, {}
    for number, v in enumerate(values, 1):
        piece = fragment(v, blocks)
        if piece:
            found.setdefault(piece[0], []).append((number, piece[1], piece[2]))
    return list(found.values())


def entry_name(entry) -> str:
    return entry if isinstance(entry, str) else str(entry.get("name", "")) if isinstance(entry, dict) else ""


class Scrubber:
    def __init__(self, names: list[str] | None = None, mapping: dict[str, str] | None = None):
        people, hosts = machine_names()
        people = sorted({*people, *(n.lower() for n in names or [])}, key=len, reverse=True)
        self.mapping = [(re.compile(re.escape(old)), (lambda m, new=new: new)) for old, new in (mapping or {}).items()]
        dashed = [(re.compile(rf"(?<![A-Za-z0-9])-(?:Users|home)-{re.escape(n)}(?![A-Za-z0-9])", re.I), "~") for n in people]
        self.words = dashed + [(alone(n), "host") for n in hosts] + [(alone(n), "user") for n in people]
        self.servers: dict[str, str] = {}
        self.count = 0

    # MARK: text

    def text(self, value: str) -> str:
        return self.owned(value, None)[0]

    def owned(self, value: str, owners: list[int] | None):
        for pattern, replacement in self.mapping:
            value, owners, _ = substitute(pattern, replacement, value, owners)
        for pattern, replacement in [*TEXT, *self.words]:
            value, owners, n = substitute(pattern, replacement, value, owners)
            self.count += n
        return value, owners

    def stream(self, pieces: list) -> None:
        """Scrubs the pieces of one streamed block as the single string they spell."""
        parts = [holder[field] for _, holder, field in pieces]
        owners = [i for i, part in enumerate(parts) for _ in part]
        scrubbed, owners = self.owned("".join(parts), owners)
        out = [[] for _ in parts]
        for character, owner in zip(scrubbed, owners):
            out[owner].append(character)
        for (_, holder, field), characters in zip(pieces, out):
            holder[field] = Clean("".join(characters))

    # MARK: JSON values

    def value(self, v, key: str = ""):
        if isinstance(v, dict):
            return self.object(v)
        if isinstance(v, list):
            return [self.value(item) for item in v]
        if isinstance(v, Clean):
            return v
        if isinstance(v, str):
            if key == "signature" and len(v) > 64:
                return self.replaced(f"<signature: {len(v)} characters removed>")
            if BASE64.match(v):
                return self.replaced(f"<data: {len(v)} base64 characters removed>")
            return self.text(v)
        return v

    def replaced(self, placeholder):
        self.count += 1
        return placeholder

    def object(self, o: dict) -> dict:
        params = o.get("params")
        if o.get("method") == "mcpServer/startupStatus/updated" and isinstance(params, dict):
            name = params.get("name")
            if isinstance(name, str) and name != OUR_SERVER:
                o = {**o, "params": {**params, "name": self.servers.setdefault(name, f"<server {len(self.servers) + 1}>")}}
                self.count += 1
        if o.get("method") == "remoteControl/status/changed" and isinstance(params, dict) and params.get("serverName"):
            o = {**o, "params": {**params, "serverName": self.replaced("<redacted>")}}  # the Mac's name on the network
        out = {}
        for key, v in o.items():
            if isinstance(v, str) and v and (ID_KEY.match(key) or key in NAMED_KEYS | SECRET_KEYS):
                out[key] = self.replaced("<redacted>")
            elif key in LISTS and isinstance(v, list):
                out[key] = self.counted(v)
            elif key == "tools" and isinstance(v, list) and all(isinstance(t, str) for t in v):
                ours = [t for t in v if not t.startswith("mcp__") or t.startswith(f"mcp__{OUR_SERVER}__")]
                out[key] = ours + self.counted([t for t in v if t not in ours])
            elif key == "mcp_servers" and isinstance(v, list):
                ours = [s for s in v if isinstance(s, dict) and s.get("name") == OUR_SERVER]
                out[key] = [self.value(s) for s in ours] + self.counted([s for s in v if s not in ours])
            elif key == "others" and isinstance(v, dict) and v and all(re.fullmatch(r"[0-9a-f]{8,}", k) for k in v):
                # usage figures keyed by an opaque id of the account's
                out[key] = {f"<scope {i + 1}>": self.value(item) for i, item in enumerate(v.values())}
                self.count += len(v)
            else:
                out[self.text(key)] = self.value(v, key)
        return out

    def counted(self, items: list) -> list:
        """A list's content replaced with how long it was, in the shape of its entries."""
        if not items:
            return []
        if all(PLACEHOLDER.match(entry_name(i)) for i in items):
            return items
        label = f"<{len(items)} {'entry' if len(items) == 1 else 'entries'} redacted>"
        self.count += 1
        return [{"name": label}] if isinstance(items[0], dict) else [label]

    # MARK: files

    def file(self, src: Path, dst: Path) -> None:
        dst.parent.mkdir(parents=True, exist_ok=True)
        try:
            text = src.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            sys.exit(f"{src}: not text; a recording holds no binary files")
        rows = list(lines(text))
        values = [parsed(line) if src.suffix == ".jsonl" else None for line, _ in rows]
        for pieces in streams(values):
            self.stream(pieces)
        out = []
        for (line, end), v in zip(rows, values):
            out.append((self.text(line) if v is None else json.dumps(self.value(v), separators=(",", ":"), ensure_ascii=False)) + end)
        dst.write_text("".join(out), encoding="utf-8")


def parsed(line: str):
    """The line as a JSON object or list, or None for anything else."""
    try:
        v = json.loads(line)
    except ValueError:
        return None
    return v if isinstance(v, (dict, list)) else None


def lines(text: str):
    """Each line with its own line ending, so a file is written back exactly as it was laid out."""
    for line in text.splitlines(keepends=True):
        body = line.rstrip("\r\n")
        yield body, line[len(body):]


# MARK: checking


def problems(path: Path, scrubber: Scrubber) -> list[str]:
    found = []
    patterns = [("a home-folder path", HOME), ("an email address", EMAIL), ("a per-user temporary folder", TEMP),
                *[("a key or token", p) for p, _ in SECRETS], *[("a name of the person or the Mac", p) for p, _ in scrubber.words]]

    def search(text: str, where: str) -> None:
        for label, pattern in patterns:
            hit = pattern.search(text)
            if hit and "<redacted" not in hit.group(0):
                found.append(f"{where}: {label}: {hit.group(0)[:60]}")

    rows = [line for line, _ in lines(path.read_text(encoding="utf-8"))]
    values = []
    for number, line in enumerate(rows, 1):
        where = f"{path}:{number}"
        search(line, where)
        values.append(parsed(line) if path.suffix == ".jsonl" else None)
        if path.suffix == ".jsonl" and line.strip():
            if values[-1] is None:
                found.append(f"{where}: not JSON")
            walk(values[-1], where, found)
    for pieces in streams(values):
        search("".join(holder[field] for _, holder, field in pieces), f"{path}:{pieces[0][0]} (a streamed block, joined)")
    return found


def walk(v, where: str, found: list[str]) -> None:
    if isinstance(v, list):
        for item in v:
            walk(item, where, found)
    if not isinstance(v, dict):
        return
    params = v.get("params")
    if v.get("method") == "remoteControl/status/changed" and isinstance(params, dict) and params.get("serverName") not in (None, "", "<redacted>"):
        found.append(f"{where}: the Mac's name on the network under \"serverName\"")
    for key, item in v.items():
        if isinstance(item, str) and item and (ID_KEY.match(key) or key in NAMED_KEYS | SECRET_KEYS) and item != "<redacted>":
            found.append(f"{where}: an id, name or key under \"{key}\"")
        if isinstance(item, list) and (key in LISTS or key in ("tools", "mcp_servers")):
            for entry in item:
                name = entry_name(entry)
                listed = key in LISTS
                foreign_tool = key == "tools" and name.startswith("mcp__") and not name.startswith(f"mcp__{OUR_SERVER}__")
                foreign_server = key == "mcp_servers" and name != OUR_SERVER
                if (listed or foreign_tool or foreign_server) and not PLACEHOLDER.match(name):
                    found.append(f"{where}: \"{key}\" still lists {name[:40] or 'an entry'}")
                    break
        walk(item, where, found)


def files_under(path: Path) -> list[Path]:
    return sorted(p for p in path.rglob("*") if p.is_file()) if path.is_dir() else [path]


def main() -> None:
    parser = argparse.ArgumentParser(description="Remove personal details from a recorded agent session.")
    parser.add_argument("paths", nargs="+", metavar="PATH")
    parser.add_argument("--check", action="store_true", help="look for anything personal left in PATH; change nothing")
    parser.add_argument("--name", action="append", default=[], help="another word that names the person; repeatable")
    parser.add_argument("--map", action="append", default=[], metavar="FROM=TO", help="replace a literal string first; repeatable")
    args = parser.parse_args()
    scrubber = Scrubber(args.name, dict(item.split("=", 1) for item in args.map))

    if args.check:
        found = [p for path in args.paths for file in files_under(Path(path)) for p in problems(file, scrubber)]
        print("\n".join(found) if found else "nothing personal found")
        sys.exit(1 if found else 0)

    if len(args.paths) != 2:
        parser.error("give SRC and DST")
    src, dst = Path(args.paths[0]), Path(args.paths[1])
    for file in files_under(src):
        scrubber.file(file, dst / file.relative_to(src) if src.is_dir() else dst)
    print(f"{dst}: {scrubber.count} redactions")


if __name__ == "__main__":
    main()
