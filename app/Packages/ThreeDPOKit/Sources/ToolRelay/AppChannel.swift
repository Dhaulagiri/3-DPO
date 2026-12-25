import Core
import Darwin
import Foundation
import Synchronization

/// The relay's end of the private channel to the app. `EngineBridge.ToolServer` is the other end
/// and describes it: a folder with a `socket` and a `token`, and one connection per call.
struct AppChannel: Sendable {
    let folder: URL

    /// Passes one tool call to the app and waits for its answer, however long that takes.
    func call(_ call: AppCall, tool: String, arguments: JSONValue) -> ToolResult {
        guard let token = try? String(contentsOf: folder.appending(component: "token"), encoding: .utf8),
              let connection = connect() else {
            return ToolResult(isError: true, text: "3-DPO is not there to answer: the app has quit or the design was closed.")
        }
        guard call.begin(connection) else { return ToolResult(isError: true, text: "The call was cancelled.") }
        defer { call.end() }
        let request = JSONValue.object(["token": .string(token), "tool": .string(tool), "arguments": arguments])
        guard let line = try? request.data() + Data("\n".utf8) else {
            return ToolResult(isError: true, text: "The call could not be written as JSON.")
        }
        // If the app refuses it answers without reading everything, so a failed write is not the end.
        send(line, to: connection)
        guard let answer = try? JSONDecoder().decode(ToolResult.self, from: readAll(from: connection)) else {
            return ToolResult(isError: true, text: "3-DPO closed the connection before it answered.")
        }
        return answer
    }

    private func connect() -> Int32? {
        let socket = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard socket >= 0 else { return nil }
        var on: Int32 = 1
        setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = folder.appending(component: "socket").path
        let fits = withUnsafeMutableBytes(of: &address.sun_path) { target in
            guard path.utf8.count < target.count else { return false }
            target.copyBytes(from: path.utf8)
            return true
        }
        let connected = fits && withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(socket, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        } == 0
        if !connected { close(socket) }
        return connected ? socket : nil
    }

    private func send(_ data: Data, to connection: Int32) {
        data.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let count = write(connection, bytes.baseAddress! + sent, bytes.count - sent)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return }
                sent += count
            }
        }
    }

    private func readAll(from connection: Int32) -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = read(connection, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return data }
            data.append(contentsOf: buffer[..<count])
        }
    }
}

/// A call in progress, which another thread may cancel.
final class AppCall: Sendable {
    private enum State {
        case waiting
        case connected(Int32)
        case over
    }
    private let state = Mutex(State.waiting)

    /// Takes over the connection. False, with the connection closed, if the call was already cancelled.
    func begin(_ connection: Int32) -> Bool {
        state.withLock { state in
            guard case .waiting = state else {
                close(connection)
                return false
            }
            state = .connected(connection)
            return true
        }
    }

    /// Hangs up, which ends the read in `AppChannel.call`.
    func cancel() {
        state.withLock { state in
            if case .connected(let connection) = state {
                shutdown(connection, SHUT_RDWR)
            } else {
                state = .over
            }
        }
    }

    func end() {
        state.withLock { state in
            if case .connected(let connection) = state { close(connection) }
            state = .over
        }
    }
}
