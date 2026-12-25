import Core
import Darwin
import EngineBridge
import Foundation
import Synchronization
import TestSupport
import Testing

/// Answers calls the way a design's session will, over the fake engine. A help call for "wait"
/// goes on until it is cancelled.
private final class Tools: AgentToolHandler {
    let engine: FakeEngine
    let waiting = Atomic(false)
    let cancelled = Atomic(false)

    init(engine: FakeEngine) { self.engine = engine }

    func call(tool: String, arguments: JSONValue) async -> ToolResult {
        do {
            switch tool {
            case AgentTools.build.name:
                guard case .built(let report) = try await engine.fullBuild(BuildOptions(renderPreview: true)) else {
                    return ToolResult(isError: true, text: "does not build")
                }
                return ToolResult(isError: report.checksFailed, text: "built \(report.size.map { Int($0) })")
            case AgentTools.help.name where arguments["name"] == "wait":
                waiting.store(true, ordering: .releasing)
                do { try await Task.sleep(for: .seconds(60)) } catch { cancelled.store(true, ordering: .releasing) }
                return ToolResult(text: "stopped waiting")
            case AgentTools.help.name:
                return ToolResult(text: try await engine.help(for: arguments["name"]?.stringValue ?? ""))
            default:
                return ToolResult(isError: true, text: "not in this test")
            }
        } catch {
            return ToolResult(isError: true, text: error.localizedDescription)
        }
    }
}

private func eventually(_ condition: () -> Bool) async throws -> Bool {
    for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
    return condition()
}

@Suite struct ToolRelayTests {
    /// Runs a test with a tool server and a relay started from its command.
    private func withRelay(_ test: (RelayClient, ToolServer, Tools) async throws -> Void) async throws {
        let folder = try Fixtures.temporaryFolder("tool-relay")
        defer { try? FileManager.default.removeItem(at: folder) }
        let design = DesignLocation(workingFolder: folder, name: "tray")
        try FileManager.default.createDirectory(at: design.folder, withIntermediateDirectories: true)
        try "LENGTH = 100\nWIDTH = 60\nHEIGHT = 25\n".write(to: design.script, atomically: true, encoding: .utf8)
        let tools = Tools(engine: FakeEngine(design: design))
        let server = try ToolServer(handler: tools, relay: RelayClient.relay)
        defer { server.stop() }
        let client = try RelayClient(server.command)
        defer { client.close() }
        server.answer(onlyAgent: client.processID)
        try await test(client, server, tools)
    }

    @Test func anAgentListsTheToolsAndGetsABuildBack() async throws {
        try await withRelay { client, _, tools in
            let hello = try await client.request("initialize", ["protocolVersion": "2025-11-25", "capabilities": [:]])
            #expect(hello["protocolVersion"] == "2025-11-25")
            #expect(hello["capabilities"]?["tools"] != nil)
            try client.send(["jsonrpc": "2.0", "method": "notifications/initialized"])

            let listed = try await client.request("tools/list")["tools"]?.arrayValue ?? []
            #expect(listed.map { $0["name"]?.stringValue } == AgentTools.all.map(\.name))
            #expect(listed.map { $0["inputSchema"] } == AgentTools.all.map(\.inputSchema))

            let built = try await client.callTool("3dpo_build")
            #expect(built == ToolResult(text: "built [100, 60, 25]"))
            let help = try await client.callTool("build123d_help", ["name": "Box"])
            #expect(help.text.hasPrefix("Help on Box"))
            #expect(await tools.engine.calls == ["full", "help"])
        }
    }

    @Test func requestsItDoesNotKnowGetAnEmptyAnswer() async throws {
        try await withRelay { client, _, _ in
            // Claude's first message
            let discovered = try await client.request("server/discover")
            #expect(discovered == [:])
            // a string id comes back as it was, and what is not a request is passed over
            try client.send(["note": "no method"])
            try client.send(["jsonrpc": "2.0", "id": "a-1", "method": "ping"])
            let ping = try await client.nextReply()
            #expect(ping == ["jsonrpc": "2.0", "id": "a-1", "result": [:]])
            let unknown = try await client.callTool("rm")
            #expect(unknown == ToolResult(isError: true, text: "3-DPO has no tool named rm."))
        }
    }

    @Test func itAnswersOtherRequestsDuringACallAndACancelledCallStops() async throws {
        try await withRelay { client, _, tools in
            let call = try client.ask("tools/call", ["name": "build123d_help", "arguments": ["name": "wait"]])
            #expect(try await eventually { tools.waiting.load(ordering: .acquiring) })
            let ping = try await client.request("ping")
            #expect(ping == [:])
            try client.send(["jsonrpc": "2.0", "method": "notifications/cancelled", "params": ["requestId": call]])
            #expect(try await eventually { tools.cancelled.load(ordering: .acquiring) })
            // the next answer is to the next request, not to the cancelled one
            let next = try await client.request("ping")
            #expect(next == [:])
        }
    }

    @Test func theRelayEndsWithTheAgentAndItsCallIsCancelled() async throws {
        try await withRelay { client, _, tools in
            try client.ask("tools/call", ["name": "build123d_help", "arguments": ["name": "wait"]])
            #expect(try await eventually { tools.waiting.load(ordering: .acquiring) })
            client.close()
            #expect(kill(client.processID, 0) == -1)
            #expect(try await eventually { tools.cancelled.load(ordering: .acquiring) })
        }
    }

    @Test func aClosedDesignIsAnErrorTheAgentCanRead() async throws {
        try await withRelay { client, server, tools in
            try client.ask("tools/call", ["name": "build123d_help", "arguments": ["name": "wait"]])
            #expect(try await eventually { tools.waiting.load(ordering: .acquiring) })
            server.stop()
            let interrupted = RelayClient.toolResult(try #require(try await client.nextReply()["result"]))
            #expect(interrupted == ToolResult(isError: true, text: "3-DPO closed the connection before it answered."))
            let late = try await client.callTool("3dpo_build")
            #expect(late.isError)
            #expect(late.text.contains("the app has quit or the design was closed"))
            #expect(!FileManager.default.fileExists(atPath: server.command.arguments[0]))
        }
    }

    // MARK: who may call

    @Test func theChannelIsPrivateToTheUserAndItsCommandHoldsNoSecret() async throws {
        try await withRelay { _, server, _ in
            let folder = try #require(server.command.arguments.first)
            func permissions(_ path: String) throws -> Int? {
                try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
            }
            #expect(try permissions(folder) == 0o700)
            #expect(try permissions(folder + "/token") == 0o600)
            #expect(try permissions(folder + "/socket") == 0o600)
            let token = try String(contentsOfFile: folder + "/token", encoding: .utf8)
            #expect(token.count == 64)
            #expect(!"\(server.command)".contains(token))
        }
    }

    @Test func aCallWithoutTheTokenIsRefused() async throws {
        try await withRelay { client, server, tools in
            try "guess".write(toFile: server.command.arguments[0] + "/token", atomically: true, encoding: .utf8)
            let refused = try await client.callTool("3dpo_build")
            #expect(refused == ToolResult(isError: true, text: "Refused: the call did not carry this design's token."))
            #expect(await tools.engine.calls.isEmpty)
        }
    }

    /// The same user, the right token and the relay itself, but started by something else. A
    /// process whose parent has ended belongs to launchd, as anything started elsewhere does.
    @Test func aProgramTheAppDidNotStartIsRefused() async throws {
        try await withRelay { _, server, tools in
            let folder = server.command.arguments[0]
            let answer = folder + "/answer"
            let request = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"3dpo_build"}}"#
            let shell = Process()
            shell.executableURL = URL(filePath: "/bin/sh")
            // the relay waits until the shell that started it is gone, and ends by itself
            shell.arguments = ["-c", "(sleep 1; { echo \"$1\"; sleep 2; } | \"$2\" \"$3\" > \"$3/answer\") >/dev/null 2>&1 & exit 0", "sh", request, server.command.executable.path, folder]
            try shell.run()
            shell.waitUntilExit()
            #expect(try await eventually { ((try? Data(contentsOf: URL(filePath: answer)))?.count ?? 0) > 0 })
            let reply = try JSONValue(data: Data(contentsOf: URL(filePath: answer)))
            #expect(RelayClient.toolResult(reply["result"] ?? .null) == ToolResult(isError: true, text: "Refused: this design's agent did not start this program."))
            #expect(await tools.engine.calls.isEmpty)
            // let it finish before its folder goes
            try await Task.sleep(for: .seconds(3))
        }
    }

    /// Every agent can read every design's token, so a command run for one design could call
    /// another design's tools with it. The agent here is a shell that starts the relay.
    @Test func anotherDesignsAgentIsRefusedEvenWithTheToken() async throws {
        let refusal = ToolResult(isError: true, text: "Refused: this design's agent did not start this program.")
        try await withRelay { _, server, tools in
            let throughAShell = ToolRelayCommand(
                executable: URL(filePath: "/bin/sh"), arguments: ["-c", "\"$0\" \"$1\"; exit 0", server.command.executable.path] + server.command.arguments)
            let other = try RelayClient(throughAShell)
            defer { other.close() }
            let refused = try await other.callTool("3dpo_build")
            #expect(refused == refusal)
            #expect(await tools.engine.calls.isEmpty)

            // the same program once it is this design's agent, as after a switch of agents
            server.answer(onlyAgent: other.processID)
            let built = try await other.callTool("3dpo_build")
            #expect(built == ToolResult(text: "built [100, 60, 25]"))
        }
    }

    @Test func nobodyIsAnsweredBeforeThereIsAnAgent() async throws {
        let tools = Tools(engine: FakeEngine(design: DesignLocation(workingFolder: URL(filePath: "/nowhere"), name: "tray")))
        let server = try ToolServer(handler: tools, relay: RelayClient.relay)
        defer { server.stop() }
        let client = try RelayClient(server.command)
        defer { client.close() }
        #expect(try await client.callTool("3dpo_build").isError)
        #expect(await tools.engine.calls.isEmpty)
    }

    @Test func aMissingRelayIsSaidAtOnce() throws {
        let tools = Tools(engine: FakeEngine(design: DesignLocation(workingFolder: URL(filePath: "/nowhere"), name: "tray")))
        #expect(throws: ToolServer.StartError.relayMissing(lookedIn: "/nowhere/relay")) {
            try ToolServer(handler: tools, relay: URL(filePath: "/nowhere/relay"))
        }
    }
}
