@testable import AgentKit
import Core
import Foundation
import TestSupport
import Testing

/// What an agent may do without a card, said once for both agents. A new tool or flag that lets
/// an agent act unasked outside the design's working folder fails here, whichever file adds it.
@Suite struct AgentPolicy {
    static let folder = URL(filePath: "/nowhere/work")
    static let appTools = ["mcp__3dpo__3dpo_build"]
    /// Tools that touch no file, which Claude may use unasked.
    static let fileless: Set = ["TodoWrite", "ToolSearch"]

    static func claude() -> [String] {
        ClaudeWire.arguments(workingFolder: folder, instructions: nil, mcpConfig: nil, toolNames: appTools, resume: nil, model: nil)
    }

    static func values(of flag: String, in arguments: [String]) -> [String] {
        Array(arguments.drop { $0 != flag }.dropFirst().prefix { !$0.hasPrefix("--") })
    }

    @Test func claudeReadsAndChangesFilesUnaskedOnlyInTheWorkingFolder() {
        let unasked = Self.values(of: "--allowedTools", in: Self.claude()).filter { !Self.fileless.contains($0) && !Self.appTools.contains($0) }
        #expect(unasked.contains { $0.hasPrefix("Read(") } && unasked.contains { $0.hasPrefix("Edit(") })
        for rule in unasked {
            #expect(rule.hasPrefix("Edit(//nowhere/work/") || rule.hasPrefix("Read(//nowhere/work/"), "\(rule) is used without a card outside the working folder")
        }
    }

    /// A read elsewhere on the Mac is refused by the app, without a card for the user to judge.
    @Test func claudeIsRefusedReadsOutsideTheWorkingFolder() {
        let folder = FolderPaths(Self.folder)
        func asked(_ tool: String, _ input: JSONValue) -> JSONValue { ["subtype": "can_use_tool", "tool_name": .string(tool), "input": input] }
        #expect(ReadRefusal(asked("Grep", ["pattern": "def solid", "path": "/"]), folder: folder) != nil)
        #expect(ReadRefusal(asked("Read", ["file_path": "~/Documents/notes.txt"]), folder: folder) != nil)
        #expect(ReadRefusal(asked("Glob", ["pattern": "*.py", "path": "../elsewhere"]), folder: folder) != nil)
        #expect(ReadRefusal(asked("Read", ["file_path": "/nowhere/workshop/x"]), folder: folder) != nil)
        #expect(ReadRefusal(asked("Read", ["file_path": "/nowhere/work/designs/a/out/preview.png"]), folder: folder) == nil)
        #expect(ReadRefusal(asked("Grep", ["pattern": "x"]), folder: folder) == nil)
        #expect(ReadRefusal(asked("Edit", ["file_path": "/elsewhere/x"]), folder: folder) == nil, "a change elsewhere is still asked about")
    }

    @Test func claudeCannotGiveItselfPermissions() {
        let arguments = Self.claude()
        #expect(Self.values(of: "--disallowedTools", in: arguments).contains("Edit(//nowhere/work/.claude/**)"))
        // Settings Claude finds by itself could allow anything; it reads none.
        #expect(arguments.firstIndex(of: "--setting-sources").map { arguments[$0 + 1] } == "")
        #expect(arguments.filter { $0 == "--setting-sources" }.count == 1)
        for unsafe in ["--dangerously-skip-permissions", "--allow-dangerously-skip-permissions", "--permission-mode", "--add-dir", "--settings"] {
            #expect(!arguments.contains(unsafe), "\(unsafe) would let Claude act without a card")
        }
    }

    /// A shell command's card asks the user to judge code they cannot read. The app's tools do
    /// what a design needs, so Claude is given no shell to ask with.
    @Test func claudeHasNoShell() {
        let refused = Self.values(of: "--disallowedTools", in: Self.claude())
        for shell in ["Bash", "Monitor"] { #expect(refused.contains(shell), "\(shell) would show the user a command to judge") }
    }

    /// Starts a Codex wire and returns what it asks Codex to start a conversation with.
    static func codexStart(_ wire: inout CodexWire) throws -> JSONValue {
        let initialize = try #require(wire.open().messages.first?["id"]?.intValue)
        let answer = try JSONValue.object(["id": .number(Double(initialize)), "result": [:]]).data()
        return try #require(wire.receive(answer).messages.first { $0["method"] == "thread/start" })
    }

    @Test func codexAsksTheUserBeforeLeavingTheWorkingFolder() throws {
        var wire = CodexWire(.init(workingFolder: Self.folder))
        let start = try Self.codexStart(&wire)
        #expect(start["params"]?["cwd"] == "/nowhere/work")
        #expect(start["params"]?["approvalPolicy"] == "on-request")
        #expect(start["params"]?["approvalsReviewer"] == "user")
        // A sandbox named here would take the place of the limits in Codex's home, and Codex's own
        // `workspace-write` lets a command read the whole disk and write to the temporary folders.
        #expect(start["params"]?["sandbox"] == nil)
    }

    /// The lines of one table of Codex's settings, as `key = value`.
    static func table(_ name: String, in settings: String) -> [String: String] {
        let lines = settings.split(separator: "\n").drop { $0 != "[\(name)]" }.dropFirst().prefix { !$0.hasPrefix("[") }
        return Dictionary(uniqueKeysWithValues: lines.filter { !$0.hasPrefix("#") }.compactMap { line in
            let parts = line.split(separator: " = ", maxSplits: 1).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
            return parts.count == 2 ? (parts[0], parts[1]) : nil
        })
    }

    @Test(arguments: [CodexHome.Access.signIn, .apiKey])
    func codexCommandsReadAndChangeOnlyTheWorkingFolder(access: CodexHome.Access) {
        let settings = CodexHome.settings(for: access, program: URL(filePath: "/somewhere/bin/codex"))
        #expect(settings.contains("\ndefault_permissions = \"design\"\n"))
        #expect(Self.table("permissions.design", in: settings)["extends"] == ":workspace", "the working folder is what Codex calls the workspace")
        // The whole disk is closed, and what is opened again is listed here. A new line fails.
        #expect(Self.table("permissions.design.filesystem", in: settings) == [
            ":root": "deny", ":minimal": "read", ":tmpdir": "write", ":slash_tmp": "deny", "/somewhere/bin": "read",
        ])
        #expect(Self.table("permissions.design.network", in: settings) == ["enabled": "false"])
        // Either of these would put Codex's older, looser sandbox in place of the limits.
        for older in ["sandbox_mode", "sandbox_workspace_write"] { #expect(!settings.contains(older)) }
    }

    /// Codex says which limits a conversation got. An older Codex ignores the ones in its home and
    /// a newer one may read them differently, and either would then run commands under its own.
    @Test func codexIsNotStartedUnlessItTookTheLimits() throws {
        func started(saying limits: JSONValue) throws -> WireStep {
            var wire = CodexWire(.init(workingFolder: Self.folder))
            let id = try #require(try Self.codexStart(&wire)["id"])
            // As codex-cli 0.180.0 answers, in the parts the wire reads.
            let answer: JSONValue = ["id": id, "result": ["thread": ["id": "t"], "model": "m", "activePermissionProfile": limits]]
            return wire.receive(try answer.data())
        }
        let taken = try started(saying: ["id": "design", "extends": ":workspace"])
        #expect(taken.start == .ready)
        #expect(taken.events == [.sessionStarted(id: "t", model: "m")])
        for other: JSONValue in [nil, ["id": ":workspace", "extends": nil], ["id": ":danger-full-access"]] {
            let refused = try started(saying: other)
            guard case .failed(let failure) = refused.start else {
                Issue.record("Codex was started with the limits \(other)")
                continue
            }
            #expect(failure.sessionEnded && failure.message.hasPrefix("Codex did not take the limits 3-DPO sets"))
            #expect(refused.events.isEmpty)
        }
    }
}
