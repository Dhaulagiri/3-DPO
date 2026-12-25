import Core
@testable import EngineBridge
import Foundation
@testable import Session
import Testing

@Suite @MainActor struct ToolServerTests {
    private struct NoTools: AgentToolHandler {
        func call(tool: String, arguments: JSONValue) async -> ToolResult { ToolResult(isError: true, text: "not in this test") }
    }

    /// A design's tools are for its own agent, so the server has to hear which process that is.
    @Test func theToolServerHearsWhichProcessTheAgentIs() async throws {
        let bench = try Bench("block-claude")
        let server = try ToolServer(handler: NoTools(), relay: URL(filePath: "/usr/bin/true"))
        defer { server.stop() }
        try await bench.settle()
        bench.session.toolServer = server
        try await bench.turn("A block")
        let launch = try #require(bench.launcher.launches.first)
        #expect(launch.toolRelay == server.command)
        #expect(server.agent == nil, "the scripted agent has no process")
        let started = try #require(launch.agentStarted)
        started(4242)
        #expect(server.agent == 4242)
        await bench.session.close()
    }
}
