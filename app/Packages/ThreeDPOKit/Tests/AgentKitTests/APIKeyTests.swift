@testable import AgentKit
import Core
import Foundation
import TestSupport
import Testing

/// A person's API key goes to the agent's program and nowhere else. The key is made up, the store
/// is in memory, and a stand-in takes the agent's place.
@Suite(.timeLimit(.minutes(2))) struct APIKeyTests {
    static let text = "sk-test-0123456789abcdefghijklmnop"
    static let key = APIKey(text)!

    private static func launcher(_ standIn: StandInAgent, recordings: URL? = nil) throws -> LiveAgentLauncher {
        var launcher = try LiveAgentSessionTests.launcher(standIn, signedIn: false)
        launcher.configuration.key = { _ in key }
        if let recordings { launcher.configuration.environment[TrafficLog.variable] = recordings.path }
        return launcher
    }

    /// Every file under a folder that holds the key.
    private static func filesHolding(_ text: String, in folder: URL) throws -> [String] {
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)!.compactMap { $0 as? URL }
        return files.filter { (try? Data(contentsOf: $0))?.range(of: Data(text.utf8)) != nil }.map(\.lastPathComponent)
    }

    @Test func claudeGetsTheKeyInItsOwnEnvironmentAndKeepsItFromWhatItStarts() async throws {
        let standIn = try StandInAgent(.claude, cases: ["start"])
        let recordings = standIn.folder.appending(path: "recordings")
        let session = try Self.launcher(standIn, recordings: recordings).makeSession(LiveAgentSessionTests.launch(standIn))
        try await session.start()
        let started = try standIn.started()
        #expect(started["environment"]?["ANTHROPIC_API_KEY"]?.stringValue == Self.text)
        #expect(started["environment"]?["CLAUDE_CODE_SUBPROCESS_ENV_SCRUB"] == "1")
        #expect(started["arguments"]?.arrayValue?.contains { $0.stringValue?.contains(Self.text) == true } == false)
        #expect(started["files"]?["tools"]?.stringValue?.contains(Self.text) == false, "the tool relay's settings")
        // The app's own environment, which every other child starts from, is as it was.
        #expect(!ProcessInfo.processInfo.environment.values.contains { $0.contains(Self.text) })
        await session.close()
        try FileManager.default.removeItem(at: standIn.folder.appending(path: "notes.jsonl")) // the stand-in's own notes of the above
        #expect(try Self.filesHolding(Self.text, in: standIn.folder) == [])
        #expect(try FileManager.default.contentsOfDirectory(atPath: recordings.path).count == 1)
    }

    /// As its app server documents it: `account/login/start`, over its input, before the thread.
    /// The stand-in answers as Codex documents; this has not been tried with Codex itself.
    @Test func codexGetsTheKeyOverItsInputAndNotInItsEnvironment() throws {
        var wire = CodexWire(.init(workingFolder: URL(filePath: "/work"), apiKey: Self.key))
        let opened = wire.open()
        let after = wire.receive(try JSONValue.object(["id": opened.messages[0]["id"]!, "result": [:]]).data())
        #expect(after.messages.map { $0["method"]?.stringValue } == ["initialized", "account/login/start"])
        #expect(after.messages[1]["params"] == ["type": "apiKey", "apiKey": .string(Self.text)])
        let loggedIn = wire.receive(try JSONValue.object(["id": after.messages[1]["id"]!, "result": ["type": "apiKey"]]).data())
        #expect(loggedIn.messages.map { $0["method"]?.stringValue } == ["thread/start"])
    }

    @Test func aKeyCodexRefusesFailsTheStart() throws {
        var wire = CodexWire(.init(workingFolder: URL(filePath: "/work"), apiKey: Self.key))
        let opened = wire.open()
        let after = wire.receive(try JSONValue.object(["id": opened.messages[0]["id"]!, "result": [:]]).data())
        let refused = wire.receive(try JSONValue.object(["id": after.messages[1]["id"]!, "error": ["message": "not allowed"]]).data())
        #expect(refused.start == .failed(AgentFailure(message: "Codex did not take the API key: not allowed.", sessionEnded: true)))
    }

    @Test func codexIsStartedInAHomeApartAndLeavesTheKeyInNoFile() async throws {
        let standIn = try StandInAgent(.codex, cases: ["start"])
        let recordings = standIn.folder.appending(path: "recordings")
        let session = try Self.launcher(standIn, recordings: recordings).makeSession(LiveAgentSessionTests.launch(standIn))
        let starting = Task { try await session.start() }
        // The recording answers the start and has no login in it, so the start itself is not finished.
        for _ in 0..<2000 where standIn.receivedSoFar() < 3 { try await Task.sleep(for: .milliseconds(5)) }
        let started = try standIn.started()
        #expect(started["environment"]?["CODEX_HOME"]?.stringValue == standIn.folder.appending(path: "our-codex-with-key").path)
        #expect(started["environment"]?.objectValue?.values.contains { $0.stringValue?.contains(Self.text) == true } == false)
        #expect(started["arguments"] == ["app-server"])
        #expect(started["files"]?["settings"]?.stringValue?.contains("cli_auth_credentials_store = \"ephemeral\"") == true)
        #expect(try standIn.received().contains { $0["params"]?["apiKey"]?.stringValue == Self.text })
        await session.close()
        _ = try? await starting.value
        try FileManager.default.removeItem(at: standIn.folder.appending(path: "notes.jsonl"))
        #expect(try Self.filesHolding(Self.text, in: standIn.folder) == [])
        let recording = try #require(try FileManager.default.contentsOfDirectory(at: recordings, includingPropertiesForKeys: nil).first)
        #expect(try String(contentsOf: recording, encoding: .utf8).contains("\"apiKey\":\"\(APIKey.placeholder)\""))
    }

    /// What an agent says ends up in the conversation, which a design keeps, and in messages.
    @Test func aKeyTheAgentRepeatsIsTakenOut() async throws {
        let standIn = try StandInAgent(.claude, cases: ["start"], behaviour: .init(dies: ("start", 0, "401 for \(Self.text), also sk-te****mnop", 1)))
        let session = try Self.launcher(standIn).makeSession(LiveAgentSessionTests.launch(standIn))
        await #expect(throws: AgentFailure(message: "Claude stopped unexpectedly: 401 for <API key>, also <API key>", sessionEnded: true)) {
            try await session.start()
        }
    }

    @Test func aMissingKeyIsNotMadeUpForWithTheSignIn() throws {
        let defaults = UserDefaults(suiteName: "io.github.dhaulagiri.3dpo.tests.\(UUID().uuidString)")!
        let store = MemoryKeyStore()
        let settings = AgentAccessSettings(defaults: defaults, keys: store)
        #expect(try settings.keyToUse(for: .codex) == nil)
        settings.choose(.apiKey, for: .codex)
        #expect(throws: AgentFailure.self) { try settings.keyToUse(for: .codex) }
        try store.save(Self.key, for: .codex)
        #expect(try settings.keyToUse(for: .codex) == Self.key)
        #expect(try settings.keyToUse(for: .claude) == nil, "each agent has its own")
        settings.choose(.signIn, for: .codex)
        #expect(try settings.keyToUse(for: .codex) == nil)
        #expect(!defaults.dictionaryRepresentation().values.contains { "\($0)".contains(Self.text) })
    }

    @Test func aKeyDoesNotShowItself() {
        var dumped = ""
        dump(Self.key, to: &dumped)
        for shown in ["\(Self.key)", String(reflecting: Self.key), String(describing: [Self.key as Any]), dumped] {
            #expect(!shown.contains("0123456789"))
        }
        #expect(APIKey("  \(Self.text)\n") == Self.key)
        for wrong in ["", "short", "sk-with a space in the middle", "sk-\"quoted\"-0123456789", "sk-0123456789\n0123456789"] { #expect(APIKey(wrong) == nil) }
    }
}
