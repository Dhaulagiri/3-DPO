"""Just enough of the worker to drive the mesh operations over JSON lines, for a checkout that does
not have `threedpo.worker` yet. test_mesh_worker.py uses the real one when it is there."""

import json
import sys

from threedpo.mesh_worker import register

ops = {}
register(ops)
ops["slice"] = ops["slice_project"]
print(json.dumps({"ready": True, "protocol": 1}), flush=True)
for line in sys.stdin:
    request = json.loads(line)
    if request["op"] == "quit":
        break
    try:
        reply = {"ok": True, **ops[request["op"]](request)}
    except Exception as problem:
        reply = {"ok": False, "error": f"{type(problem).__name__}: {problem}", "kind": getattr(problem, "kind", "internal")}
    print(json.dumps({"id": request["id"], **reply}), flush=True)
