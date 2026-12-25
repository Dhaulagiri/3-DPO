"""Whether a slice registered Bambu Studio with macOS as an app, which is what puts it in the Dock.

`lsappinfo` reports every app as it starts. It needs no permission and draws nothing.
"""

import re
import subprocess
import tempfile
import time
from pathlib import Path


class DockWatch:
    """Listens from the start of a `with` block to its end."""

    def __enter__(self):
        self.heard = tempfile.NamedTemporaryFile(suffix=".txt")
        self.listener = subprocess.Popen(["/usr/bin/lsappinfo", "listen", "+all", "forever"], stdout=self.heard)
        self._probe()
        return self

    def __exit__(self, *_):
        try:
            self._probe()  # reports come in order, so whatever came before this has been heard
        finally:
            self.listener.kill()
            self.listener.wait()
        self.apps = self._processes()
        self.heard.close()

    def shown(self, log: Path) -> set[int]:
        """Which of the slicer's processes named in `slicer.log` registered as apps."""
        slicers = {int(number) for number in re.findall(r"Bambu Studio runs as process (\d+)", log.read_text())}
        assert slicers, "the log does not say which process the slicer was"
        return slicers & self.apps

    def _processes(self) -> set[int]:
        return {int(number) for number in re.findall(r'"pid"=(\d+)', Path(self.heard.name).read_text(errors="replace"))}

    def _probe(self) -> None:
        """Start an app that has no icon, until it is reported. Without this a watch that hears
        nothing at all would look like good news."""
        script = 'ObjC.import("AppKit"); $.NSApplication.sharedApplication; $.NSProcessInfo.processInfo.processIdentifier'
        for _ in range(20):
            number = subprocess.run(["/usr/bin/osascript", "-l", "JavaScript", "-e", script], capture_output=True, text=True, check=True).stdout
            for _ in range(4):
                if int(number) in self._processes():
                    return
                time.sleep(0.05)
        raise RuntimeError("lsappinfo does not report the apps that start")
