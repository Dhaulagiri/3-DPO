import Core
import Foundation
import TestSupport
import Testing

@Suite struct FakeEngines {
    let folder: URL
    let engine: FakeEngine

    init() throws {
        folder = try Fixtures.temporaryFolder("fake-engine")
        let design = DesignLocation(workingFolder: folder, name: "tray")
        try FileManager.default.createDirectory(at: design.folder, withIntermediateDirectories: true)
        try "# a tray\nLENGTH = 100\nWIDTH = 60  # mm\nHEIGHT = 25\nlip = 2\n".write(to: design.script, atomically: true, encoding: .utf8)
        engine = FakeEngine(design: design)
    }

    @Test func buildsABoxFromTheParameters() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        guard case .built(let report) = try await engine.fullBuild(BuildOptions(renderPreview: true)) else {
            Issue.record("the build failed")
            return
        }
        #expect(report.size == [100, 60, 25])
        #expect(!report.checksFailed)
        #expect(report.mesh.faces.count == 6)
        #expect(FileManager.default.fileExists(atPath: report.stl.path))
        #expect(report.preview != nil)
        #expect(try await engine.parameters().parameters.map(\.name) == ["LENGTH", "WIDTH", "HEIGHT"])
        let sliced = try await engine.slice(SliceRequest())
        #expect(FileManager.default.fileExists(atPath: sliced.file.path))
        #expect(sliced.summary.filaments.count == 1)
        #expect(await engine.calls == ["full", "params", "slice"])
    }

    @Test func aValueThatDoesNotBuildLeavesTheEngineWorking() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        await engine.setDoesNotBuild("HEIGHT", at: 0)
        guard case .doesNotBuild(let failure) = try await engine.liveRebuild(overrides: ["HEIGHT": .number(0)]) else {
            Issue.record("the value built")
            return
        }
        #expect(failure.message.contains("HEIGHT"))
        guard case .built(let live) = try await engine.liveRebuild(overrides: ["HEIGHT": .number(30)]) else {
            Issue.record("the next value did not build")
            return
        }
        #expect(live.size == [100, 60, 30])
        // a live rebuild leaves the code alone; apply writes it
        #expect(try String(contentsOf: engine.design.script, encoding: .utf8).contains("HEIGHT = 25"))
        try await engine.apply(overrides: ["HEIGHT": .number(30)])
        #expect(try String(contentsOf: engine.design.script, encoding: .utf8).contains("HEIGHT = 30\nlip = 2"))
    }

    @Test func markersInTheCodeCauseFailures() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try "LENGTH = 10\nWIDTH = 10\nHEIGHT = 10\n# FAKE_CHECK_FAIL\n".write(to: engine.design.script, atomically: true, encoding: .utf8)
        guard case .built(let report) = try await engine.fullBuild(BuildOptions()) else {
            Issue.record("the build failed outright")
            return
        }
        #expect(report.checksFailed)
        await #expect(throws: EngineError.self) { try await engine.slice(SliceRequest()) }
        try "# FAKE_BUILD_ERROR\n".write(to: engine.design.script, atomically: true, encoding: .utf8)
        guard case .failed = try await engine.fullBuild(BuildOptions()) else {
            Issue.record("the build worked")
            return
        }
    }

    @Test func aSelectionIsFoundAgain() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let reference = try await engine.describeFace(FacePick(face: 5))
        #expect(reference.label == "Flat face on the top")
        #expect(try await engine.resolve(reference.signature) == 5)
        #expect(try await engine.resolve(FaceSignature(type: "cylinder", vector: [1])) == nil)
    }

    @Test func addingABaseMakesThePartTaller() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let result = try await engine.meshOperation(.addBase(thickness: 2, margin: 0))
        #expect(result.changedDesign)
        guard case .built(let report) = try await engine.fullBuild(BuildOptions()) else {
            Issue.record("the build failed")
            return
        }
        #expect(report.size == [100, 60, 27])
    }
}

@Suite struct ScriptedSessions {
    func write(_ files: [String: String]) throws -> URL {
        let folder = try Fixtures.temporaryFolder("scripted")
        for (path, text) in files {
            let file = folder.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        return folder
    }

    static let manifest = """
        {"format": 1, "agent": "claude", "recordedWith": "claude 0.0.0", "description": "A tray.", "design": "tray",
         "turns": [{"prompt": "A tray", "steps": "turn-01.jsonl"}]}
        """

    @Test func readsEveryKindOfStep() throws {
        let folder = try write([
            "session.json": Self.manifest,
            "turn-01.jsonl": """
                {"event": {"type": "textDelta", "text": "Here is the tray."}}
                {"write": {"path": "designs/tray/part.py", "from": "files/part.py"}}

                {"tool": {"name": "3dpo_build", "arguments": {}}}
                {"event": {"type": "permission", "id": "p1", "tool": "Bash", "summary": "ls"}}
                {"awaitPermission": {"id": "p1", "recorded": "deny"}}
                {"awaitCancel": {}}
                {"event": {"type": "turnFinished", "status": "cancelled"}}
                """,
            "files/part.py": "LENGTH = 100\n",
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        let session = try ScriptedSession(folder: folder)
        #expect(session.manifest.agent == .claude)
        #expect(session.turns.count == 1)
        let write = ScriptedSession.FileWrite(path: "designs/tray/part.py", from: "files/part.py")
        #expect(session.turns[0].steps == [
            .event(.textDelta("Here is the tray.")),
            .write(write),
            .tool(ScriptedSession.ToolCall(name: "3dpo_build")),
            .event(.permission(PermissionRequest(id: "p1", tool: "Bash", summary: "ls"))),
            .awaitPermission(id: "p1", recorded: .deny),
            .awaitCancel,
            .event(.turnFinished(TurnResult(status: .cancelled))),
        ])
        #expect(try session.content(of: write) == Data("LENGTH = 100\n".utf8))
        for step in session.turns[0].steps {
            #expect(try JSONDecoder().decode(ScriptedSession.Step.self, from: JSONEncoder().encode(step)) == step)
        }
    }

    @Test func refusesAStepThatWritesOutsideTheWorkingFolder() throws {
        let folder = try write([
            "session.json": Self.manifest,
            "turn-01.jsonl": #"{"write": {"path": "../elsewhere.py", "from": "files/part.py"}}"#,
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(throws: ScriptedSession.LoadError.pathEscapes("../elsewhere.py")) { try ScriptedSession(folder: folder) }
    }

    @Test func saysWhichLineIsWrong() throws {
        let folder = try write([
            "session.json": Self.manifest,
            "turn-01.jsonl": "{\"event\": {\"type\": \"textDelta\", \"text\": \"ok\"}}\n{\"event\": {}, \"tool\": {\"name\": \"x\"}}\n",
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            _ = try ScriptedSession(folder: folder)
            Issue.record("a step with two members was accepted")
        } catch let ScriptedSession.LoadError.badStep(file, line, _) {
            #expect(file == "turn-01.jsonl")
            #expect(line == 2)
        }
    }

    @Test func refusesANewerFormat() throws {
        let folder = try write(["session.json": Self.manifest.replacingOccurrences(of: "\"format\": 1", with: "\"format\": 2")])
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(throws: ScriptedSession.LoadError.newerFormat(2)) { try ScriptedSession(folder: folder) }
    }
}

@Suite @MainActor struct Fakes {
    @Test func theFakeLinkOpenerOpensNothingAndRemembers() {
        let opener = FakeLinkOpener()
        let link = URL(string: "bambu-connect://import-file?path=%2Ftmp%2Ftray.gcode.3mf&name=tray&version=1.0.0")!
        #expect(opener.open(link))
        #expect(opener.opened == [link])
    }

    @Test func recordingActionsRememberWhatWasAsked() {
        let actions = RecordingDesignActions()
        actions.send(Prompt("A tray", planFirst: true))
        actions.setParameter("WALL", to: .number(2))
        actions.goBack()
        #expect(actions.calls == [.send(Prompt("A tray", planFirst: true)), .setParameter("WALL", .number(2)), .goBack])
    }

    @Test func theFixturesFolderIsInTheBundle() {
        #expect(FileManager.default.fileExists(atPath: Fixtures.folder.appending(component: "README.md").path))
    }
}
