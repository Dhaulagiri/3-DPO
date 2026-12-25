import Core
import Foundation
import Synchronization

/// Answers the agent's messages. Tool calls run on threads of their own, so that the agent can
/// still ask other things, or cancel, while a slice takes its minutes.
final class RelayServer: Sendable {
    /// Used when the agent does not say which version of the protocol it speaks.
    static let protocolVersion = "2025-06-18"

    private let channel: AppChannel
    private let write: Mutex<@Sendable (Data) -> Void>
    private let calls = Mutex<[JSONValue: AppCall]>([:])

    /// `write` gets each reply as one whole line, one at a time.
    init(channel: AppChannel, write: @escaping @Sendable (Data) -> Void) {
        self.channel = channel
        self.write = Mutex(write)
    }

    func receive(_ line: Data) {
        guard let message = try? JSONValue(data: line), let method = message["method"]?.stringValue else { return }
        let parameters = message["params"]
        guard let id = message["id"], id != .null else {
            // Notifications get no answer. Hanging up is what tells the app to stop a call.
            if method == "notifications/cancelled", let cancelled = parameters?["requestId"] {
                calls.withLock { $0.removeValue(forKey: cancelled) }?.cancel()
            }
            return
        }
        switch method {
        case "initialize":
            reply(to: id, [
                "protocolVersion": parameters?["protocolVersion"] ?? .string(Self.protocolVersion),
                "capabilities": ["tools": [:]],
                "serverInfo": ["name": .string(AgentTools.serverName), "version": "1"],
            ])
        case "tools/list":
            reply(to: id, ["tools": .array(AgentTools.all.map {
                ["name": .string($0.name), "description": .string($0.description), "inputSchema": $0.inputSchema]
            })])
        case "tools/call":
            call(id, tool: parameters?["name"]?.stringValue ?? "", arguments: parameters?["arguments"] ?? [:])
        default:
            // Claude opens with a request of its own and will not go on without an answer, so
            // anything unknown gets an empty one. That is also the right answer to a ping.
            reply(to: id, [:])
        }
    }

    private func call(_ id: JSONValue, tool: String, arguments: JSONValue) {
        let call = AppCall()
        calls.withLock { $0[id] = call }
        Thread.detachNewThread { [self] in
            let result = channel.call(call, tool: tool, arguments: arguments)
            // A cancelled call is no longer in the list, and is not answered.
            guard calls.withLock({ $0.removeValue(forKey: id) }) != nil else { return }
            reply(to: id, ["isError": .bool(result.isError), "content": [["type": "text", "text": .string(result.text)]]])
        }
    }

    private func reply(to id: JSONValue, _ result: JSONValue) {
        guard let line = try? JSONValue.object(["jsonrpc": "2.0", "id": id, "result": result]).data() else { return }
        write.withLock { $0(line + Data("\n".utf8)) }
    }
}
