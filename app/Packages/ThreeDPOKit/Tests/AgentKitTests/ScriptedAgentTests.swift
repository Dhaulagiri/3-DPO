import Core
import Foundation
import Synchronization
import TestSupport
import Testing

/// The scripted agent on the recorded sessions: what everything above the adapters is tested with.
@Suite(.timeLimit(.minutes(1))) struct ScriptedAgentTests {
    static let fixtures = [
        "block-claude", "block-claude-resumed", "block-claude-permissions", "block-claude-cancel",
        "block-codex", "block-codex-resumed", "block-codex-permissions", "block-codex-cancel",
    ]

    /// A tool handler that remembers what it was asked. A tool named in `waitsIn` does not
    /// return until its call is cancelled, like a slice that is still running.
    final class Tools: AgentToolHandler {
        struct Seen: Sendable {
            var calls: [String] = []
            var cancelled: [String] = []
            /// Whether the part's file was in the working folder when each call arrived.
            var foundPart: [Bool] = []
        }

        let seen = Mutex(Seen())
        let waitsIn: Set<String>
        let part: URL?

        init(waitsIn: Set<String> = [], part: URL? = nil) {
            self.waitsIn = waitsIn
            self.part = part
        }

        func call(tool: String, arguments: JSONValue) async -> ToolResult {
            let found = part.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
            seen.withLock {
                $0.calls.append(tool)
                $0.foundPart.append(found)
            }
            guard waitsIn.contains(tool) else { return ToolResult(text: "\(tool) ran") }
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(2)) }
            seen.withLock { $0.cancelled.append(tool) }
            return ToolResult(isError: true, text: "stopped")
        }
    }

    /// A scripted agent in a working folder of its own, with its events gathered as they come.
    final class Playing: Sendable {
        let agent: ScriptedAgent
        let folder: URL
        let tools: Tools
        private final class Gathered: Sendable {
            let events = Mutex<[AgentEvent]>([])
        }

        private let gathered = Gathered()
        private let gathering: Task<Void, Never>

        init(_ fixture: String, answersItself: Bool = false, pace: Duration = .zero, waitsIn: Set<String> = []) throws {
            let script = try Fixtures.scriptedSession(fixture)
            let folder = try Fixtures.temporaryFolder("scripted")
            let tools = Tools(waitsIn: waitsIn, part: folder.appending(path: "designs/\(script.manifest.design)/part.py"))
            let agent = ScriptedAgent(
                script, launch: AgentLaunch(kind: script.manifest.agent, workingFolder: folder, tools: tools),
                answersItself: answersItself, pace: pace)
            (self.agent, self.folder, self.tools) = (agent, folder, tools)
            let gathered = gathered
            gathering = Task {
                for await event in agent.events { gathered.events.withLock { $0.append(event) } }
            }
        }

        deinit {
            gathering.cancel()
            try? FileManager.default.removeItem(at: folder)
        }

        var events: [AgentEvent] { gathered.events.withLock { $0 } }

        /// Waits until the events so far satisfy `condition`. False if they never do.
        func wait(until condition: ([AgentEvent]) -> Bool) async -> Bool {
            for _ in 0..<2500 {
                if condition(events) { return true }
                try? await Task.sleep(for: .milliseconds(2))
            }
            return false
        }

        /// Waits for the turn that is playing to end, and gives its events.
        func turn(from start: Int) async -> [AgentEvent] {
            _ = await wait { events in
                events.dropFirst(start).contains { if case .turnFinished = $0 { true } else { false } }
            }
            // the end of a turn is its last event; let the player settle before the next prompt
            for _ in 0..<2500 where await agent.isBusy { try? await Task.sleep(for: .milliseconds(2)) }
            return Array(events.dropFirst(start))
        }

        /// Whether the stream has ended.
        func ended() async -> Bool {
            await gathering.value
            return true
        }
    }

    static func isToolStart(_ event: AgentEvent) -> Bool { if case .toolStarted = event { true } else { false } }
    static func isRequest(_ event: AgentEvent) -> Bool { if case .permission = event { true } else { false } }

    /// The events of a turn, as its script has them.
    static func recorded(_ fixture: String, turn: Int) throws -> [AgentEvent] {
        try Fixtures.scriptedSession(fixture).turns[turn - 1].steps.compactMap { if case .event(let event) = $0 { event } else { nil } }
    }

    // MARK: playing

    @Test(arguments: fixtures) func everyFixturePlaysToTheEndByItself(fixture: String) async throws {
        let playing = try Playing(fixture, answersItself: true, waitsIn: ["3dpo_slice"])
        let script = playing.agent.script
        try await playing.agent.start()
        var seen = 0
        for (number, turn) in script.turns.enumerated() {
            try await playing.agent.send(turn.prompt)
            let events = await playing.turn(from: seen)
            #expect(events == (try Self.recorded(fixture, turn: number + 1)), "turn \(number + 1)")
            seen += events.count
        }
        #expect(await playing.agent.turnsPlayed == script.turns.count)
        // every tool call in the script reached the handler, in order
        let called = script.turns.flatMap(\.steps).compactMap { if case .tool(let call) = $0 { call.name } else { nil } }
        #expect(playing.tools.seen.withLock { $0.calls } == called)
        await #expect(throws: AgentFailure(message: "The scripted session has \(script.turns.count) turns and was sent another prompt.")) {
            try await playing.agent.send("one more")
        }
    }

    @Test func aTurnWritesTheAgentsFilesBeforeItCallsTheTool() async throws {
        let playing = try Playing("block-claude")
        try await playing.agent.start()
        try await playing.agent.send("Make a block.")
        _ = await playing.turn(from: 0)
        let script = playing.agent.script
        let written = try String(contentsOf: playing.folder.appending(path: "designs/block/part.py"), encoding: .utf8)
        #expect(written == (try String(contentsOf: script.folder.appending(path: "files/turn-01-part.py"), encoding: .utf8)))
        let seen = playing.tools.seen.withLock { $0 }
        #expect(seen.calls == ["3dpo_build"])
        #expect(seen.foundPart == [true], "the build was asked for before the part was written")
        #expect(await playing.agent.notes == [.prompt("Make a block."), .tool("3dpo_build", ToolResult(text: "3dpo_build ran"))])
        // the second turn writes the file again
        try await playing.agent.send("Make the hole 8 mm.")
        _ = await playing.turn(from: playing.events.count)
        let again = try String(contentsOf: playing.folder.appending(path: "designs/block/part.py"), encoding: .utf8)
        #expect(again == (try String(contentsOf: script.folder.appending(path: "files/turn-02-part.py"), encoding: .utf8)))
        #expect(again != written)
    }

    // MARK: permission

    @Test(arguments: ["block-claude-permissions", "block-codex-permissions"]) func aRequestWaitsForItsAnswer(fixture: String) async throws {
        let playing = try Playing(fixture)
        try await playing.agent.start()
        try await playing.agent.send("Run it.")
        #expect(await playing.wait { $0.contains(where: Self.isRequest) })
        let asked = playing.events.count
        guard case .permission(let request) = playing.events.last else {
            Issue.record("the request is not the last event while it waits")
            return
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(playing.events.count == asked, "it carried on without an answer")
        #expect(await playing.agent.isBusy)

        // an answer to some other request changes nothing
        await playing.agent.answer("not-\(request.id)", with: .allow)
        try await Task.sleep(for: .milliseconds(20))
        #expect(playing.events.count == asked)

        // allowed when recorded; a different answer is noted, and the recording plays on as it went
        await playing.agent.answer(request.id, with: .deny)
        #expect(await playing.turn(from: 0) == (try Self.recorded(fixture, turn: 1)))
        #expect(await playing.agent.notes.contains(.answer(id: request.id, .deny, recorded: .allow)))
    }

    // MARK: cancel

    /// The recording was stopped while the slice ran: the call is started and left running, the
    /// turn waits to be cancelled, and the cancel stops the call.
    @Test(arguments: ["block-claude-cancel", "block-codex-cancel"]) func aRecordedCancelWaitsForTheCancel(fixture: String) async throws {
        let playing = try Playing(fixture, waitsIn: ["3dpo_slice"])
        try await playing.agent.start()
        try await playing.agent.send("Slice it.")
        let expected = try Self.recorded(fixture, turn: 1)
        let before = try #require(expected.lastIndex(where: Self.isToolStart)) + 1
        #expect(await playing.wait { $0.count == before })
        try await Task.sleep(for: .milliseconds(50))
        #expect(playing.events.count == before, "it carried on without being cancelled")
        #expect(playing.tools.seen.withLock { $0.calls.last } == "3dpo_slice")
        #expect(playing.tools.seen.withLock { $0.cancelled } == [])

        await playing.agent.cancel()
        #expect(await playing.turn(from: 0) == expected)
        #expect(expected.last.flatMap(Self.status) == .cancelled)
        for _ in 0..<500 where playing.tools.seen.withLock({ $0.cancelled.isEmpty }) { try await Task.sleep(for: .milliseconds(2)) }
        #expect(playing.tools.seen.withLock { $0.cancelled } == ["3dpo_slice"])

        // the turn straight after a cancel is an ordinary one
        let seen = playing.events.count
        try await playing.agent.send("And now?")
        if fixture == "block-claude-cancel" {
            #expect(await playing.turn(from: seen) == (try Self.recorded(fixture, turn: 2)))
        } else {
            // Codex's next recorded turn is the one stopped while a request waits
            #expect(await playing.wait { $0.dropFirst(seen).contains(where: Self.isRequest) })
            await playing.agent.cancel()
            let events = await playing.turn(from: seen)
            #expect(events == (try Self.recorded(fixture, turn: 2)))
            #expect(Array(events.suffix(3).map(Self.kind)) == ["permissionWithdrawn", "toolFinished", "turnFinished"])
        }
    }

    static func status(_ event: AgentEvent) -> TurnStatus? {
        if case .turnFinished(let result) = event { result.status } else { nil }
    }

    static func kind(_ event: AgentEvent) -> String {
        switch event {
        case .sessionStarted: "sessionStarted"
        case .textDelta: "textDelta"
        case .message: "message"
        case .thinking: "thinking"
        case .toolStarted: "toolStarted"
        case .toolFinished: "toolFinished"
        case .permission: "permission"
        case .permissionWithdrawn: "permissionWithdrawn"
        case .turnFinished: "turnFinished"
        case .modelSwitched: "modelSwitched"
        case .error: "error"
        }
    }

    /// A cancel sent before the script has reached the point where the recording was cancelled.
    @Test func aCancelThatComesEarlyIsKeptForItsPlace() async throws {
        let playing = try Playing("block-claude-cancel", pace: .milliseconds(2), waitsIn: ["3dpo_slice"])
        try await playing.agent.start()
        try await playing.agent.send("Slice it.")
        await playing.agent.cancel()
        #expect(await playing.turn(from: 0) == (try Self.recorded("block-claude-cancel", turn: 1)))
    }

    /// A turn that ran to its end when recorded, cancelled on playback: it stops where it is,
    /// with nothing left open, and the next prompt plays the next turn.
    @Test func aCancelTheRecordingDidNotHaveStopsTheTurnThere() async throws {
        let playing = try Playing("block-claude", pace: .milliseconds(3))
        try await playing.agent.start()
        try await playing.agent.send("Make a block.")
        #expect(await playing.wait { $0.contains(where: Self.isToolStart) })
        await playing.agent.cancel()
        let events = await playing.turn(from: 0)
        let whole = try Self.recorded("block-claude", turn: 1)
        #expect(events.count < whole.count)
        #expect(events.last == .turnFinished(TurnResult(status: .cancelled)))
        let started = events.compactMap { if case .toolStarted(let id, _, _) = $0 { id } else { nil } }
        let finished = events.compactMap { if case .toolFinished(let id, _, _) = $0 { id } else { nil } }
        #expect(Set(started) == Set(finished))
        // up to the cancel it is the recording
        #expect(Array(events.prefix { !Self.stoppedOrEnded($0) }) == Array(whole.prefix(events.prefix { !Self.stoppedOrEnded($0) }.count)))

        let seen = playing.events.count
        try await playing.agent.send("Make the hole 8 mm.")
        #expect(await playing.turn(from: seen) == (try Self.recorded("block-claude", turn: 2)))
    }

    static func stoppedOrEnded(_ event: AgentEvent) -> Bool {
        switch event {
        case .toolFinished(_, false, "Stopped."), .turnFinished: true
        default: false
        }
    }

    @Test func aCancelWhileARequestWaitsWithdrawsIt() async throws {
        let playing = try Playing("block-claude-permissions")
        try await playing.agent.start()
        try await playing.agent.send("Run it.")
        #expect(await playing.wait { $0.contains(where: Self.isRequest) })
        guard case .permission(let request) = playing.events.last else { return }
        await playing.agent.cancel()
        let events = await playing.turn(from: 0)
        #expect(Array(events.suffix(3).map(Self.kind)) == ["toolFinished", "permissionWithdrawn", "turnFinished"])
        #expect(events.contains(.permissionWithdrawn(id: request.id)))
        #expect(events.last == .turnFinished(TurnResult(status: .cancelled)))
        // an answer that comes too late does nothing
        await playing.agent.answer(request.id, with: .allow)
        #expect(await !playing.agent.isBusy)
    }

    // MARK: the order of things

    @Test func aPromptNeedsAStartedSessionAndAFinishedTurn() async throws {
        let playing = try Playing("block-claude-permissions")
        let agent = playing.agent
        await #expect(throws: AgentFailure(message: "The scripted agent has not started yet.")) { try await agent.send("too early") }
        try await agent.start()
        await #expect(throws: AgentFailure(message: "The scripted agent has already been started.")) { try await agent.start() }
        // nothing is running, so there is nothing to stop or to answer
        await agent.cancel()
        await agent.answer("nothing", with: .allow)
        try await agent.send("Run it.")
        await #expect(throws: AgentFailure(message: "The scripted agent is still working on the last prompt.")) { try await agent.send("and another") }

        // closing in the middle of a turn ends the events there
        #expect(await playing.wait { $0.contains(where: Self.isRequest) })
        let before = playing.events.count
        await agent.close()
        #expect(await playing.ended())
        #expect(playing.events.count == before)
        await #expect(throws: AgentFailure(message: "The scripted agent is no longer running.", sessionEnded: true)) { try await agent.send("too late") }
        await agent.close()
    }

    @Test func withoutAToolHandlerTheEventsStillPlay() async throws {
        let script = try Fixtures.scriptedSession("block-codex")
        let folder = try Fixtures.temporaryFolder("scripted")
        defer { try? FileManager.default.removeItem(at: folder) }
        let agent = ScriptedAgent(script, launch: AgentLaunch(kind: .codex, workingFolder: folder), answersItself: true)
        try await agent.start()
        try await agent.send("Make a block.")
        var events: [AgentEvent] = []
        for await event in agent.events {
            events.append(event)
            if case .turnFinished = event { break }
        }
        #expect(events == (try Self.recorded("block-codex", turn: 1)))
        #expect(await agent.notes.contains(.tool("3dpo_build", nil)))
    }

    // MARK: the launcher

    @Test func theLauncherGivesEachSessionTheNextScriptForItsAgent() throws {
        let launcher = try ScriptedAgentLauncher(fixtures: "block-claude", "block-codex", "block-claude-resumed")
        let folder = FileManager.default.temporaryDirectory
        let codex = try #require(try launcher.makeSession(AgentLaunch(kind: .codex, workingFolder: folder)) as? ScriptedAgent)
        #expect(codex.script.folder.lastPathComponent == "block-codex")
        let first = try #require(try launcher.makeSession(AgentLaunch(kind: .claude, workingFolder: folder)) as? ScriptedAgent)
        #expect(first.script.folder.lastPathComponent == "block-claude")
        // the app restarts and picks the session up again
        let again = try #require(try launcher.makeSession(AgentLaunch(kind: .claude, workingFolder: folder, resumeSessionID: "ae71a996")) as? ScriptedAgent)
        #expect(again.script.folder.lastPathComponent == "block-claude-resumed")
        #expect(again.launch.resumeSessionID == "ae71a996")

        #expect(launcher.launches.map(\.kind) == [.codex, .claude, .claude])
        #expect(launcher.launches.map(\.resumeSessionID) == [nil, nil, "ae71a996"])
        #expect(launcher.sessions.count == 3)
        #expect(throws: AgentFailure(message: "No scripted session is left for Claude.", sessionEnded: true)) {
            _ = try launcher.makeSession(AgentLaunch(kind: .claude, workingFolder: folder))
        }
    }
}
