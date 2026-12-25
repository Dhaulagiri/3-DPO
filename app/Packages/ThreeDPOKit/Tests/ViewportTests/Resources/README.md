# Test parts and reference images

Generated parts only (`AGENTS.md`: no one else's models in the repository).

- `plate-508.pkvm` is `scripts/viewport-parts/dense_part.py`, 508 faces, tessellated at 0.3 mm and 1.2 rad.
- `cable-clip.pkvm` is `designs/cable-clip/part.py` at 0.05 mm and 0.3 rad.

To make them again, from the repository root:

```sh
PYTHONDONTWRITEBYTECODE=1 uv run python - <<'PY'
import sys
from pathlib import Path

sys.path.insert(0, "scripts/viewport-parts")
import export_part

out = Path("app/Packages/ThreeDPOKit/Tests/ViewportTests/Resources")
for name, script, tolerance, angular, source in [
    ("plate-508", "scripts/viewport-parts/dense_part.py", 0.3, 1.2, "dense_part.py"),
    ("cable-clip", "designs/cable-clip/part.py", 0.05, 0.3, "cable-clip"),
]:
    export_part.export(export_part.load_part(Path(script)), out / f"{name}.pkvm", tolerance, angular, source)
PY
```

`references/` holds what `ViewportImage.render` should draw. `ImageTests.swift` says how to make
them again after a deliberate change.
