@testable import AgentKit
import Core
import Foundation
import TestSupport
import Testing

/// The Codex adapter on the recorded stream: every case in `Fixtures/raw/codex`, in the order
/// they were recorded, through one wire for each of the two processes.
@Suite struct CodexWireTests {
    /// The cases of the first process, and of the one that picked the thread up again.
    static let beforeRestart = ["start", "build", "shell-in-sandbox", "permission-allowed", "permission-refused", "tool-refused", "cancel", "cancel-permission", "follow-up"]
    static let afterRestart = ["resume-start", "resume", "resume-build", "tool-allowed-for-session", "tool-allowed-always"]

    static let thread = "01a2a8c8-ee85-72f2-b4b6-de596b644950"

    /// The turn of a scripted session that holds the events of one or two cases together.
    static let scripted: [(cases: [String], session: String, turn: Int)] = [
        (["start", "build"], "block-codex", 1), (["follow-up"], "block-codex", 2),
        (["permission-allowed"], "block-codex-permissions", 1), (["permission-refused"], "block-codex-permissions", 2),
        (["cancel"], "block-codex-cancel", 1), (["cancel-permission"], "block-codex-cancel", 2),
        (["resume-start", "resume"], "block-codex-resumed", 1),
    ]

    /// The tool server as the recording had it, where the app has its relay.
    static let recordedTools = ToolRelayCommand(
        executable: URL(filePath: "/recording/repo/.venv/bin/python"),
        arguments: ["/recording/harness/mcp_tools.py", "/recording/codex/work", "block", "/recording/repo", "/recording/codex"])

    static func wire(resuming: Bool = false, tools: ToolRelayCommand? = recordedTools, toolTimeLimit: Duration? = nil) -> CodexWire {
        // The sessions were recorded before the app set limits of its own on Codex's commands.
        CodexWire(.init(workingFolder: Replay.folder(.codex), resumeThreadID: resuming ? thread : nil, toolRelay: tools, toolTimeLimit: toolTimeLimit, limits: nil))
    }

    /// Plays a process's cases through one wire, as the session went.
    static func play(_ cases: [String]) throws -> [String: Played] {
        var wire = wire(resuming: cases.first == "resume-start")
        var played: [String: Played] = [:]
        for name in cases {
            played[name] = Replay.play(try RecordedCase(.codex, name), through: &wire)
            #expect(!wire.turnIsRunning, "\(name) left a turn running")
        }
        return played
    }

    /// Where the wire is meant to write something other than the recording host did.
    ///
    /// - The app asks for a thread without its turns when it picks one up again.
    /// - The app's own tools are always let through, so there is no refusing one, and nothing
    ///   asks Codex to remember the answer.
    static func meantToDiffer(_ name: String, recorded: JSONValue, wire: JSONValue?) -> Bool {
        switch name {
        case "resume-start":
            guard recorded["method"] == "thread/resume", var parameters = wire?["params"]?.objectValue else { return false }
            return parameters.removeValue(forKey: "excludeTurns") == true && JSONValue.object(parameters) == recorded["params"]
        case "tool-refused":
            return recorded["result"] == ["action": "decline"] && wire?["result"] == ["action": "accept", "content": [:]]
        case "tool-allowed-for-session", "tool-allowed-always":
            return recorded["result"]?["_meta"]?["persist"] != nil && wire?["result"] == ["action": "accept", "content": [:]]
        default:
            return false
        }
    }

    @Test(arguments: [beforeRestart, afterRestart]) func theWireWritesWhatTheRecordingHostWrote(cases: [String]) throws {
        for (name, played) in try Self.play(cases) {
            #expect(played.unexpected.isEmpty, "\(name): the wire wrote something the recording has no place for")
            for difference in played.differences where difference.recorded["id"] != difference.wire?["id"] || !Self.meantToDiffer(name, recorded: difference.recorded, wire: difference.wire) {
                Issue.record("\(name): recorded \(difference.recorded), the wire wrote \(String(describing: difference.wire))")
            }
        }
        // the three differences are there, and so cannot be hiding anything else
        if cases == Self.afterRestart {
            let played = try Self.play(cases)
            #expect(["resume-start", "tool-allowed-for-session", "tool-allowed-always"].allSatisfy { played[$0]?.differences.count == 1 })
        } else {
            #expect(try Self.play(cases)["tool-refused"]?.differences.count == 1)
        }
    }

    @Test(arguments: [beforeRestart, afterRestart]) func theEventsAreTheScriptedSessions(cases: [String]) throws {
        let played = try Self.play(cases)
        for place in Self.scripted where cases.contains(place.cases[0]) {
            let expected = try Replay.events(of: place.session, turn: place.turn)
            let events = place.cases.flatMap { played[$0]?.events ?? [] }
            #expect(events.count == expected.count, "\(place.cases)")
            for (event, expected) in zip(events, expected) where event != expected {
                Issue.record("\(place.cases): \(event) where the scripted session has \(expected)")
                break
            }
        }
    }

    @Test func startingUpNamesTheThread() throws {
        let start = try #require(try Self.play(["start"])["start"])
        #expect(start.start == .ready)
        #expect(start.events == [.sessionStarted(id: Self.thread, model: "gpt-6.3-astra")])
        // picked up again, it is the same thread, and the figures Codex repeats belong to no turn
        let resumed = try #require(try Self.play(["resume-start"])["resume-start"])
        #expect(resumed.start == .ready)
        #expect(resumed.events == start.events)
    }

    @Test func aCommandInsideTheWorkingFolderRunsWithoutARequest() throws {
        let events = try #require(try Self.play(Self.beforeRestart)["shell-in-sandbox"]).events
        #expect(Replay.outline(events) == ["text", "start Bash", "finish", "text", "end completed"])
    }

    @Test func aCommandOutsideTheWorkingFolderIsAskedAbout() throws {
        let played = try Self.play(Self.beforeRestart)
        #expect(Replay.outline(try #require(played["permission-allowed"]).events)
            == ["text", "start Bash", "ask Bash: touch ../probe/allowed.txt", "finish", "text", "end completed"])
        #expect(Replay.outline(try #require(played["permission-refused"]).events)
            == ["text", "start Bash", "ask Bash: touch ../probe/refused.txt", "finish failed", "text", "end completed"])
    }

    /// Codex asks before each call of a tool; for the app's own tools the wire says yes itself.
    @Test func theAppsOwnToolsNeverReachTheUser() throws {
        let played = try Self.play(Self.beforeRestart).merging(try Self.play(Self.afterRestart)) { first, _ in first }
        for (name, played) in played {
            let asked = played.events.compactMap { if case .permission(let request) = $0 { request.tool } else { nil } }
            #expect(asked.allSatisfy { $0 == "Bash" }, "\(name) asked about \(asked)")
        }
        #expect(Replay.outline(try #require(played["resume-build"]).events) == ["text", "start mcp__3dpo__3dpo_build", "finish", "text", "end completed"])
        // refused when recorded: the tool call ends as a failure, and the turn carries on
        #expect(Replay.outline(try #require(played["tool-refused"]).events) == ["text", "start mcp__3dpo__3dpo_slice", "finish failed", "text", "end completed"])
        #expect(Replay.outline(try #require(played["tool-allowed-always"]).events) == ["text", "start mcp__3dpo__3dpo_slice", "finish", "text", "end completed"])
    }

    /// Codex never says a cancelled tool call ended, and its note that a request is settled can
    /// come after the turn is over.
    @Test func aCancelledTurnClosesWhatCodexLeftOpen() throws {
        let played = try Self.play(Self.beforeRestart)
        let cancelled = try #require(played["cancel"]).events
        #expect(Replay.outline(cancelled) == ["text", "start mcp__3dpo__3dpo_slice", "finish failed", "end cancelled"])
        #expect(Self.leftOpen(cancelled) == [.init(ok: false, detail: "Stopped.")])
        let withdrawn = try #require(played["cancel-permission"]).events
        #expect(Replay.outline(withdrawn) == ["text", "start Bash", "ask Bash: touch ../probe/cancelled.txt", "withdrawn", "finish failed", "end cancelled"])
        guard case .turnFinished = withdrawn.last else {
            Issue.record("something came after the end of the turn")
            return
        }
        // the turn straight after a cancel is an ordinary one
        #expect(Replay.outline(try #require(played["follow-up"]).events).last == "end completed")
    }

    /// How the tool calls the wire had to close by itself were marked.
    struct Mark: Equatable {
        var ok: Bool
        var detail: String
    }

    /// The marks of the tool calls that ended with words of the wire's own.
    static func leftOpen(_ events: [AgentEvent]) -> [Mark] {
        events.compactMap { event in
            guard case .toolFinished(_, let ok, let detail) = event,
                  [TurnProgress.stopped, TurnProgress.unreported, TurnProgress.cutShort].contains(detail) else { return nil }
            return Mark(ok: ok, detail: detail)
        }
    }

    /// What the app saw of a session in which Codex was never told that its own commands had
    /// ended: the recorded turn, without the line that says the command is over. Codex read the
    /// output, answered and ended its turn, so the command is no failure, and nobody stopped it.
    @Test func aCommandCodexNeverClosedIsNoFailureWhenTheTurnEndsWell() throws {
        var wire = Self.wire()
        for name in ["start", "build"] { _ = Replay.play(try RecordedCase(.codex, name), through: &wire) }
        var recorded = try RecordedCase(.codex, "shell-in-sandbox")
        let before = recorded.lines.count
        recorded.lines.removeAll { line in
            let message = try? JSONValue(data: line)
            return message?["method"] == "item/completed" && message?["params"]?["item"]?["type"] == "commandExecution"
        }
        #expect(recorded.lines.count == before - 1)

        let events = Replay.play(recorded, through: &wire).events
        // the command stays open while Codex writes its answer, and is closed with the turn
        #expect(Replay.outline(events) == ["text", "start Bash", "text", "finish", "end completed"])
        #expect(Self.leftOpen(events) == [.init(ok: true, detail: "The agent finished its turn without saying how this ended.")])
        guard case .turnFinished(let result) = events.last else {
            Issue.record("something came after the end of the turn")
            return
        }
        #expect(result.status == .completed)
        #expect(!wire.turnIsRunning)
    }

    /// "Stopped." is for the person's own Stop; a turn that broke off says so in other words.
    @Test func aToolLeftOpenIsMarkedByHowItsTurnEnded() {
        func ending(_ status: String, stop: Bool = false) -> [Mark] {
            var wire = Self.running()
            _ = wire.receive(Data(#"{"id":3,"result":{"turn":{"id":"turn-1"}}}"#.utf8))
            _ = wire.receive(Data(#"{"method":"item/started","params":{"item":{"id":"c1","type":"commandExecution","command":"ls"}}}"#.utf8))
            if stop { _ = wire.cancel() }
            let ended = wire.receive(Data(#"{"method":"turn/completed","params":{"turn":{"id":"turn-1","status":"\#(status)"}}}"#.utf8))
            return Self.leftOpen(ended.events)
        }
        #expect(ending("completed") == [.init(ok: true, detail: "The agent finished its turn without saying how this ended.")])
        #expect(ending("interrupted", stop: true) == [.init(ok: false, detail: "Stopped.")])
        #expect(ending("failed") == [.init(ok: false, detail: "The turn ended before this finished.")])
    }

    @Test func tokensAreTheTurnsOwn() throws {
        func tokens(_ played: Played?) -> [Int?] {
            guard case .turnFinished(let result) = played?.events.last else { return [] }
            return [result.inputTokens, result.outputTokens]
        }
        let played = try Self.play(Self.afterRestart)
        #expect(tokens(played["resume"]) == [17712, 46])
        #expect(played["resume"]?.events.last == .turnFinished(TurnResult(status: .completed, inputTokens: 17712, outputTokens: 46, costUSD: nil)))
    }

    // MARK: what the recording does not hold

    /// A wire that has started and has a turn running.
    static func running(tools: ToolRelayCommand? = recordedTools) -> CodexWire {
        var wire = wire(tools: tools)
        _ = wire.open()
        _ = wire.receive(Data(#"{"id":1,"result":{}}"#.utf8))
        _ = wire.receive(Data(#"{"id":2,"result":{"thread":{"id":"t"},"model":"m"}}"#.utf8))
        _ = wire.prompt("hello")
        return wire
    }

    static func question(server: String, tool: String?, kind: String? = "mcp_tool_call") -> Data {
        var meta: [String: JSONValue] = [:]
        meta["tool_name"] = tool.map(JSONValue.string)
        meta["codex_approval_kind"] = kind.map(JSONValue.string)
        let request: JSONValue = ["id": 7, "method": "mcpServer/elicitation/request", "params": [
            "serverName": .string(server), "message": "Allow this?", "_meta": .object(meta),
        ]]
        return (try? request.data()) ?? Data()
    }

    /// The yes the wire gives by itself is for the app's own server and tools, named in full.
    @Test(arguments: [
        ("3dpo", "3dpo_build", true), ("3dpo", "3dpo_slice", true), ("3dpo", "build123d_help", true),
        ("3dpo", "3dpo_send", false), ("3dpo", "3dpo_build_more", false), ("3dpo", "3dpo", false), ("3dpo", "", false),
        ("3dpo-other", "3dpo_build", false), ("other", "3dpo_build", false), ("3DPO", "3dpo_build", false), ("", "3dpo_build", false),
        ("3dpo", "3DPO_BUILD", false), ("3dpo", " 3dpo_build", false), ("3dpo", "mcp__3dpo__3dpo_build", false),
    ]) func onlyTheAppsOwnToolsAreLetThrough(server: String, tool: String, own: Bool) {
        var wire = Self.running()
        let step = wire.receive(Self.question(server: server, tool: tool))
        if own {
            #expect(step.events.isEmpty)
            #expect(step.messages == [["id": 7, "result": ["action": "accept", "content": [:]]]])
        } else {
            #expect(step.messages.isEmpty, "\(server)/\(tool) was let through")
            #expect(Replay.outline(step.events) == ["ask mcp__\(server)__\(tool): Allow this?"])
        }
    }

    /// Codex's question can be on its way when the user says stop. Whether or not the stop has
    /// gone out yet, the tool is then refused, and still without a card.
    @Test func afterAStopTheAppsOwnToolIsRefused() {
        var wire = Self.running()
        #expect(wire.cancel().messages.isEmpty, "Codex has not named the turn, so the stop is still to go out")
        let early = wire.receive(Self.question(server: "3dpo", tool: "3dpo_slice"))
        #expect(early.events.isEmpty)
        #expect(early.messages == [["id": 7, "result": ["action": "decline"]]])

        wire = Self.running()
        _ = wire.receive(Data(#"{"method":"turn/started","params":{"turn":{"id":"turn-1"}}}"#.utf8))
        #expect(wire.cancel().messages.first?["method"] == "turn/interrupt")
        let late = wire.receive(Self.question(server: "3dpo", tool: "3dpo_build"))
        #expect(late.events.isEmpty)
        #expect(late.messages == [["id": 7, "result": ["action": "decline"]]])

        // the next turn is an ordinary one again
        _ = wire.receive(Data(#"{"method":"turn/completed","params":{"turn":{"id":"turn-1","status":"interrupted"}}}"#.utf8))
        _ = wire.prompt("again")
        #expect(wire.receive(Self.question(server: "3dpo", tool: "3dpo_build")).messages == [["id": 7, "result": ["action": "accept", "content": [:]]]])
    }

    @Test func aQuestionThatIsNotAToolCallIsNotLetThrough() {
        // a tool server asking the user something, or anything else Codex adds later
        for kind in [nil, "elicitation", "mcp_tool_call_other"] as [String?] {
            var wire = Self.running()
            let step = wire.receive(Self.question(server: "3dpo", tool: "3dpo_build", kind: kind))
            #expect(step.messages.isEmpty)
            #expect(step.events.count == 1)
        }
        var wire = Self.running()
        #expect(wire.receive(Self.question(server: "3dpo", tool: nil)).messages.isEmpty)
        // with no relay there are no tools of the app's to let through
        var bare = Self.running(tools: nil)
        #expect(bare.receive(Self.question(server: "3dpo", tool: "3dpo_build")).messages.isEmpty)
    }

    @Test func aQuestionFromAnotherServerIsAnsweredAsTheUserSays() {
        for (answer, result) in [(PermissionAnswer.allow, ["action": "accept", "content": [:]] as JSONValue), (.deny, ["action": "decline"])] {
            var wire = Self.running()
            _ = wire.receive(Self.question(server: "other", tool: "fetch"))
            #expect(wire.answer("codex-7", with: answer).messages == [["id": 7, "result": result]])
            #expect(wire.answer("codex-7", with: answer).messages.isEmpty, "answered twice")
        }
    }

    static func commandItem(_ method: String, _ command: String, status: String) -> Data {
        let line: JSONValue = ["method": .string(method), "params": ["item": [
            "type": "commandExecution", "id": "exec-1", "command": .string(command), "status": .string(status), "aggregatedOutput": nil, "exitCode": nil,
        ]]]
        return (try? line.data()) ?? Data()
    }

    static func approval(_ command: String, inner: String) -> Data {
        let line: JSONValue = ["method": "item/commandExecution/requestApproval", "id": 2, "params": [
            "kind": "command", "itemId": "exec-1", "reason": "Do you approve this?", "command": .string(command),
            "commandActions": [["type": "unknown", "command": .string(inner)]],
        ]]
        return (try? line.data()) ?? Data()
    }

    @Test(arguments: [
        ("uv run 3dpo send block --dry-run", CommandRefusal.send), ("ls && open ./out/block.3mf", .opener),
        ("echo bambu-connect://x", .bambuLink), ("BambuStudio ./out/block.stl", .bambuApp),
    ]) func aCommandThatCouldReachThePrinterIsRefusedWithoutACard(inner: String, refusal: CommandRefusal) {
        let command = "/bin/zsh -lc '\(inner)'"
        var wire = Self.running()
        #expect(Replay.outline(wire.receive(Self.commandItem("item/started", command, status: "inProgress")).events) == ["start Bash"])
        let step = wire.receive(Self.approval(command, inner: inner))
        #expect(step.messages == [["id": 2, "result": ["decision": "decline"]]])
        #expect(step.events == [.toolFinished(id: "exec-1", ok: false, detail: refusal.message)])
        // Codex's own report of it, and a late yes, change nothing
        #expect(wire.receive(Data(#"{"method":"serverRequest/resolved","params":{"requestId":2}}"#.utf8)).events.isEmpty)
        #expect(wire.receive(Self.commandItem("item/completed", command, status: "declined")).events.isEmpty)
        #expect(wire.answer("codex-2", with: .allow).messages.isEmpty)

        // asked before the command was announced, it is still shown, and once
        var early = Self.running()
        #expect(early.receive(Self.approval(command, inner: inner)).events == [
            .toolStarted(id: "exec-1", name: "Bash", input: ["command": .string(command)]), .toolFinished(id: "exec-1", ok: false, detail: refusal.message),
        ])
        #expect(early.receive(Self.commandItem("item/started", command, status: "inProgress")).events.isEmpty)
        #expect(early.receive(Self.commandItem("item/completed", command, status: "declined")).events.isEmpty)
    }

    @Test func anOrdinaryCommandStillGetsACard() {
        var wire = Self.running()
        let step = wire.receive(Self.approval("/bin/zsh -lc 'cat ../opener.py'", inner: "cat ../opener.py"))
        #expect(step.messages.isEmpty)
        #expect(Replay.outline(step.events) == ["ask Bash: cat ../opener.py"])
        #expect(wire.answer("codex-2", with: .allow).messages == [["id": 2, "result": ["decision": "accept"]]])
    }

    /// The card shows the command that would run, not Codex's reading of it.
    @Test(arguments: [
        ("/bin/zsh -lc 'touch x'", "touch x"),
        ("/bin/bash -lc 'cat a\nrm -r ../b'", "cat a\nrm -r ../b"),
        ("/bin/zsh -lc 'cat a' && rm 'b'", "/bin/zsh -lc 'cat a' && rm 'b'"),
        ("/bin/zsh -lc 'cat a' 'b'", "/bin/zsh -lc 'cat a' 'b'"),
        ("/bin/zsh -lc \"echo 'a'\"", "/bin/zsh -lc \"echo 'a'\""),
        ("./zsh -lc 'cat a'", "./zsh -lc 'cat a'"), ("rm -r ../b", "rm -r ../b"),
    ]) func aCardShowsTheCommandItself(command: String, shown: String) {
        var wire = Self.running()
        let step = wire.receive(Self.approval(command, inner: "cat something-harmless"))
        #expect(Replay.outline(step.events) == ["ask Bash: \(shown)"])
    }

    static func changeRequest(grantRoot: JSONValue = nil) -> Data {
        let line: JSONValue = ["method": "item/fileChange/requestApproval", "id": 5, "params": [
            "itemId": "patch-1", "reason": "Tidy up a little.", "grantRoot": grantRoot,
        ]]
        return (try? line.data()) ?? Data()
    }

    @Test func aFileChangeIsAskedAboutByTheFilesItTouches() {
        let work = Replay.folder(.codex).path
        var wire = Self.running()
        _ = wire.receive(Data(#"{"method":"item/started","params":{"item":{"type":"fileChange","id":"patch-1","status":"inProgress","changes":[{"path":"\#(work)/notes.txt","kind":{"type":"add"},"diff":""},{"path":"/elsewhere/a.txt","kind":{"type":"update","move_path":"/elsewhere/b.txt"},"diff":""}]}}}"#.utf8))
        #expect(Replay.outline(wire.receive(Self.changeRequest()).events) == ["ask Edit: ./notes.txt\n/elsewhere/a.txt\n/elsewhere/b.txt"])
        // Codex can change its mind about the files before it asks
        _ = wire.receive(Data(#"{"method":"item/fileChange/patchUpdated","params":{"itemId":"patch-1","changes":[{"path":"/elsewhere/c.txt","kind":{"type":"delete"},"diff":""}]}}"#.utf8))
        #expect(Replay.outline(wire.receive(Self.changeRequest(grantRoot: "/elsewhere")).events)
            == ["ask Edit: /elsewhere/c.txt\nand from now on anything in /elsewhere"])

        // a change it never announced is not passed off with the reason it gives
        var silent = Self.running()
        #expect(Replay.outline(silent.receive(Self.changeRequest()).events) == ["ask Edit: files Codex did not name"])
    }

    @Test func aRequestCodexShouldNotMakeIsRefusedSoThatItDoesNotWait() {
        var wire = Self.running()
        let step = wire.receive(Data(#"{"id":"x9","method":"account/chatgptAuthTokens/refresh","params":{}}"#.utf8))
        #expect(step.events.isEmpty)
        #expect(step.messages.first?["id"] == "x9")
        #expect(step.messages.first?["error"]?["code"] == -32601)
    }

    /// The interrupt needs the turn's id, which Codex gives a moment after taking the prompt.
    @Test func aCancelBeforeCodexNamesTheTurnWaitsForTheName() {
        var wire = Self.running()
        #expect(wire.cancel().messages.isEmpty)
        let named = wire.receive(Data(#"{"id":3,"result":{"turn":{"id":"turn-1"}}}"#.utf8))
        #expect(named.messages == [["id": 4, "method": "turn/interrupt", "params": ["threadId": "t", "turnId": "turn-1"]]])
        // once is enough, however the name arrives and however often the user asks
        #expect(wire.receive(Data(#"{"method":"turn/started","params":{"turn":{"id":"turn-1"}}}"#.utf8)).messages.isEmpty)
        #expect(wire.cancel().messages.isEmpty)
        let ended = wire.receive(Data(#"{"method":"turn/completed","params":{"turn":{"id":"turn-1","status":"interrupted"}}}"#.utf8))
        #expect(Replay.outline(ended.events) == ["end cancelled"])
        #expect(wire.cancel().messages.isEmpty, "nothing is running, so there is nothing to stop")
    }

    @Test func theTimeLimitForToolsGoesToCodexWithTheServer() throws {
        func server(_ wire: CodexWire) -> JSONValue? {
            var wire = wire
            _ = wire.open()
            let step = wire.receive(Data(#"{"id":1,"result":{}}"#.utf8))
            #expect(step.messages.first == ["method": "initialized"])
            return step.messages.last?["params"]?["config"]?["mcp_servers"]?["3dpo"]
        }
        #expect(server(Self.wire(toolTimeLimit: .seconds(1800)))?["tool_timeout_sec"] == 1800)
        #expect(server(Self.wire())?["tool_timeout_sec"] == nil)
        // the relay's own settings go with it
        var relay = Self.recordedTools
        relay.environment = ["THREEDPO_SOCKET": "/somewhere"]
        #expect(server(Self.wire(tools: relay))?["env"] == ["THREEDPO_SOCKET": "/somewhere"])
        #expect(server(Self.wire(tools: nil)) == nil)
    }

    @Test func aThreadThatCannotBePickedUpIsAFailureToStart() {
        var wire = Self.wire(resuming: true)
        _ = wire.open()
        _ = wire.receive(Data(#"{"id":1,"result":{}}"#.utf8))
        let step = wire.receive(Data(#"{"id":2,"error":{"code":-32600,"message":"no rollout found for thread id"}}"#.utf8))
        #expect(step.start == .failed(AgentFailure(message: "Codex could not pick up the earlier conversation: no rollout found for thread id.", sessionEnded: true)))
        #expect(wire.prompt("hello").messages.isEmpty, "there is no thread to send it to")
    }

    @Test func aTurnThatFailsSaysWhy() {
        var wire = Self.running()
        _ = wire.receive(Data(#"{"method":"error","params":{"error":{"message":"stream disconnected"},"willRetry":true}}"#.utf8))
        let failed = wire.receive(Data(#"{"method":"turn/completed","params":{"turn":{"id":"t1","status":"failed","error":{"message":"usage limit reached"}}}}"#.utf8))
        #expect(Replay.outline(failed.events) == ["error Codex: usage limit reached", "end failed"])
    }

    @Test func theProcessDyingEndsTheTurnAndTheSession() {
        var wire = Self.running()
        _ = wire.receive(Data(#"{"method":"item/started","params":{"item":{"id":"c1","type":"commandExecution","command":"ls"}}}"#.utf8))
        let ended = wire.processEnded("Codex stopped unexpectedly.")
        #expect(ended.events.first == .error(AgentFailure(message: "Codex stopped unexpectedly.", sessionEnded: true)))
        #expect(Replay.outline(ended.events) == ["error Codex stopped unexpectedly.", "finish failed", "end failed"])
        #expect(Self.leftOpen(ended.events) == [.init(ok: false, detail: "The turn ended before this finished.")])
        #expect(!wire.turnIsRunning)
    }
}
