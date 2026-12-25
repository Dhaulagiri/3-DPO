import Core
import Foundation

/// An agent as far as the relay can tell: starts it as its tool server and speaks to it in lines.
final class RelayClient {
    struct Ended: Error {}

    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var lines: AsyncLineSequence<FileHandle.AsyncBytes>.AsyncIterator
    private var lastID = 0

    /// The relay as the package builds it, next to the test bundle.
    static let relay: URL = {
        final class Here {}
        return Bundle(for: Here.self).bundleURL.deletingLastPathComponent().appending(component: ToolRelayCommand.executableName)
    }()

    init(_ command: ToolRelayCommand) throws {
        process.executableURL = command.executable
        process.arguments = command.arguments
        process.environment = command.environment
        process.standardInput = input
        process.standardOutput = output
        lines = output.fileHandleForReading.bytes.lines.makeAsyncIterator()
        try process.run()
    }

    var processID: pid_t { process.processIdentifier }

    func send(_ message: JSONValue) throws {
        try input.fileHandleForWriting.write(contentsOf: message.data() + Data("\n".utf8))
    }

    /// Sends a request without waiting for its answer. Returns its id.
    @discardableResult
    func ask(_ method: String, _ parameters: JSONValue = [:]) throws -> JSONValue {
        lastID += 1
        try send(["jsonrpc": "2.0", "id": .number(Double(lastID)), "method": .string(method), "params": parameters])
        return .number(Double(lastID))
    }

    func nextReply() async throws -> JSONValue {
        guard let line = try await lines.next() else { throw Ended() }
        return try JSONValue(data: Data(line.utf8))
    }

    func request(_ method: String, _ parameters: JSONValue = [:]) async throws -> JSONValue {
        let id = try ask(method, parameters)
        let reply = try await nextReply()
        guard reply["id"] == id, let result = reply["result"] else { throw Ended() }
        return result
    }

    func callTool(_ name: String, _ arguments: JSONValue = [:]) async throws -> ToolResult {
        Self.toolResult(try await request("tools/call", ["name": .string(name), "arguments": arguments]))
    }

    static func toolResult(_ result: JSONValue) -> ToolResult {
        ToolResult(isError: result["isError"]?.boolValue ?? false, text: result["content"]?.arrayValue?.first?["text"]?.stringValue ?? "")
    }

    /// Closes the relay's input, as an agent that ends does, and waits for it to go.
    func close() {
        try? input.fileHandleForWriting.close()
        process.waitUntilExit()
    }
}
