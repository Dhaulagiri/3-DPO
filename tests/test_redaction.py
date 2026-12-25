"""The recording scrubber takes API keys out. The keys here are made up."""

import json
import subprocess
import sys
from pathlib import Path

SCRIPT = Path(__file__).parents[1] / "scripts" / "redact_recording.py"
KEYS = ["sk-ant-api03-0123456789abcdefghijklmnop", "sk-proj-0123456789abcdefghijklmnop"]


def scrub(folder, name, text):
    source, result = folder / name, folder / f"clean-{name}"
    source.write_text(text)
    subprocess.run([sys.executable, str(SCRIPT), str(source), str(result)], check=True, capture_output=True)
    return result.read_text()


def test_a_key_handed_to_codex_is_taken_out(tmp_path):
    for key in [*KEYS, "a-key-of-another-shape-0123456789"]:
        line = {"sent": {"method": "account/login/start", "params": {"type": "apiKey", "apiKey": key}}}
        assert key not in scrub(tmp_path, "codex.jsonl", json.dumps(line) + "\n")


def test_a_key_in_what_an_agent_says_is_taken_out(tmp_path):
    for key in KEYS:
        assert key not in scrub(tmp_path, "said.jsonl", json.dumps({"type": "result", "result": f"401 for {key}"}) + "\n")
        assert key not in scrub(tmp_path, "last-words.txt", f"ANTHROPIC_API_KEY={key}\n")
