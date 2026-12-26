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

    @Test func codexAsksTheUserBeforeLeavingTheWorkingFolder() throws {
        var wire = CodexWire(.init(workingFolder: Self.folder))
        let initialize = try #require(wire.open().messages.first?["id"]?.intValue)
        let answer = try JSONValue.object(["id": .number(Double(initialize)), "result": [:]]).data()
        let start = try #require(wire.receive(answer).messages.first { $0["method"] == "thread/start" })
        #expect(start["params"]?["sandbox"] == "workspace-write")
        #expect(start["params"]?["approvalPolicy"] == "on-request")
        #expect(start["params"]?["approvalsReviewer"] == "user")
    }
}
