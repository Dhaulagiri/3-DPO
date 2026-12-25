"""Hand a sliced file to Bambu Connect, which sends it to the printer once the user confirms."""

import subprocess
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
    subprocess.run(["open", url], check=True)
    return url
