import Core
import DesignDocument
import Foundation
import Synchronization
import TestSupport
import Testing

@testable import Session

/// A conversation with the agent, played from recordings: what a turn leaves in the document.
@MainActor
@Suite struct TurnTests {
    static let recordedSession = "ae71a996-158c-4e56-bc75-7116596a53b4"

    @Test func aFirstPromptMakesTheFirstIteration() async throws {
        let bench = try Bench("block-claude")
        try await bench.settle()
        #expect(bench.iterations.isEmpty)
        #expect(!bench.state.hasPart)
        #expect(bench.changes == 0, "a new design is not edited until something is asked for")

        try await bench.turn(firstPrompt)

        let first = try #require(bench.iterations.first)
        #expect(bench.iterations.count == 1)
        #expect(first.kind == .agent)
        #expect(first.agent == .claude)
        #expect(first.summary == firstPrompt)
        #expect(bench.package.head == first.id)
        #expect(bench.package.code.contains("HOLE_DIAMETER = 6"))
        #expect(first.metrics?.size == [40, 20, 10])
        #expect(first.metrics?.checks.count == 4)
        #expect(first.parameters["HOLE_DIAMETER"] == .number(6))

        // The window shows the part, its controls and its print figures.
        #expect(bench.state.head == first.id)
        #expect(bench.state.size == [40, 20, 10])
        #expect(bench.state.mesh != nil)
        #expect(bench.state.parameters.map(\.name) == ["LENGTH", "WIDTH", "HEIGHT", "HOLE_DIAMETER", "HOLE_COMPENSATION"])
        let figures = try #require(bench.state.sliceSummary)
        #expect(bench.state.sliceIsCurrent)
        #expect(first.metrics?.slice == figures, "the print figures arrive after the iteration and are added to it")
        #expect(bench.state.activity == Activity(.idle, "Sliced", figures: figures))
        #expect(!bench.state.isTurnRunning)

        // One turn is one undo step, and one build and one slice.
        #expect(bench.undo.canUndo)
        #expect(bench.undo.undoActionName == "Agent Change")
        #expect(await bench.engine.calls.filter { $0 == "full" }.count == 1)
        #expect(await bench.engine.calls.filter { $0 == "slice" }.count == 1)

        // The conversation: the prompt, what the agent did in plain words, what it said, and
        // the marker for the iteration.
        #expect(bench.texts.first == "user: \(firstPrompt)")
        #expect(bench.texts.last?.hasPrefix("assistant: I built the block at 40 × 20 × 10 mm") == true)
        #expect(bench.tools.map(\.done).contains("Built the part and ran the checks"))
        #expect(bench.tools.allSatisfy { $0.state == .ok })
        #expect(bench.package.transcript.contains { $0.kind == .iteration(first.id) })
        #expect(bench.state.transcript == bench.package.transcript)
        #expect(bench.changes > 0)
    }

    @Test func aNewDesignIsNamedFromItsFirstPrompt() async throws {
        let bench = try Bench("block-claude")
        try await bench.turn(firstPrompt)
        try await bench.turn("Make the hole 8 mm.")
        #expect(bench.titles == ["Block"], "only the first prompt names the design")
    }

    @Test func theAgentWorksInAFolderOutsideTheDocument() async throws {
        let bench = try Bench("block-claude")
        try await bench.turn(firstPrompt)

        let launch = try #require(bench.launcher.launches.first)
        #expect(launch.workingFolder == bench.workingFolder)
        #expect(launch.resumeSessionID == nil)
        #expect(launch.tools != nil)
        #expect(bench.codeInWorkingFolder == bench.package.code)
        let files = bench.workingFolder
        #expect(try String(contentsOf: files.appending(component: "AGENTS.md"), encoding: .utf8) == "The user reads sizes in inches.")
        #expect(try String(contentsOf: files.appending(component: "CLAUDE.md"), encoding: .utf8) == "The user reads sizes in inches.")
        #expect(try String(contentsOf: files.appending(component: "COLOR-GUIDE.md"), encoding: .utf8) == "How to lay colour out.")
        #expect(try String(contentsOf: files.appending(component: "PICTURE-GUIDE.md"), encoding: .utf8) == "How to make a picture a part.")
        // The printer's settings are the document's, as they are.
        #expect(try String(contentsOf: files.appending(component: "printer.toml"), encoding: .utf8) == Bench.template.printerSettings)
        #expect(bench.package.printerSettings == Bench.template.printerSettings)

        // The agent got the prompt as typed, and the build tool answered in millimetres.
        let notes = await bench.launcher.sessions[0].notes
        #expect(notes.first == .prompt(firstPrompt))
        let built = notes.compactMap { if case .tool("3dpo_build", let result) = $0 { result } else { nil } }.first
        #expect(built?.isError == false)
        #expect(built?.text.hasPrefix("block: 40 x 20 x 10 mm, 8000 mm3, 12 triangles") == true)
        #expect(built?.text.contains("preview: ./designs/block/out/preview.png") == true)
    }

    @Test func aFollowUpMakesTheNextIteration() async throws {
        let bench = try Bench("block-claude")
        try await bench.turn(firstPrompt)
        try await bench.turn("Make the hole 8 mm.")

        #expect(bench.iterations.count == 2)
        let (first, second) = (bench.iterations[0], bench.iterations[1])
        #expect(second.parent == first.id)
        #expect(second.summary == "Make the hole 8 mm.")
        #expect(bench.package.head == second.id)
        #expect(bench.package.code.contains("HOLE_DIAMETER = 8"))
        #expect(bench.package.code(of: first.id)?.contains("HOLE_DIAMETER = 6") == true)
        #expect(bench.state.parameters.first { $0.name == "HOLE_DIAMETER" }?.value == .number(8))
        #expect(second.metrics?.slice != nil)
        #expect(bench.launcher.launches.count == 1, "the follow-up goes to the same agent session")
    }

    @Test func aTurnThatOnlyAnswersMakesNoIteration() async throws {
        let bench = try Bench("block-claude")
        try await bench.turn(firstPrompt)
        try await bench.turn("Make the hole 8 mm.")
        let (changes, builds) = (bench.changes, await bench.engine.calls.filter { $0 == "full" }.count)

        try await bench.turn("What did I first ask you to make?")

        #expect(bench.iterations.count == 2)
        #expect(bench.undo.undoActionName == "Agent Change")
        #expect(bench.texts.suffix(2) == [
            "user: What did I first ask you to make?",
            "assistant: You first asked for a 40 × 20 × 10 mm block with a 6 mm hole straight down through the middle. Afterwards you changed the hole to 8 mm. In between, you had me run a few shell checks and interrupted a slice attempt.",
        ])
        #expect(await bench.engine.calls.filter { $0 == "full" }.count == builds, "nothing changed, so nothing is built")
        #expect(bench.changes > changes, "the conversation is still saved")
        #expect(bench.state.activity.text == "Sliced")
    }

    @Test func aPlanIsLeftWaitingUntilTheNextPrompt() async throws {
        let script = try Script.session(turns: [
            [Script.started("s"), Script.say("I would make a block."), Script.ended()],
            [Script.write(Script.block()), Script.build, Script.ended()],
        ])
        let bench = try Bench(scripts: [script])
        try await bench.turn("A block", planFirst: true)

        #expect(bench.state.planIsWaiting)
        #expect(bench.session.record.planIsWaiting)
        #expect(bench.iterations.isEmpty)
        let sent = await bench.launcher.sessions[0].notes.first
        guard case .prompt(let text) = sent else { Issue.record("no prompt was sent"); return }
        #expect(text.hasPrefix("A block\n\nPlan first:"))

        try await bench.turn("Go ahead.")
        #expect(!bench.state.planIsWaiting)
        #expect(!bench.session.record.planIsWaiting)
        #expect(bench.iterations.count == 1)
    }

    @Test func changingTheAgentSetsAWaitingPlanAside() async throws {
        let script = try Script.session(turns: [
            [Script.started("s"), Script.say("I would make a block."), Script.ended()],
        ])
        let bench = try Bench(scripts: [script])
        try await bench.turn("A block", planFirst: true)
        let asked = bench.state.agent, other: AgentKind = asked == .claude ? .codex : .claude

        bench.session.selectAgent(asked)
        #expect(bench.state.planIsWaiting, "choosing the same agent changes nothing")

        bench.session.selectAgent(other)
        #expect(!bench.state.planIsWaiting && !bench.session.record.planIsWaiting)
        let note = "\(asked.displayName)’s plan was set aside, because \(other.displayName) has not seen it."
        #expect(bench.notes == [note])

        bench.session.selectAgent(asked)
        #expect(!bench.state.planIsWaiting, "it does not come back")
        #expect(bench.notes == [note], "and there is nothing more to say")
    }

    @Test func codeThatDoesNotBuildIsRecordedAndTheLastGoodPartStays() async throws {
        let script = try Script.session(turns: [
            [Script.started("s"), Script.write(Script.block()), Script.build, Script.ended()],
            [Script.write(Script.block(50, 20, 10, extra: "# \(FakeEngine.buildErrorMarker)")), Script.build, Script.say("It fails."), Script.ended()],
        ])
        let bench = try Bench(scripts: [script])
        try await bench.turn("A block")
        try await bench.turn("Longer")

        #expect(bench.iterations.count == 2, "the document has what the agent left, so that it can be undone")
        #expect(bench.iterations[1].metrics == nil)
        #expect(bench.state.buildError?.contains("does not build") == true)
        #expect(bench.state.size == [40, 20, 10], "the part on screen is the last one that built")
        #expect(bench.state.activity == Activity(.failed, "The part did not build"))
        #expect(!bench.state.sliceIsCurrent)
        let answer = await bench.launcher.sessions[0].notes.compactMap { if case .tool(_, let result) = $0 { result } else { nil } }.last
        #expect(answer?.isError == true)
        #expect(answer?.text.hasPrefix("error: ValueError") == true)

        try await bench.undoOnce()
        #expect(bench.state.buildError == nil)
        #expect(bench.state.size == [40, 20, 10])
    }

    @Test func codeThatIsPutBackAfterAnotherBuildLeavesThePartAsItWas() async throws {
        let script = try Script.session(turns: [
            [Script.started("s"), Script.write(Script.block()), Script.build, Script.ended()],
            [Script.write(Script.block(50)), Script.build, Script.write(Script.block()), Script.ended()],
        ])
        let bench = try Bench(scripts: [script])
        try await bench.turn("A block")
        try await bench.turn("Would 50 build?")

        #expect(bench.iterations.count == 1, "nothing changed in the end")
        #expect(bench.state.size == [40, 20, 10])
        #expect(bench.session.built?.hash == bench.head?.codeHash)
        #expect(bench.state.sliceIsCurrent)
        #expect(bench.state.sliceSummary == bench.head?.metrics?.slice)
        #expect(bench.state.activity.text == "Sliced")
        #expect(bench.state.printFile?.summary.layers == 50)
        #expect(bench.session.sliced?.hash == bench.head?.codeHash)
    }

    @Test func aTrialBeforeThereIsADesignLeavesNoPart() async throws {
        let script = try Script.session(turns: [
            [Script.started("s"), Script.write(Script.block()), Script.build, Script.write(Bench.template.code), Script.ended()],
        ])
        let bench = try Bench(scripts: [script])
        try await bench.turn("Would a block build?")
        #expect(bench.iterations.isEmpty)
        #expect(!bench.state.hasPart)
        #expect(bench.state.activity == .idle)
    }

    @Test func whatTheAgentWroteOverTheExportedPartIsNotKeptOrSliced() async throws {
        let part = "designs/block/out/part.stl", forged = "solid other\nendsolid other\n"
        let script = try Script.session(turns: [
            [Script.started("s"), Script.write(Script.block()), Script.build, Script.write(forged, to: part), Script.ended()],
            [Script.write(forged, to: part), Script.ended()],
        ])
        let bench = try Bench(scripts: [script])
        for prompt in ["A block", "Leave it"] {
            try await bench.turn(prompt)
            #expect(try String(contentsOf: bench.workingFolder.appending(path: part), encoding: .utf8) == "solid fake\nendsolid fake\n")
            let kept = try bench.package.cachedFile(PackageLayout.Cached.stl, of: #require(bench.head).id)
            #expect(kept == Data("solid fake\nendsolid fake\n".utf8))
            #expect(bench.iterations.count == 1)
        }
    }

    // MARK: permission

    @Test func aPermissionRequestWaitsAndCanBeAllowedOrRefused() async throws {
        let bench = try Bench("block-claude-permissions")
        bench.session.send(Prompt("Run the first command."))
        try await bench.wait("the request") { bench.permissions.last?.state == .pending }
        let first = try #require(bench.permissions.last)
        #expect(first.tool == "Bash")
        #expect(first.summary == "python3 -c \"print(6 * 7)\"")
        #expect(first.headline == "Run a short Python script")
        #expect(first.reason == "Run Python one-liner multiplying 6 by 7")
        #expect(first.note == Words.scriptNote)
        #expect(bench.state.activity == Activity(.waitingForUser, "Claude is waiting for you"))
        #expect(bench.state.isTurnRunning)

        bench.session.answer(permission: first.id, with: .allow)
        try await bench.settle()
        #expect(bench.permissions.map(\.state) == [.allowed])
        #expect(bench.tools.last?.state == .ok)

        bench.session.send(Prompt("Run the second command."))
        try await bench.wait("the second request") { bench.permissions.last?.state == .pending }
        let second = try #require(bench.permissions.last)
        bench.session.answer(permission: second.id, with: .deny)
        try await bench.settle()
        #expect(bench.permissions.map(\.state) == [.allowed, .denied])
        #expect(bench.tools.last?.state == .failed)
        #expect(bench.tools.last?.reason == "The user declined this.")
        #expect(bench.texts.last?.hasPrefix("assistant: ") == true, "after a refusal the agent carries on and says so")

        let answers = await bench.launcher.sessions[0].notes.compactMap { if case .answer(_, let given, _) = $0 { given } else { nil } }
        #expect(answers == [.allow, .deny])
        #expect(bench.iterations.isEmpty)
        #expect(!bench.state.isTurnRunning)
    }

    @Test func aRefusedCommandSaysWhy() async throws {
        let refusal = "3-DPO refused this command and did not run it: an agent may not open links, files or apps on this Mac."
        let script = try Script.session(turns: [[
            Script.started("s"),
            .step(.event(.toolStarted(id: "t", name: "Bash", input: ["command": "open x"]))),
            .step(.event(.toolFinished(id: "t", ok: false, detail: "\n\(refusal)\nmore"))),
            Script.ended(),
        ]])
        let bench = try Bench(scripts: [script])
        try await bench.turn("Open it")
        #expect(bench.permissions.isEmpty)
        #expect(bench.tools.last?.state == .failed)
        #expect(bench.tools.last?.reason == refusal)
    }

    // MARK: stop

    @Test func stoppingWhileAToolRunsEndsTheTurnAndTheSessionGoesOn() async throws {
        let bench = try Bench("block-claude-cancel")
        bench.session.send(Prompt("Slice it."))
        try await bench.wait("the slice tool") { bench.tools.last?.tool == AgentTools.qualifiedName(AgentTools.slice) }
        #expect(!bench.session.allowsUndo)

        bench.session.stop()
        try await bench.settle()
        #expect(!bench.state.isTurnRunning)
        #expect(bench.notes == ["Stopped."])
        #expect(bench.tools.allSatisfy { $0.state != .running })
        #expect(bench.tools.last?.state == .failed)
        #expect(bench.tools.last?.reason == nil, "the user knows why")
        #expect(bench.iterations.isEmpty, "the agent changed nothing, so there is nothing to record")

        // The same session answers the next prompt.
        try await bench.turn("List the designs.")
        #expect(bench.texts.last?.hasPrefix("assistant: ") == true)
        #expect(bench.launcher.launches.count == 1)

        // Stopped while a request waits: the request is withdrawn.
        bench.session.send(Prompt("Run a command."))
        try await bench.wait("the request") { bench.permissions.last?.state == .pending }
        bench.session.stop()
        try await bench.settle()
        #expect(bench.permissions.map(\.state) == [.withdrawn])
        #expect(bench.notes == ["Stopped.", "Stopped."])
        #expect(!bench.state.isTurnRunning)
    }

    /// Stopping is asked of the agent, and a turn ends when the agent says so. One that hangs, or
    /// whose program has changed how it says things, would otherwise keep the window working for good.
    @Test func anAgentThatDoesNotStopIsClosedAndItsTurnEnds() async throws {
        let agents = DeafAgents()
        let bench = try Bench(
            folder: try Fixtures.temporaryFolder("session"), launcher: ScriptedAgentLauncher([]), agents: agents, package: nil, record: nil,
            stopWait: .milliseconds(50))
        bench.session.send(Prompt("Make a block."))
        try await bench.wait("the agent to have the prompt") { agents.sessions.first?.prompts == 1 }

        bench.session.stop()
        try await bench.wait("the agent to be asked") { agents.sessions[0].stops >= 1 }
        // Pressing again changes nothing: there is one wait for a turn, and one note.
        bench.session.stop()
        try await bench.wait("the turn to end") { !bench.state.isTurnRunning }
        try await bench.settle()
        #expect(agents.sessions[0].isClosed)
        #expect(bench.notes == ["Claude did not stop when asked, so 3-DPO closed it. It starts again with your next request.", "Stopped."])
        #expect(bench.tools.allSatisfy { $0.state != .running })
        #expect(bench.state.activity.phase != .agentWorking)

        // The next request starts the agent again, in the conversation it had.
        bench.session.send(Prompt("And a hole."))
        try await bench.wait("a second agent") { agents.sessions.count == 2 && agents.sessions[1].prompts == 1 }
        #expect(agents.launches.map(\.resumeSessionID) == [nil, "deaf"])
        await bench.session.close()
    }

    @Test func stoppingAfterTheAgentChangedTheCodeKeepsWhatItLeft() async throws {
        let bench = try Bench("block-claude", pace: .milliseconds(4))
        bench.session.send(Prompt(firstPrompt))
        try await bench.wait("the agent to write the design") { bench.codeInWorkingFolder?.contains("HOLE_DIAMETER") == true }

        bench.session.stop()
        try await bench.settle()

        #expect(!bench.state.isTurnRunning)
        #expect(bench.notes.contains("Stopped."))
        #expect(bench.tools.allSatisfy { $0.state != .running })
        // The document says what is in the working folder, and the change is one undo step.
        #expect(bench.iterations.count == 1)
        #expect(bench.package.code == bench.codeInWorkingFolder)
        #expect(bench.state.size == [40, 20, 10])
        #expect(bench.undo.canUndo)
    }

    // MARK: called off before the agent has the prompt

    /// An agent whose start waits until the test lets it end, well or badly.
    private actor SlowAgent: AgentSession {
        nonisolated let events: AsyncStream<AgentEvent>
        private nonisolated let continuation: AsyncStream<AgentEvent>.Continuation
        private let gate: Gate
        private(set) var sent: [String] = []
        private(set) var closes = 0

        init(_ gate: Gate) {
            self.gate = gate
            (events, continuation) = AsyncStream.makeStream(of: AgentEvent.self)
        }

        func start() async throws {
            await gate.wait()
            if await gate.fails { throw AgentFailure(message: "It did not start.") }
        }

        func send(_ prompt: String) { sent.append(prompt) }
        func answer(_ permissionID: String, with answer: PermissionAnswer) {}
        func cancel() {}
        func close() {
            closes += 1
            continuation.finish()
        }
    }

    private final class SlowAgents: AgentLauncher {
        let gate: Gate
        private let made = Mutex<[SlowAgent]>([])
        var sessions: [SlowAgent] { made.withLock { $0 } }

        init(_ gate: Gate) { self.gate = gate }

        func makeSession(_ launch: AgentLaunch) throws -> any AgentSession {
            let agent = SlowAgent(gate)
            made.withLock { $0.append(agent) }
            return agent
        }
    }

    @Test(arguments: [true, false])
    func aPromptCalledOffBehindTheOpeningBuildStartsNoAgent(byClosing: Bool) async throws {
        let bench = try Bench("block-claude")
        try await bench.settle()
        let build = Gate()
        bench.session.work.add { _ in await build.wait() }
        bench.session.send(Prompt(firstPrompt))
        // Until the prompt is waiting behind the build.
        try await Task.sleep(for: .milliseconds(20))

        if byClosing { await bench.session.close() } else { bench.session.stop() }
        await build.open()
        try await bench.settle()

        #expect(bench.launcher.launches.isEmpty)
        #expect(!bench.state.isTurnRunning)
        #expect(bench.iterations.isEmpty)
        #expect(bench.notes == (byClosing ? [] : ["Stopped."]))
        guard !byClosing else { return }
        // The design goes on as after any other stop.
        try await bench.turn(firstPrompt)
        #expect(bench.iterations.count == 1)
    }

    @Test(arguments: [true, false], [true, false])
    func aPromptCalledOffWhileItsAgentStartsIsNotSent(byClosing: Bool, startFails: Bool) async throws {
        let gate = Gate(fails: startFails), agents = SlowAgents(gate)
        var record = SessionRecord(designName: "block")
        record.agentSessions = [.claude: "earlier"]
        let bench = try Bench(
            folder: Fixtures.temporaryFolder("session"), launcher: ScriptedAgentLauncher([]), agents: agents, package: nil, record: record)
        bench.session.send(Prompt(firstPrompt))
        try await bench.wait("the agent to be starting") { !agents.sessions.isEmpty }

        if byClosing { await bench.session.close() } else { bench.session.stop() }
        await gate.open()
        try await bench.settle()

        #expect(agents.sessions.count == 1, "nor is another one started in its place")
        #expect(await agents.sessions[0].sent.isEmpty)
        #expect(!bench.state.isTurnRunning)
        #expect(bench.texts == ["user: \(firstPrompt)"] + (byClosing ? [] : ["note: Stopped."]))
        if byClosing || startFails { #expect(await agents.sessions[0].closes > 0) }
        await bench.session.close()
        #expect(await agents.sessions[0].closes > 0)
    }

    // MARK: agents

    @Test func choosingTheOtherAgentStartsAConversationOfItsOwn() async throws {
        let bench = try Bench("block-claude", "block-codex")
        try await bench.turn(firstPrompt)
        bench.session.selectAgent(.codex)
        #expect(bench.state.agent == .codex)
        #expect(bench.session.record.agent == .codex)

        try await bench.turn("Make the hole 8 mm.")

        #expect(bench.launcher.launches.map(\.kind) == [.claude, .codex])
        #expect(bench.launcher.launches[1].workingFolder == bench.workingFolder)
        #expect(bench.notes.contains { $0.hasPrefix("Switched to Codex.") })
        #expect(bench.session.record.agentSessions.keys.sorted { $0.rawValue < $1.rawValue } == [.claude, .codex])
        // The new agent is told there is a part already.
        let sent = await bench.launcher.sessions[1].notes.first
        guard case .prompt(let text) = sent else { Issue.record("no prompt was sent"); return }
        #expect(text.hasPrefix("Make the hole 8 mm.\n\nSince your last turn, in the app: This design already has a part. Read designs/block/part.py"))
    }

    @Test func anAgentThatCannotStartIsReportedAndTheDesignStaysUsable() async throws {
        let bench = try Bench()
        try await bench.turn("A block")
        #expect(!bench.state.isTurnRunning)
        #expect(bench.texts == ["user: A block", "error: No scripted session is left for Claude."])
        #expect(bench.state.activity == Activity(.failed, "Claude could not start"))
        #expect(bench.iterations.isEmpty)
    }
}

/// Agents that take a prompt, start a tool, and then say nothing more: no end of the turn, and no
/// answer when they are asked to stop.
final class DeafAgents: AgentLauncher {
    final class Agent: AgentSession {
        let events: AsyncStream<AgentEvent>
        private let continuation: AsyncStream<AgentEvent>.Continuation
        private let counts = Mutex((prompts: 0, stops: 0, isClosed: false))

        var prompts: Int { counts.withLock(\.prompts) }
        var stops: Int { counts.withLock(\.stops) }
        var isClosed: Bool { counts.withLock(\.isClosed) }

        init() { (events, continuation) = AsyncStream.makeStream(of: AgentEvent.self) }

        func start() async throws { continuation.yield(.sessionStarted(id: "deaf", model: "")) }
        func send(_ prompt: String) async throws {
            continuation.yield(.toolStarted(id: "tool-\(prompts)", name: "Read", input: ["file_path": "part.py"]))
            counts.withLock { $0.prompts += 1 }
        }
        func answer(_ permissionID: String, with answer: PermissionAnswer) async {}
        func cancel() async { counts.withLock { $0.stops += 1 } }
        func close() async {
            counts.withLock { $0.isClosed = true }
            continuation.finish()
        }
    }

    private let made = Mutex((sessions: [Agent](), launches: [AgentLaunch]()))
    var sessions: [Agent] { made.withLock(\.sessions) }
    var launches: [AgentLaunch] { made.withLock(\.launches) }

    func makeSession(_ launch: AgentLaunch) throws -> any AgentSession {
        let agent = Agent()
        made.withLock {
            $0.sessions.append(agent)
            $0.launches.append(launch)
        }
        return agent
    }
}
