@testable import AgentKit
import Core
import Foundation
import TestSupport
import Testing

/// The Claude adapter on the recorded stream: every case in `Fixtures/raw/claude`, in the order
/// they were recorded, through one wire for each of the two processes.
@Suite struct ClaudeWireTests {
    /// The cases of the first process, and of the one started again with `--resume`.
    static let beforeRestart = ["start", "build", "shell-read-only", "shell-read-only-2", "cancel", "after-cancel", "follow-up"]
    static let afterRestart = ["resume-start", "resume", "permission-allowed", "permission-refused", "cancel-permission"]

    /// The turn of a scripted session that holds a case's events.
    static let scripted: [String: (session: String, turn: Int)] = [
        "build": ("block-claude", 1), "follow-up": ("block-claude", 2),
        "cancel": ("block-claude-cancel", 1), "after-cancel": ("block-claude-cancel", 2), "cancel-permission": ("block-claude-cancel", 3),
        "resume": ("block-claude-resumed", 1),
        "permission-allowed": ("block-claude-permissions", 1), "permission-refused": ("block-claude-permissions", 2),
    ]

    static let session = "ae71a996-158c-4e56-bc75-7116596a53b4"

    /// Plays a process's cases through one wire, as the session went. The second process was
    /// started to pick the session up again, so its wire is told which one.
    static func play(_ cases: [String]) throws -> [String: Played] {
        var wire = ClaudeWire(workingFolder: Replay.folder(.claude), resume: cases.first == "resume-start" ? session : nil)
        var played: [String: Played] = [:]
        for name in cases {
            played[name] = Replay.play(try RecordedCase(.claude, name), through: &wire)
            #expect(!wire.turnIsRunning, "\(name) left a turn running")
        }
        return played
    }

    @Test(arguments: [beforeRestart, afterRestart]) func theWireWritesWhatTheRecordingHostWrote(cases: [String]) throws {
        for (name, played) in try Self.play(cases) {
            #expect(played.unexpected.isEmpty, "\(name): the wire wrote something the recording has no place for")
            for difference in played.differences {
                Issue.record("\(name): recorded \(difference.recorded), the wire wrote \(String(describing: difference.wire))")
            }
        }
    }

    @Test(arguments: [beforeRestart, afterRestart]) func theEventsAreTheScriptedSessions(cases: [String]) throws {
        let played = try Self.play(cases)
        for (name, place) in Self.scripted where cases.contains(name) {
            let expected = try Replay.events(of: place.session, turn: place.turn)
            let events = try #require(played[name]).events
            #expect(events.count == expected.count, "\(name)")
            for (event, expected) in zip(events, expected) where event != expected {
                Issue.record("\(name): \(event) where the scripted session has \(expected)")
                break
            }
        }
    }

    @Test func startingUp() throws {
        let played = try Self.play(["start"])
        #expect(played["start"]?.start == .ready)
        #expect(played["start"]?.events.isEmpty == true)
    }

    /// Claude sent none of its thinking in the recording, only that it had begun. That is still
    /// said, so the app does not go on showing the tool before it as if that were still at work.
    @Test func thinkingWithNothingSentIsSaid() throws {
        let events = try #require(try Self.play(Self.beforeRestart)["build"]).events
        let outline = Replay.outline(events)
        let search = try #require(outline.firstIndex(of: "start ToolSearch"))
        #expect(Array(outline[search...].prefix(3)) == ["start ToolSearch", "finish", "thinking"])
    }

    /// Claude says which session it is only once a turn begins, and says so again every turn.
    @Test func theSessionIsAnnouncedOnce() throws {
        let played = try Self.play(Self.beforeRestart)
        let sessions = Self.beforeRestart.flatMap { played[$0]?.events ?? [] }.filter { if case .sessionStarted = $0 { true } else { false } }
        #expect(sessions == [.sessionStarted(id: Self.session, model: "claude-sonnet-5-5")])
        // after the restart it is the same session
        #expect(try Self.play(Self.afterRestart)["resume"]?.events.first == sessions.first)
    }

    @Test func readOnlyShellCommandsRunWithoutARequest() throws {
        let played = try Self.play(Self.beforeRestart)
        for name in ["shell-read-only", "shell-read-only-2"] {
            let events = try #require(played[name]).events
            #expect(Replay.outline(events) == ["start Bash", "finish", "text", "end completed"], "\(name)")
        }
        #expect(Replay.text(try #require(played["shell-read-only-2"]).events) == "`designs/block/part.py` has 29 lines.")
    }

    @Test func aCancelledTurnEndsAsCancelledAndTheNextOneWorks() throws {
        let played = try Self.play(Self.beforeRestart)
        #expect(Replay.outline(try #require(played["cancel"]).events) == ["start ToolSearch", "finish", "start mcp__3dpo__3dpo_slice", "finish failed", "end cancelled"])
        #expect(Replay.outline(try #require(played["after-cancel"]).events) == ["start Bash", "finish", "text", "end completed"])
    }

    @Test func aRefusalIsToldToClaudeAndTheTurnCarriesOn() throws {
        let played = try Self.play(Self.afterRestart)
        let refused = try #require(played["permission-refused"])
        #expect(Replay.outline(refused.events) == ["start Bash", "ask Bash: python3 -c \"print(7 * 8)\"", "finish failed", "text", "end completed"])
        #expect(refused.events.contains(.toolFinished(id: "toolu_01KLxTCqLrE3seQsTWM7TAFv", ok: false, detail: ClaudePermissionBridge.refusal)))
        let withdrawn = try #require(played["cancel-permission"])
        #expect(Replay.outline(withdrawn.events) == ["start Bash", "ask Bash: python3 -c \"print(8 * 9)\"", "withdrawn", "finish failed", "end cancelled"])
    }

    @Test func eachTurnCarriesItsOwnCost() throws {
        func cost(_ played: Played?) -> Double? {
            guard case .turnFinished(let result) = played?.events.last else { return nil }
            return result.costUSD
        }
        // Claude's total runs on across the restart; the first turn afterwards still has its own figure.
        #expect(cost(try Self.play(Self.beforeRestart)["follow-up"]) == 0.026637)
        #expect(cost(try Self.play(Self.afterRestart)["resume"]) == 0.005203)
    }

    // MARK: what the recording does not hold

    @Test func anAnswerToARequestThatIsGoneWritesNothing() {
        var wire = ClaudeWire(workingFolder: Replay.folder(.claude))
        #expect(wire.answer("nobody-asked", with: .allow).messages.isEmpty)
        #expect(wire.cancel().messages.isEmpty, "nothing is running, so there is nothing to stop")
    }

    @Test func aRequestClaudeShouldNotMakeIsRefusedSoThatItDoesNotWait() throws {
        var wire = ClaudeWire(workingFolder: Replay.folder(.claude))
        let step = wire.receive(Data(#"{"type":"control_request","request_id":"r1","request":{"subtype":"something_new"}}"#.utf8))
        #expect(step.events.isEmpty)
        #expect(step.messages.first?["response"]?["subtype"] == "error")
        #expect(step.messages.first?["response"]?["request_id"] == "r1")
    }

    static func toolUse(_ command: String) -> Data {
        let line: JSONValue = ["type": "assistant", "message": ["content": [["type": "tool_use", "id": "t1", "name": "Bash", "input": ["command": .string(command)]]]]]
        return (try? line.data()) ?? Data()
    }

    static func request(_ command: String) -> Data {
        let line: JSONValue = ["type": "control_request", "request_id": "r1", "request": [
            "subtype": "can_use_tool", "tool_name": "Bash", "input": ["command": .string(command)], "tool_use_id": "t1",
        ]]
        return (try? line.data()) ?? Data()
    }

    @Test(arguments: [
        ("cd /recording/claude/work && uv run 3dpo send block --dry-run", CommandRefusal.send), ("/usr/bin/open out/block.3mf", .opener),
        ("echo 'bambu-connect://x'", .bambuLink), ("BambuStudio out/block.stl", .bambuApp),
    ]) func aCommandThatCouldReachThePrinterIsRefusedWithoutACard(command: String, refusal: CommandRefusal) {
        let shown: JSONValue = ["command": .string(FolderPaths(Replay.folder(.claude)).shortened(command))]
        let answer: JSONValue = ["type": "control_response", "response": [
            "subtype": "success", "request_id": "r1", "response": ["behavior": "deny", "message": .string(refusal.message)],
        ]]
        var wire = ClaudeWire(workingFolder: Replay.folder(.claude))
        _ = wire.prompt("hello")
        #expect(wire.receive(Self.toolUse(command)).events == [.toolStarted(id: "t1", name: "Bash", input: shown)])
        let step = wire.receive(Self.request(command))
        #expect(step.messages == [answer])
        #expect(step.events == [.toolFinished(id: "t1", ok: false, detail: refusal.message)])
        // Claude's own report of it, and a late yes, change nothing
        let report = wire.receive(Data(#"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","is_error":true,"content":"refused"}]}}"#.utf8))
        #expect(report.events.isEmpty)
        #expect(wire.answer("r1", with: .allow).messages.isEmpty)
        #expect(Replay.outline(wire.receive(Data(#"{"type":"result","subtype":"success"}"#.utf8)).events) == ["end completed"])

        // asked before the tool was announced, it is still shown, and once
        var early = ClaudeWire(workingFolder: Replay.folder(.claude))
        _ = early.prompt("hello")
        #expect(early.receive(Self.request(command)).events == [.toolStarted(id: "t1", name: "Bash", input: shown), .toolFinished(id: "t1", ok: false, detail: refusal.message)])
        #expect(early.receive(Self.toolUse(command)).events.isEmpty)
    }

    @Test func anOrdinaryCommandStillGetsACard() {
        var wire = ClaudeWire(workingFolder: Replay.folder(.claude))
        _ = wire.prompt("hello")
        _ = wire.receive(Self.toolUse("python3 opener.py"))
        let step = wire.receive(Self.request("python3 opener.py"))
        #expect(step.messages.isEmpty)
        #expect(Replay.outline(step.events) == ["ask Bash: python3 opener.py"])
        #expect(wire.answer("r1", with: .allow).messages.first?["response"]?["response"]?["behavior"] == "allow")
    }

    @Test func aTurnThatBreaksIsAFailureWithAMessage() {
        var wire = ClaudeWire(workingFolder: Replay.folder(.claude))
        _ = wire.prompt("hello")
        let broke = wire.receive(Data(#"{"type":"result","subtype":"error_during_execution","is_error":true}"#.utf8))
        #expect(Replay.outline(broke.events) == ["error Claude could not finish this turn (error during execution).", "end failed"])
        _ = wire.prompt("hello")
        let refused = wire.receive(Data(#"{"type":"result","subtype":"success","is_error":true,"result":"Not logged in."}"#.utf8))
        #expect(Replay.outline(refused.events) == ["error Not logged in.", "end failed"])
    }

    @Test func aProcessThatDiesMidTurnClosesWhatWasOpen() {
        var wire = ClaudeWire(workingFolder: Replay.folder(.claude))
        _ = wire.prompt("hello")
        _ = wire.receive(Data(#"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"ls /recording/claude/work/designs"}}]}}"#.utf8))
        let asked = wire.receive(Data(#"{"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"ls /recording/claude/work/designs"}}}"#.utf8))
        #expect(asked.events == [.permission(PermissionRequest(id: "r1", tool: "Bash", summary: "ls ./designs", input: ["command": "ls ./designs"]))])
        let ended = wire.processEnded("Claude stopped.")
        #expect(ended.events == [
            .error(AgentFailure(message: "Claude stopped.", sessionEnded: true)),
            .toolFinished(id: "t1", ok: false, detail: "The turn ended before this finished."), .permissionWithdrawn(id: "r1"), .turnFinished(TurnResult(status: .failed)),
        ])
    }

    /// "Stopped." is for the person's own Stop. A tool Claude never closed in a turn that ended
    /// well is no failure.
    @Test func aToolLeftOpenIsMarkedByHowItsTurnEnded() {
        func ending(_ result: String, stop: Bool = false) -> [AgentEvent] {
            var wire = ClaudeWire(workingFolder: Replay.folder(.claude))
            _ = wire.prompt("hello")
            _ = wire.receive(Data(#"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"ls"}}]}}"#.utf8))
            if stop { _ = wire.cancel() }
            return wire.receive(Data(result.utf8)).events.filter { if case .toolFinished = $0 { true } else { false } }
        }
        #expect(ending(#"{"type":"result","subtype":"success","is_error":false,"result":"Done."}"#)
            == [.toolFinished(id: "t1", ok: true, detail: "The agent finished its turn without saying how this ended.")])
        #expect(ending(#"{"type":"result","subtype":"error_during_execution","is_error":true}"#, stop: true)
            == [.toolFinished(id: "t1", ok: false, detail: "Stopped.")])
        #expect(ending(#"{"type":"result","subtype":"error_during_execution","is_error":true}"#)
            == [.toolFinished(id: "t1", ok: false, detail: "The turn ended before this finished.")])
    }

    @Test func theArgumentsAreTheRecordingsWithMoreDenied() {
        let arguments = ClaudeWire.arguments(
            workingFolder: URL(filePath: "/recording/claude/work"), instructions: URL(filePath: "/recording/claude/work/CLAUDE.md"),
            mcpConfig: URL(filePath: "/tmp/mcp.json"), toolNames: AgentTools.all.map(AgentTools.qualifiedName), resume: "abc", model: nil)
        #expect(arguments == [
            "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
            "--permission-prompt-tool", "stdio",
            // recorded with the folder's own settings, which Claude could write itself
            "--setting-sources", "", "--append-system-prompt-file", "/recording/claude/work/CLAUDE.md", "--system-prompt-snapshot", "off",
            "--mcp-config", "/tmp/mcp.json", "--strict-mcp-config",
            "--allowedTools", "Read",
            // recorded as "Edit" and "Write", which allowed any file anywhere
            "Edit(//recording/claude/work/**)", "Glob", "Grep", "TodoWrite", "ToolSearch",
            "mcp__3dpo__3dpo_build", "mcp__3dpo__3dpo_slice", "mcp__3dpo__build123d_help",
            // the app's own tools for imported models, offered since
            "mcp__3dpo__3dpo_measure", "mcp__3dpo__3dpo_scale", "mcp__3dpo__3dpo_add_base", "mcp__3dpo__3dpo_fit_to",
            // and tracing a picture
            "mcp__3dpo__3dpo_trace",
            "--disallowedTools", "Bash(git *)", "Bash(*3dpo send*)", "Bash(open *)", "Bash(*bambu-connect*)", "WebFetch", "WebSearch",
            // not in the recording: refused more since
            "Bash(/usr/bin/open *)", "Bash(osascript *)", "Bash(/usr/bin/osascript *)", "Bash(xdg-open *)", "Bash(*-m webbrowser*)",
            "Bash(*threedpo.cli send*)", "Bash(*-m threedpo send*)", "Bash(*bambustudioopen:*)",
            "Edit(//recording/claude/work/.claude/**)",
            "--resume", "abc",
        ])
    }

    @Test func pathsInTheWorkingFolderAreShownFromHere() {
        let folder = FolderPaths(URL(filePath: "/recording/claude/work"))
        #expect(folder.shortened("/recording/claude/work/designs/block/part.py") == "./designs/block/part.py")
        #expect(folder.shortened("cd /recording/claude/work && ls") == "cd . && ls")
        #expect(folder.shortened("/recording/claude/workshop/x and /recording/claude/work") == "/recording/claude/workshop/x and .")
        #expect(folder.shortened(["a": ["/recording/claude/work/x"]]) == ["a": ["./x"]])
    }
}
