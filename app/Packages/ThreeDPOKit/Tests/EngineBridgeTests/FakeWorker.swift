import Core
import EngineBridge
import Foundation
import TestSupport

/// A worker that speaks docs/worker-protocol.md and builds nothing, for a design in a temporary
/// folder. It answers every operation with fixed figures, notes each request it gets in
/// `requests.jsonl`, and misbehaves when an override asks it to.
struct FakeWorker {
    let folder: URL
    let design: DesignLocation

    init(ready: String = #"{"ready": true, "import_seconds": 0.01, "protocol": 1}"#) throws {
        folder = try Fixtures.temporaryFolder("fake-worker")
        design = DesignLocation(workingFolder: folder.appending(component: "work"), name: "tray")
        try FileManager.default.createDirectory(at: design.folder, withIntermediateDirectories: true)
        try "WALL = 2\n".write(to: design.script, atomically: true, encoding: .utf8)
        try Self.script.write(to: folder.appending(component: "worker.py"), atomically: true, encoding: .utf8)
        try ready.write(to: folder.appending(component: "ready.json"), atomically: true, encoding: .utf8)
        try MeshFixtures.box(size: [40, 20, 10]).data.write(to: folder.appending(component: "box.pkvm"))
        try LayerFixtures.box(size: [4, 4, 1]).data.write(to: folder.appending(component: "box.pklr"))
    }

    var configuration: EngineConfiguration {
        var configuration = EngineConfiguration(
            python: URL(filePath: "/usr/bin/python3"),
            bambuStudio: folder.appending(component: "No Studio.app"), bambuConnect: folder.appending(component: "No Connect.app"))
        configuration.workerArguments = [folder.appending(component: "worker.py").path]
        configuration.layerReaderArguments = configuration.workerArguments
        return configuration
    }

    /// Every request so far, each with the `pid` of the worker that got it.
    func requests() throws -> [JSONValue] {
        try String(contentsOf: folder.appending(component: "requests.jsonl"), encoding: .utf8)
            .split(separator: "\n").map { try JSONValue(data: Data($0.utf8)) }
    }

    func requests(_ operation: String) throws -> [JSONValue] {
        try requests().filter { $0["op"]?.stringValue == operation }
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }

    private static let script = #"""
        import json, os, shutil, subprocess, sys, time

        HERE = os.path.dirname(os.path.abspath(__file__))
        built = False
        BODIES = [{"label": "block", "colour": "#FFFFFF", "design_colour": "#FFFFFF", "slot": 1},
                  {"label": "left eye", "colour": "#00FF00", "design_colour": None, "slot": 2}]
        FILAMENTS = [{"slot": 1, "name": "PLA", "colour": "#FFFFFF"}, {"slot": 2, "name": "PLA", "colour": "#00FF00"}]

        COST = {"changes": 4, "minutes": 6.0, "grams": 2.0, "main": "block",
                "bodies": [{"label": "block", "layers": 25, "low": 0, "high": 5, "changes": 0},
                           {"label": "left eye", "layers": 4, "low": 4.2, "high": 5, "changes": 4}],
                "shared": {"labels": ["left eye", "right eye"], "changes": 4}}

        def fail(kind, message):
            return {"ok": False, "error": message, "trace": "Traceback: part.py, line 1", "kind": kind}

        def misbehave(how):
            if how == "die":
                sys.stderr.write("Segmentation fault: 11\n")
                sys.stderr.flush()
                os._exit(3)
            if how == "die mid-answer":
                sys.stdout.write('{"ok": true, "fac')
                sys.stdout.flush()
                misbehave("die")
            if how == "hang":
                child = subprocess.Popen(["/bin/sleep", "600"])
                with open(os.path.join(HERE, "child.pid"), "w") as f:
                    f.write(str(child.pid))
                time.sleep(600)
            if how == "babble":
                print("this is not JSON", flush=True)

        def answer(r):
            global built
            op = r["op"]
            over = r.get("overrides", {})
            if op in ("live", "full"):
                how = over.get("MODE") or open(os.path.join(HERE, "work/designs/tray/part.py")).read().strip().partition("MODE=")[2]
                misbehave(how)
                if how == "internal":
                    return fail("internal", "FileNotFoundError: no presets")
                if over.get("WALL") == 40:
                    return fail("build", "ValueError: WALL = 40 leaves no solid")
                if how == "raise":
                    return fail("build", "NameError: name 'Bx' is not defined")
                shutil.copy(os.path.join(HERE, "box.pkvm"), r["mesh_out"])
                built = True
            if op == "live":
                return {"faces": 6, "triangles": 12, "size": [40, 20, 10], "volume": None,
                        "bodies": BODIES, "filaments": FILAMENTS, "colour_cost": COST,
                        "seconds": {"exec": 0.01, "total": 0.02}}
            if op == "full":
                out = os.path.join(r["workdir"], "designs", r["name"], "out")
                return {"name": r["name"], "size": [40, 20, 10], "volume_mm3": 8000.0, "solids": 1, "triangles": 12,
                        "checks": [{"name": "size", "status": "stale" if r["tweaked"] else "ok", "detail": "as expected"}],
                        "failed": False, "stl": out + "/part.stl", "step": out + "/part.step",
                        "preview": out + "/preview.png" if r["render"] else None, "faces": 6, "viewport_triangles": 12,
                        "bodies": BODIES, "filaments": FILAMENTS, "colour_cost": COST,
                        "param_faces": [{"parameter": "WALL", "faces": [4, 5], "note": None}],
                        "face_list": [{"label": "Flat face facing -X", "place": "area 200.0 mm2"}] * 6, "seconds": {"total": 0.5}}
            if op == "params":
                base = {"unit": "mm", "range": None, "hint": None, "group": None, "derived": False, "internal": False}
                return {"parametric_expect": False, "params": [
                    {**base, "name": "WALL", "value": 2, "type": "int", "kind": "length", "range": [1.2, 4], "hint": "1.2..4",
                     "group": "Walls", "line": 1},
                    {**base, "name": "LABEL", "value": "M4", "type": "str", "kind": "text", "unit": None, "line": 2},
                    {**base, "name": "LID", "value": True, "type": "bool", "kind": "flag", "unit": None, "line": 3},
                    {**base, "name": "OFFSET", "value": [1, 2.5], "type": "vec", "kind": "vec", "line": 4},
                    {**base, "name": "inner", "value": 1, "type": "int", "kind": "length", "line": 5, "internal": True},
                    {**base, "name": "OUTER", "value": None, "type": "float", "kind": "length", "line": 6, "derived": True}]}
            if op == "apply":
                return {}
            if op in ("describe", "resolve") and not built:
                return fail("request", "nothing has been built")
            if op == "describe":
                reply = {"label": "Flat face facing +Z", "text": "A flat face.", "signature": {"type": "plane", "vec": [0, 0, 10]},
                         "body": BODIES[1]}
                if r.get("spot"):
                    on_it = r["point"][2] == 10
                    reply["spot"] = {"point": r["point"], "normal": [0, 0, 1], "text": "- a spot"} if on_it else None
                return reply
            if op == "resolve":
                return {"face": 5 if r["signature"]["type"] == "plane" else None, "distance": 0.1}
            if op == "help":
                return {"text": "Help on " + r["name"]}
            if op == "import_mesh":
                if r["source"].endswith("broken.stl"):
                    return fail("request", "the repair changed the volume by 90%")
                return {"triangles": 12, "size": [30, 20, 10], "volume_mm3": 6000, "bodies": 1,
                        "repair": {"volume_change_pct": 0.2, "accepted": True}, "negative_parts_removed_mm3": 0, "scaled_to_fit_percent": 64.5,
                        "attribution": {"title": "A knob", "designer": "Someone", "profile_author": None, "licence": "BY",
                                        "design_model_id": "12", "design_profile_id": None},
                        "description": "Turns.", "project": {"plates": [{"index": 1, "name": None, "objects": 2}],
                                                              "filaments": [{"slot": 1, "name": "PLA", "colour": "#FF0000"}],
                                                              "layer_commands": 3}}
            if op == "measure":
                return {"size": [30, 20.456, 10], "volume_mm3": 6000, "triangles": 12, "bodies": 1, "flat_bottom_area_mm2": 600,
                        "openings": [{"axis": "z", "centre": [0, 0, 5], "diameter": 6.1}]}
            if op in ("scale", "add_base", "fit_to"):
                return {"summary": "Did " + op + ".", "changed": True}
            if op == "fit_test":
                if r.get("around") == 9:
                    return fail("build", "DesignError: fit_test.py, line 3: no")
                shutil.copy(os.path.join(HERE, "box.pkvm"), r["mesh_out"])
                return {"parameter": "LID_CLEARANCE", "clearances": [0.1, 0.15, 0.2, 0.25, 0.3], "how": "Try it.", "size": [92, 40, 6],
                        "checks": [{"name": "valid solid", "status": "ok", "detail": "two"}], "preview": "/elsewhere/preview.png"}
            if op == "split":
                if r["fit"] == "loose":
                    return fail("build", "SliceError: Cut 1 is within 5 mm of the end of the object.")
                folder = os.path.join(r["workdir"], "designs", r["name"], "out", "split")
                os.makedirs(folder, exist_ok=True)
                for name in ("piece-1", "piece-2", "peg-1", "cut-1"):
                    shutil.copy(os.path.join(HERE, "box.pkvm"), os.path.join(folder, name + ".pkvm"))
                piece = {"volume_mm3": 4000, "turned": False, "checks": [], "bodies": BODIES, "size": [20, 20, 10]}
                return {"cuts": r.get("cuts") or [{"axis": "x", "at": 0}], "bounds": [[-20, -10, 0], [20, 10, 10]], "clearance": 0.15,
                        "pieces": [{**piece, "number": 1, "name": "left", "bed": 1, "place": [100, 120]},
                                   {**piece, "number": 7 if r["fit"] == "tight" else 2, "name": "right", "bed": 2, "place": [128, 128]}],
                        "pegs": [{"across": 8, "size": [8, 20, 8], "count": 2, "bed": 1, "places": [[60, 120], [60, 140]], "bodies": []}],
                        "joints": [{"cut": 1, "pieces": [1, 2], "pegs": [8, 8]}], "beds": 25 if r.get("cuts") == [{"axis": "x", "at": 4.5}] else 2, "order": [], "problem": "", "notes": ["Mind the paint."]}
            if op == "slice":
                if r.get("plate") == 9:
                    return fail("slice", "T65535: the slicer was probably run inside a sandbox")
                if r.get("plate") == 8:
                    misbehave("hang")
                out = os.path.join(r["workdir"], "designs", r["name"], "out", r["name"] + ".gcode.3mf")
                return {"file": out, "seconds": 780, "grams": 2.1, "metres": 0.68, "layers": 65, "machine": "P2S", "process": "0.20mm",
                        "plate": "Textured PEI Plate", "warning": "", "supports": "tree", "wall_seconds": 3,
                        "filaments": [{"slot": 1, "name": "PLA", "grams": 2.1, "metres": 0.68, "colour": None, "wasted_grams": 0.4}],
                        "filament_changes": 6, "wasted_grams": 0.4, "change_seconds": 550.5, "bodies": BODIES}
            if op == "layers":
                sliced = open(r["file"]).read()
                misbehave(sliced)
                if sliced == "empty":
                    return fail("request", "The sliced file has no layers in it.")
                shutil.copy(os.path.join(HERE, "worker.py" if sliced == "nonsense" else "box.pklr"), r["out"])
                return {"layers": 5, "lines": 30, "seconds": 0.1}
            return fail("request", "no such operation")

        print(open(os.path.join(HERE, "ready.json")).read().strip(), flush=True)
        for line in sys.stdin:
            r = json.loads(line)
            with open(os.path.join(HERE, "requests.jsonl"), "a") as log:
                log.write(json.dumps({**r, "pid": os.getpid(), "cwd": os.getcwd()}) + "\n")
            if r["op"] == "quit":
                break
            reply = {"ok": True, **answer(r), "id": r["id"]}
            if r.get("overrides", {}).get("MODE") == "end without a line break":
                sys.stdout.write(json.dumps(reply))
                break
            print(json.dumps(reply), flush=True)
        """#
}

/// Whether a process exists. One that has ended but not been collected still does.
func isRunning(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 || errno == EPERM }

/// Waits for something that another process does in its own time.
func eventually(within limit: Duration = .seconds(10), _ condition: () async throws -> Bool) async throws -> Bool {
    let end = ContinuousClock.now + limit
    while ContinuousClock.now < end {
        if try await condition() { return true }
        try await Task.sleep(for: .milliseconds(20))
    }
    return try await condition()
}
