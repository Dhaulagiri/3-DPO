"""Hand a sliced file to Bambu Connect, which sends it to the printer once the user confirms."""

import subprocess
import time
from pathlib import Path
from urllib.parse import quote


class ConnectError(Exception):
    pass


def import_url(file: Path, name: str) -> str:
    path = quote(str(file.resolve()), safe="")
    return f"bambu-connect://import-file?path={path}&name={quote(name, safe='')}&version=1.0.0"


def hand_off(file: Path, name: str, app: Path) -> str:
    if not file.is_file():
        raise ConnectError(f"No sliced file at {file}. Run `3dpo slice` first.")
    if not app.exists():
        raise ConnectError(f"Bambu Connect not found at {app}.")
    url = import_url(file, name)
    if not is_running(app):
        # Bambu Connect loses a link that reaches it while it is starting, and opens without the
        # file. Start it first, and give its window time to load before the link is sent.
        subprocess.run(["open", "-a", str(app)], check=True)
        time.sleep(STARTING_TIME)
    subprocess.run(["open", url], check=True)
    return url


# Seconds from Bambu Connect being started to its window listening for links, with room to spare.
STARTING_TIME = 6


def is_running(app: Path) -> bool:
    found = subprocess.run(["pgrep", "-f", f"^{app}/Contents/MacOS/"], capture_output=True)
    return found.returncode == 0
