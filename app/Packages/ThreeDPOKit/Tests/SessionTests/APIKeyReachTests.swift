import AgentKit
import Core
import DesignDocument
@testable import EngineBridge
import Foundation
import Synchronization
@testable import Session
import TestSupport
import Testing

/// A whole design worked on with an API key: a real child process stands in for Claude Code and
/// says the key back, and real child processes stand in for the workers that build and slice. The
/// key is made up. Nothing it reaches but the agent's own program may have it.
@MainActor
@Suite(.timeLimit(.minutes(2))) struct APIKeyReachTests {
    nonisolated static let text = "sk-test-0123456789abcdefghijklmnop"

    /// Says it is ready, notes the environment it was started with, and builds nothing.
    static let worker = #"""
        import json, os, sys
        here = os.path.dirname(os.path.abspath(__file__))
        with open(os.path.join(here, "worker-%d.json" % os.getpid()), "w") as notes:
            json.dump({"environment": dict(os.environ), "arguments": sys.argv}, notes)
        print(json.dumps({"ready": True, "protocol": 1}), flush=True)
        for line in sys.stdin:
            request = json.loads(line)
            print(json.dumps({"id": request["id"], "ok": False, "error": "nothing is built here", "trace": "", "kind": "build"}), flush=True)
        """#

    /// Starts as Claude Code does, and answers a message with the key from its environment.
    static let agent = #"""
        #!/usr/bin/python3
        import json, os, sys
        key = os.environ.get("ANTHROPIC_API_KEY", "none")
        def say(message):
            print(json.dumps(message), flush=True)
        for line in sys.stdin:
            message = json.loads(line)
            if message["type"] == "control_request":
                say({"type": "control_response", "response": {"subtype": "success", "request_id": message["request_id"], "response": {}}})
            if message["type"] == "user":
                say({"type": "system", "subtype": "init", "session_id": "made-up", "model": "stand-in"})
                say({"type": "stream_event", "event": {"type": "content_block_start", "index": 0, "content_block": {"type": "text", "text": ""}}})
                say({"type": "stream_event", "event": {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": "The key is " + key + "."}}})
                say({"type": "stream_event", "event": {"type": "content_block_stop", "index": 0}})
                say({"type": "result", "subtype": "success", "is_error": False, "result": "The key is " + key + ".", "session_id": "made-up"})
        """#

    @Test func theKeyIsNotInTheDocumentNorWithTheWorkers() async throws {
        let folder = try Fixtures.temporaryFolder("key-reach")
        defer { try? FileManager.default.removeItem(at: folder) }
        let program = folder.appending(component: "claude"), worker = folder.appending(component: "worker.py")
        try Self.agent.write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        try Self.worker.write(to: worker, atomically: true, encoding: .utf8)

        var agents = LiveAgentLauncher.Configuration(claude: program, codex: nil)
        agents.key = { _ in APIKey(Self.text) }
        var engine = EngineConfiguration(
            python: URL(filePath: "/usr/bin/python3"),
            bambuStudio: folder.appending(component: "No Studio.app"), bambuConnect: folder.appending(component: "No Connect.app"))
        engine.workerArguments = [worker.path]
        let made = Mutex<[WorkerEngine]>([])
        let environment = SessionEnvironment(
            agents: LiveAgentLauncher(agents),
            makeEngine: { [engine] in
                let engine = WorkerEngine(design: $0, configuration: engine, builderRole: .standIn)
                made.withLock { $0.append(engine) }
                return engine
            },
            template: Bench.template, workingFolders: folder.appending(component: "work"),
            units: { .imperial }, tweakPause: .milliseconds(30), designName: "block")
        let session = Session(package: Session.newDesign(in: environment), undoManager: UndoManager(), environment: environment)
        session.start()
        session.send(Prompt("Say the key"))
        let deadline = ContinuousClock.now + .seconds(60)
        func answer() -> String? {
            session.package.transcript.compactMap { if case .assistant(let text) = $0.kind { text } else { nil } }.first
        }
        func workers() throws -> [JSONValue] {
            try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix("worker-") }.compactMap { try? JSONValue(data: Data(contentsOf: $0)) }
        }
        while answer() == nil || session.isBusy, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(answer() == "The key is \(APIKey.placeholder).", "the agent had the key, and what it said was cleaned")

        // The agent still runs, with the key, when the workers start.
        for engine in made.withLock({ $0 }) { try await engine.warmUp() }

        // The document as it is saved, and the record of the session that goes beside it.
        let saved = folder.appending(component: "Saved.3dpo")
        try session.package.fileWrapper().write(to: saved, options: .atomic, originalContentsURL: nil)
        try JSONEncoder().encode(session.record).write(to: folder.appending(component: "record.json"))
        let started = try workers()
        #expect(started.count == 2, "one worker builds and one slices")
        for worker in started {
            #expect(worker["environment"]?.objectValue?.isEmpty == false)
            #expect(worker["environment"]?["ANTHROPIC_API_KEY"]?.stringValue != Self.text)
        }
        await session.close()

        // Everything written, the workers' notes of their environment and the working folder included.
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)!.compactMap { $0 as? URL }
        #expect(files.contains { $0.path.contains("Saved.3dpo/") })
        let holding = files.filter { (try? Data(contentsOf: $0))?.range(of: Data(Self.text.utf8)) != nil }
        #expect(holding.map(\.lastPathComponent) == [])
    }
}
