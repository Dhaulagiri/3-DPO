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
    /// Tools that only read, which Claude may use anywhere.
    static let reading: Set = ["Read", "Glob", "Grep", "TodoWrite", "ToolSearch"]

    static func claude() -> [String] {
        ClaudeWire.arguments(workingFolder: folder, instructions: nil, mcpConfig: nil, toolNames: appTools, resume: nil, model: nil)
    }

    static func values(of flag: String, in arguments: [String]) -> [String] {
        Array(arguments.drop { $0 != flag }.dropFirst().prefix { !$0.hasPrefix("--") })
    }

    @Test func claudeChangesFilesUnaskedOnlyInTheWorkingFolder() {
        let unasked = Self.values(of: "--allowedTools", in: Self.claude()).filter { !Self.reading.contains($0) && !Self.appTools.contains($0) }
        #expect(!unasked.isEmpty)
        for rule in unasked {
            #expect(rule.hasPrefix("Edit(//nowhere/work/"), "\(rule) is used without a card outside the working folder")
        }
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
