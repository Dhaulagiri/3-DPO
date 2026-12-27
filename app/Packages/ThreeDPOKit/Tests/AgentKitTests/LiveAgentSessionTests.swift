@testable import AgentKit
import Core
import Foundation
import Synchronization
import TestSupport
import Testing

/// Whole sessions through `LiveAgentLauncher`: a real child process, real pipes, and a stand-in
/// program in the agent's place that replays the recordings. No agent runs.
@Suite(.timeLimit(.minutes(2))) struct LiveAgentSessionTests {
    /// The tool server as the recording had it, where the app has its relay.
    static let tools = CodexWireTests.recordedTools

    /// A launcher whose agents are the stand-in, with an environment as an app started from
    /// inside an agent's terminal would have it.
    static func launcher(_ standIn: StandInAgent, signedIn: Bool = true) throws -> LiveAgentLauncher {
        var environment = ProcessInfo.processInfo.environment.filter { name, _ in
            !AgentEnvironment.prefixesLeftOut.contains { name.hasPrefix($0) }
        }
        let ours = standIn.folder.appending(path: "our-codex")
        environment.merge([
            "CLAUDECODE": "1", "CLAUDE_CODE_ENTRYPOINT": "cli", "ANTHROPIC_API_KEY": "not-a-key",
            "OPENAI_API_KEY": "not-a-key", "CODEX_HOME": "/their-codex", "THREEDPO_KEPT": "yes",
        ]) { _, new in new }
        try FileManager.default.createDirectory(at: ours, withIntermediateDirectories: true)
        if signedIn { try Data("stand-in for a login".utf8).write(to: ours.appending(path: "auth.json")) }
        var configuration = LiveAgentLauncher.Configuration(claude: standIn.program, codex: standIn.program, environment: environment)
        configuration.codexHome = ours
        configuration.codexKeyHome = standIn.folder.appending(path: "our-codex-with-key")
        // The stand-in answers as Codex did when the sessions were recorded, which was before the
        // app set limits of its own. `AgentPolicyTests` has what Codex answers with them.
        configuration.codexLimits = nil
        return LiveAgentLauncher(configuration)
    }

    static func launch(_ standIn: StandInAgent, resuming session: String? = nil) -> AgentLaunch {
        AgentLaunch(kind: standIn.agent, workingFolder: standIn.work, resumeSessionID: session, toolRelay: tools)
    }

    /// Runs the stand-in's cases through a session from the launcher, closes it, and checks that
    /// what went each way is what the wire alone makes of the same recording.
    static func run(_ standIn: StandInAgent, resuming: String? = nil) async throws -> LiveReplay.Outcome {
        let launcher = try launcher(standIn)
        let session = try launcher.makeSession(launch(standIn, resuming: resuming))
        var events = session.events.makeAsyncIterator()
        let outcome: LiveReplay.Outcome
        switch standIn.agent {
        case .claude:
            outcome = try await LiveReplay.drive(session, standIn, reference: ClaudeWire(workingFolder: standIn.work, resume: resuming), events: &events)
        case .codex:
            let wire = CodexWire(.init(
                workingFolder: standIn.work, resumeThreadID: resuming, toolRelay: tools, toolTimeLimit: launcher.configuration.toolTimeLimit, limits: nil))
            outcome = try await LiveReplay.drive(session, standIn, reference: wire, events: &events)
        }
        await session.close()
        #expect(await events.next() == nil, "something came after the session was closed")
        for (name, events) in outcome.events {
            #expect(events == outcome.expected[name]?.events, "\(name)")
        }
        let received = try standIn.received()
        #expect(received == outcome.expectedWritten, "\(Self.difference(received, from: outcome.expectedWritten))")
        #expect(try standIn.wasClosed())
        #expect(try !standIn.isRunning())
        return outcome
    }

    /// Where what the stand-in was sent parts from what was expected, in a few words.
    static func difference(_ received: [JSONValue], from expected: [JSONValue]) -> String {
        func name(_ message: JSONValue?) -> String {
            guard let message else { return "nothing" }
            let what = message["method"]?.stringValue ?? message["type"]?.stringValue ?? (message["result"] != nil ? "an answer" : "an error")
            return message["id"]?.idText.map { "\(what) (id \($0))" } ?? what
        }
        guard let place = (0..<max(received.count, expected.count)).first(where: { index in
            (index < received.count ? received[index] : nil) != (index < expected.count ? expected[index] : nil)
        }) else { return "no difference" }
        let got = (place..<min(place + 3, received.count)).map { name(received[$0]) }
        let wanted = (place..<min(place + 3, expected.count)).map { name(expected[$0]) }
        return "\(received.count) received, \(expected.count) expected; from message \(place + 1) on, received \(got) where \(wanted) was expected"
    }

    // MARK: Claude

    @Test func aClaudeSessionFromStartToClose() async throws {
        let standIn = try StandInAgent(.claude, cases: ClaudeWireTests.beforeRestart)
        let outcome = try await Self.run(standIn)
        #expect(outcome.events["build"] == (try Replay.events(of: "block-claude", turn: 1)))
        #expect(outcome.events["cancel"] == (try Replay.events(of: "block-claude-cancel", turn: 1)))
        #expect(outcome.events["after-cancel"] == (try Replay.events(of: "block-claude-cancel", turn: 2)))
    }

    /// Picked up after a restart, asked for permission, refused, and cancelled while a request
    /// waits. Claude leaves with status 1 when its last turn was cancelled, which is no failure.
    @Test func aClaudeSessionPickedUpAgain() async throws {
        let standIn = try StandInAgent(.claude, cases: ClaudeWireTests.afterRestart, behaviour: .init(exitStatus: 1))
        let outcome = try await Self.run(standIn, resuming: ClaudeWireTests.session)
        #expect(outcome.events["resume"] == (try Replay.events(of: "block-claude-resumed", turn: 1)))
        #expect(outcome.events["permission-refused"] == (try Replay.events(of: "block-claude-permissions", turn: 2)))
        #expect(outcome.events["cancel-permission"] == (try Replay.events(of: "block-claude-cancel", turn: 3)))
        let arguments = try #require(try standIn.started()["arguments"]?.arrayValue).compactMap(\.stringValue)
        #expect(arguments.suffix(2) == ["--resume", ClaudeWireTests.session])
    }

    @Test func claudeIsStartedAsADirectChildWithOnlyTheAppsTools() async throws {
        let standIn = try StandInAgent(.claude, cases: ["start"])
        _ = try await Self.run(standIn)
        let started = try standIn.started()
        // a direct child in a group of its own: the tool server answers only it and its descendants
        #expect(started["parent"]?.intValue == Int(getpid()))
        #expect(started["group"] == started["pid"])
        #expect(started["folder"]?.stringValue == standIn.work.path)

        let arguments = try #require(started["arguments"]?.arrayValue).compactMap(\.stringValue)
        let file = try #require(arguments.firstIndex(of: "--mcp-config").map { URL(filePath: arguments[$0 + 1]) })
        #expect(arguments == ClaudeWire.arguments(
            workingFolder: standIn.work, instructions: nil, mcpConfig: file, toolNames: AgentTools.all.map(AgentTools.qualifiedName), resume: nil, model: nil))
        // the tool servers it was given: the relay and nothing else, in a file that is gone again
        let servers = try JSONValue(data: Data(try #require(started["files"]?["tools"]?.stringValue).utf8))
        #expect(servers == ["mcpServers": ["3dpo": [
            "type": "stdio", "command": .string(Self.tools.executable.path), "args": .array(Self.tools.arguments.map(JSONValue.string)),
        ]]])
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(!FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path))

        let environment = try #require(started["environment"]?.objectValue)
        #expect(environment.keys.filter { $0.hasPrefix("CLAUDE") || $0.hasPrefix("ANTHROPIC") || $0.hasPrefix("OPENAI") || $0.hasPrefix("CODEX") }.isEmpty)
        #expect(environment["THREEDPO_KEPT"] == "yes")
        #expect(environment["HOME"] != nil)
        #expect(environment["MCP_TOOL_TIMEOUT"] == "1200000")
        #expect(environment["PATH"]?.stringValue?.split(separator: ":").contains(Substring(standIn.folder.path)) == true)
    }

    /// What Claude wrote in one session must not decide what it may do in the next.
    @Test func claudeFindsNoSettingsOfItsOwnMakingWhenItStarts() async throws {
        let standIn = try StandInAgent(.claude, cases: ["start"])
        let settings = standIn.work.appending(path: ".claude/settings.json")
        try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"permissions":{"allow":["Bash"]}}"#.utf8).write(to: settings)
        let instructions = standIn.work.appending(path: "CLAUDE.md")
        try Data("Design parts.".utf8).write(to: instructions)
        _ = try await Self.run(standIn)
        #expect(!FileManager.default.fileExists(atPath: settings.deletingLastPathComponent().path))

        let arguments = try #require(try standIn.started()["arguments"]?.arrayValue).compactMap(\.stringValue)
        func value(of flag: String) -> String? { arguments.firstIndex(of: flag).map { arguments[$0 + 1] } }
        #expect(value(of: "--setting-sources") == "")
        // which also keeps Claude from finding its instructions by itself
        #expect(value(of: "--append-system-prompt-file") == instructions.path)
    }

    /// The tool server answers only the process it is told of here.
    @Test(arguments: [AgentKind.claude, .codex]) func whoeverStartsAnAgentIsToldItsProcess(agent: AgentKind) async throws {
        let standIn = try StandInAgent(agent, cases: ["start"])
        let told = Mutex<[Int32]>([])
        var launch = Self.launch(standIn)
        launch.agentStarted = { pid in told.withLock { $0.append(pid) } }
        let session = try Self.launcher(standIn).makeSession(launch)
        try await session.start()
        #expect(told.withLock { $0.map(Int.init) } == [try standIn.started()["pid"]?.intValue])
        await session.close()
    }

    @Test func theDenyListKeepsClaudeFromPrintingGitAndTheWeb() {
        let arguments = ClaudeWire.arguments(
            workingFolder: URL(filePath: "/nowhere/work"), instructions: nil, mcpConfig: nil, toolNames: [], resume: nil, model: "some-model")
        let denied = arguments.drop { $0 != "--disallowedTools" }.dropFirst().prefix { !$0.hasPrefix("--") }
        #expect(Array(denied) == [
            "Bash(git *)", "Bash(*3dpo send*)", "Bash(open *)", "Bash(*bambu-connect*)", "WebFetch", "WebSearch",
            "Bash", "Monitor",
            "Edit(//nowhere/work/.claude/**)",
        ])
        let allowed = arguments.drop { $0 != "--allowedTools" }.dropFirst().prefix { !$0.hasPrefix("--") }
        #expect(!allowed.contains("Edit") && !allowed.contains("Write"), "a file outside the working folder is asked about")
        #expect(arguments.contains("--strict-mcp-config"))
        #expect(arguments.suffix(2) == ["--model", "some-model"])
    }

    // MARK: Codex

    @Test func aCodexSessionFromStartToClose() async throws {
        let standIn = try StandInAgent(.codex, cases: CodexWireTests.beforeRestart)
        let outcome = try await Self.run(standIn)
        let first = (outcome.events["start"] ?? []) + (outcome.events["build"] ?? [])
        #expect(first == (try Replay.events(of: "block-codex", turn: 1)))
        #expect(outcome.events["permission-refused"] == (try Replay.events(of: "block-codex-permissions", turn: 2)))
        #expect(outcome.events["cancel"] == (try Replay.events(of: "block-codex-cancel", turn: 1)))
        #expect(outcome.events["cancel-permission"] == (try Replay.events(of: "block-codex-cancel", turn: 2)))
        #expect(outcome.events["follow-up"] == (try Replay.events(of: "block-codex", turn: 2)))
    }

    @Test func aCodexSessionPickedUpAgain() async throws {
        let standIn = try StandInAgent(.codex, cases: CodexWireTests.afterRestart)
        let outcome = try await Self.run(standIn, resuming: CodexWireTests.thread)
        let first = (outcome.events["resume-start"] ?? []) + (outcome.events["resume"] ?? [])
        #expect(first == (try Replay.events(of: "block-codex-resumed", turn: 1)))
        let resume = try #require(try standIn.received().first { $0["method"] == "thread/resume" })
        #expect(resume["params"]?["threadId"]?.stringValue == CodexWireTests.thread)
        #expect(resume["params"]?["excludeTurns"] == true)
    }

    @Test func codexIsStartedInItsOwnHomeWithTheSignInMadeForIt() async throws {
        let standIn = try StandInAgent(.codex, cases: ["start"])
        _ = try await Self.run(standIn)
        let started = try standIn.started()
        #expect(started["arguments"] == ["app-server"])
        #expect(started["parent"]?.intValue == Int(getpid()))
        #expect(started["group"] == started["pid"])
        #expect(started["folder"]?.stringValue == standIn.work.path)

        let environment = try #require(started["environment"]?.objectValue)
        let ours = standIn.folder.appending(path: "our-codex")
        #expect(environment["CODEX_HOME"]?.stringValue == ours.path)
        #expect(environment.keys.filter { $0.hasPrefix("CLAUDE") || $0.hasPrefix("ANTHROPIC") || $0.hasPrefix("OPENAI") }.isEmpty)
        #expect(environment.keys.filter { $0.hasPrefix("CODEX") } == ["CODEX_HOME"])
        // what it found there when it started
        #expect(started["files"]?["login"] == "a file")
        #expect(started["files"]?["settings"]?.stringValue == CodexHome.settings(for: .signIn, program: standIn.program))
        // a folder of its own for temporary files, there before it starts and gone when it has ended
        let temporary = try #require(environment["TMPDIR"]?.stringValue)
        #expect(temporary.hasPrefix(FileManager.default.temporaryDirectory.appending(path: "3dpo-codex-").path) && temporary.hasSuffix("/"))
        #expect(environment["TMPPREFIX"]?.stringValue == temporary + "zsh")
        #expect(!FileManager.default.fileExists(atPath: temporary))
        // and the limit on a tool call went with the tool server
        let thread = try #require(try standIn.received().first { $0["method"] == "thread/start" })
        #expect(thread["params"]?["config"]?["mcp_servers"]?["3dpo"]?["tool_timeout_sec"] == 1200)
        #expect(thread["params"]?["cwd"]?.stringValue == standIn.work.path)
    }

    @Test func withoutACodexLoginNothingIsStarted() async throws {
        let standIn = try StandInAgent(.codex, cases: ["start"])
        let session = try Self.launcher(standIn, signedIn: false).makeSession(Self.launch(standIn))
        await #expect(throws: AgentFailure(message: "Codex is not signed in for 3-DPO. Open Settings and choose Agents to see how to sign in, then try again.", sessionEnded: true)) {
            try await session.start()
        }
        #expect(try standIn.notes().isEmpty)
        await session.close()
    }

    // MARK: recording a session

    /// Asked for by a variable, a session writes down everything that passes either way.
    @Test func aSessionIsRecordedWhenTheEnvironmentAsks() async throws {
        let standIn = try StandInAgent(.codex, cases: ["start", "shell-in-sandbox"])
        let folder = standIn.folder.appending(path: "recordings")
        var launcher = try Self.launcher(standIn)
        launcher.configuration.environment[TrafficLog.variable] = folder.path
        let session = try launcher.makeSession(Self.launch(standIn))
        var events = session.events.makeAsyncIterator()
        let wire = CodexWire(.init(workingFolder: standIn.work, toolRelay: Self.tools, toolTimeLimit: launcher.configuration.toolTimeLimit, limits: nil))
        _ = try await LiveReplay.drive(session, standIn, reference: wire, events: &events)
        await session.close()
        while await events.next() != nil {}

        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(files.count == 1)
        let name = try #require(files.first)
        #expect(name.hasPrefix("codex-") && name.hasSuffix("-\(getpid()).jsonl"))
        let file = folder.appending(path: name)
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        // the last line is written when the process has gone, a moment after the close
        var entries: [JSONValue] = []
        for _ in 0..<500 {
            entries = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map { try JSONValue(data: Data($0.utf8)) }
            if entries.last?["line"]?["ended"] != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        // how it was started, without the values of its variables
        let start = try #require(entries.first)
        #expect(start["from"] == "capture")
        #expect(start["line"]?["agent"] == "codex")
        #expect(start["line"]?["arguments"] == ["app-server"])
        #expect(start["line"]?["workingFolder"]?.stringValue == standIn.work.path)
        #expect(start["line"]?["environment"]?.arrayValue?.contains("CODEX_HOME") == true)
        #expect(entries.last?["line"]?["ended"]?["status"] == 0)

        // every line each way, as it was sent and in order
        let fromAgent = entries.filter { $0["from"] == "agent" }.compactMap { $0["line"] }
        #expect(fromAgent == (try standIn.cases.flatMap(\.lines).map { try JSONValue(data: $0) }))
        let fromApp = entries.filter { $0["from"] == "app" }.compactMap { $0["line"] }
        #expect(fromApp == (try standIn.received()))
        #expect(fromApp.count == 4)
        let times = entries.compactMap { $0["t"]?.doubleValue }
        #expect(times.count == entries.count && times == times.sorted())
    }

    @Test func nothingIsRecordedUnlessAskedOrInsideARepository() async throws {
        let standIn = try StandInAgent(.codex, cases: ["start"])
        // not asked
        _ = try await Self.run(standIn)
        #expect(try FileManager.default.contentsOfDirectory(atPath: standIn.folder.path).allSatisfy { !$0.hasSuffix(".jsonl") || $0 == "notes.jsonl" })

        // asked, but the folder is inside a checkout: a recording holds what must not be committed
        let checkout = standIn.folder.appending(path: "checkout")
        try FileManager.default.createDirectory(at: checkout.appending(path: ".git"), withIntermediateDirectories: true)
        let inside = checkout.appending(path: "some/where")
        #expect(TrafficLog.isInsideARepository(inside))
        #expect(TrafficLog(
            environment: [TrafficLog.variable: inside.path], agent: "codex", program: standIn.program, arguments: [],
            workingFolder: standIn.work, childEnvironment: [:]) == nil)
        #expect(!FileManager.default.fileExists(atPath: inside.path))
        // this file is in the repository, so its own folder is refused too
        #expect(TrafficLog.isInsideARepository(URL(filePath: #filePath).deletingLastPathComponent()))
        #expect(!TrafficLog.isInsideARepository(standIn.folder))
    }

    // MARK: when things go wrong

    @Test(arguments: [AgentKind.claude, .codex]) func anAgentThatIsNotInstalledIsSaidSo(agent: AgentKind) throws {
        let launcher = LiveAgentLauncher(.init(claude: nil, codex: nil))
        let launch = AgentLaunch(kind: agent, workingFolder: FileManager.default.temporaryDirectory)
        let name = agent == .claude ? "Claude Code" : "Codex"
        #expect(throws: AgentFailure(message: "\(name) is not installed on this Mac.", sessionEnded: true)) {
            _ = try launcher.makeSession(launch)
        }
    }

    @Test func aProgramThatCannotBeRunFailsTheStart() async throws {
        let standIn = try StandInAgent(.claude, cases: ["start"])
        var launcher = try Self.launcher(standIn)
        launcher.configuration.claude = standIn.folder.appending(path: "not-there")
        let session = try launcher.makeSession(Self.launch(standIn))
        do {
            try await session.start()
            Issue.record("it started")
        } catch let failure as AgentFailure {
            #expect(failure.sessionEnded)
            #expect(failure.message.hasPrefix("Claude could not be started: "))
        }
        var events = session.events.makeAsyncIterator()
        #expect(await events.next() == nil)
    }

    @Test func aProgramThatLeavesAtOnceFailsTheStartWithItsLastWords() async throws {
        let standIn = try StandInAgent(.claude, cases: ["start"], behaviour: .init(dies: ("start", 0, "error: not logged in, in \(NSHomeDirectory())/.claude", 1)))
        let session = try Self.launcher(standIn).makeSession(Self.launch(standIn))
        await #expect(throws: AgentFailure(message: "Claude stopped unexpectedly: error: not logged in, in ~/.claude", sessionEnded: true)) {
            try await session.start()
        }
        // what `start` throws is not said a second time as an event
        var events = session.events.makeAsyncIterator()
        #expect(await events.next() == nil)
        await #expect(throws: AgentFailure(message: "Claude is no longer running.", sessionEnded: true)) { try await session.send("hello") }
    }

    @Test func anAgentThatNeverAnswersFailsTheStartInTime() async throws {
        let standIn = try StandInAgent(.codex, cases: ["start"], behaviour: .init(hangs: true))
        var launcher = try Self.launcher(standIn)
        launcher.configuration.startTimeLimit = .milliseconds(1500)
        let session = try launcher.makeSession(Self.launch(standIn))
        await #expect(throws: AgentFailure(message: "Codex did not start within 1 seconds.", sessionEnded: true)) { try await session.start() }
        #expect(try await Self.gone(standIn))
    }

    /// The process dies in the middle of a turn: the turn ends as failed, with whatever was open
    /// closed, and the session says it is over.
    @Test func anAgentThatDiesInATurnEndsTheTurnAndTheSession() async throws {
        let standIn = try StandInAgent(.codex, cases: ["start", "build"], behaviour: .init(dies: ("build", 60, "thread 'main' panicked", 101)))
        let session = try Self.launcher(standIn).makeSession(Self.launch(standIn))
        try await session.start()
        try await session.send("Make a block.")
        var arrived: [AgentEvent] = []
        for await event in session.events { arrived.append(event) }
        let outline = Replay.outline(arrived)
        #expect(outline.first == "session")
        #expect(outline.suffix(2) == ["error Codex stopped unexpectedly: thread 'main' panicked", "end failed"]
            || outline.suffix(3).first == "error Codex stopped unexpectedly: thread 'main' panicked")
        #expect(outline.last == "end failed")
        #expect(arrived.contains(.error(AgentFailure(message: "Codex stopped unexpectedly: thread 'main' panicked", sessionEnded: true))))
        // every tool that started was finished, one way or the other
        let started = arrived.compactMap { if case .toolStarted(let id, _, _) = $0 { id } else { nil } }
        let finished = arrived.compactMap { if case .toolFinished(let id, _, _) = $0 { id } else { nil } }
        #expect(Set(started) == Set(finished))
        await #expect(throws: AgentFailure(message: "Codex is no longer running.", sessionEnded: true)) { try await session.send("again") }
        await session.close()
    }

    // MARK: the order of things

    @Test func aPromptNeedsAStartedSessionAndAFinishedTurn() async throws {
        let standIn = try StandInAgent(.claude, cases: ["start", "build"])
        let session = try Self.launcher(standIn).makeSession(Self.launch(standIn))
        await #expect(throws: AgentFailure(message: "Claude has not started yet.")) { try await session.send("too early") }
        try await session.start()
        await #expect(throws: AgentFailure(message: "Claude has already been started.")) { try await session.start() }
        try await session.send("Make a block.")
        await #expect(throws: AgentFailure(message: "Claude is still working on the last prompt.")) { try await session.send("and another") }
        await session.close()
        await #expect(throws: AgentFailure(message: "Claude is no longer running.", sessionEnded: true)) { try await session.send("too late") }
        // closing twice, and answering or cancelling afterwards, do nothing
        await session.close()
        await session.cancel()
        await session.answer("nothing", with: .allow)
    }

    /// An idle agent that does not leave when its input ends is stopped after a short wait.
    @Test func anIdleAgentThatWillNotLeaveIsStopped() async throws {
        let standIn = try StandInAgent(.claude, cases: ["start", "build"], behaviour: .init(staysWhenClosed: true))
        let session = try Self.launcher(standIn).makeSession(Self.launch(standIn))
        try await session.start()
        await session.close()
        #expect(try standIn.wasClosed())
        #expect(try !standIn.isRunning())
    }

    /// A session nobody closed takes its agent with it.
    @Test func aSessionThatIsDroppedTakesItsAgentWithIt() async throws {
        let standIn = try StandInAgent(.claude, cases: ["start", "build"], behaviour: .init(staysWhenClosed: true))
        do {
            let session = try Self.launcher(standIn).makeSession(Self.launch(standIn))
            try await session.start()
            #expect(try standIn.isRunning())
        }
        #expect(try await Self.gone(standIn))
    }

    /// Waits a moment for the stand-in's process to be gone.
    static func gone(_ standIn: StandInAgent) async throws -> Bool {
        for _ in 0..<100 {
            if try !standIn.isRunning() { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    // MARK: the environment

    @Test func theAgentsFolderIsPutOnThePathOnce() {
        let program = URL(filePath: "/opt/agents/bin/claude")
        let child = AgentEnvironment.child(of: ["PATH": "/usr/bin:/bin", "HOME": "/home", "CLAUDECODE": "1"], program: program, adding: ["EXTRA": "1"])
        #expect(child == ["PATH": "/usr/bin:/bin:/opt/agents/bin", "HOME": "/home", "EXTRA": "1"])
        let already = AgentEnvironment.child(of: ["PATH": "/opt/agents/bin:/usr/bin"], program: program, adding: [:])
        #expect(already["PATH"] == "/opt/agents/bin:/usr/bin")
        // an app opened from the Finder may have no path at all
        #expect(AgentEnvironment.child(of: [:], program: program, adding: [:])["PATH"] == "/usr/bin:/bin:/usr/sbin:/sbin:/opt/agents/bin")
    }

    @Test func theTestedVersionsAreOnRecord() throws {
        #expect(LiveAgentLauncher.testedVersions == [.claude: "2.1.352", .codex: "0.180.0"])
        // the same versions the recordings say they were made with
        #expect(try Fixtures.scriptedSession("block-claude").manifest.recordedWith.hasSuffix(" 2.1.352"))
        #expect(try Fixtures.scriptedSession("block-codex").manifest.recordedWith == "codex-cli 0.180.0")
    }
}

/// `scripts/check.sh` runs the suites called `…TimedTests` by themselves once the rest has finished,
/// because what they measure means nothing on a busy Mac.
@Suite(.timeLimit(.minutes(2))) struct LiveAgentSessionTimedTests {
    /// Closing while the agent is busy does not wait for the turn: an agent finishes its turn
    /// before it notices that its input has ended.
    @Test func closingInTheMiddleOfATurnStopsTheAgentAtOnce() async throws {
        let standIn = try StandInAgent(.claude, cases: ["start", "cancel"], behaviour: .init(staysWhenClosed: true))
        let session = try LiveAgentSessionTests.launcher(standIn).makeSession(LiveAgentSessionTests.launch(standIn))
        try await session.start()
        try await session.send("Slice the part.")
        var events = session.events.makeAsyncIterator()
        _ = await events.next()
        let began = ContinuousClock.now
        await session.close()
        #expect(ContinuousClock.now - began < .seconds(1.5))
        #expect(try !standIn.isRunning())
        while await events.next() != nil {}
    }
}
