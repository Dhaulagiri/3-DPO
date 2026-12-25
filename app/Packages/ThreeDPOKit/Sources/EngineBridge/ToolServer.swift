import Core
import Darwin
import Foundation
import Synchronization

/// The app's end of the tools it offers an agent. The agent starts the relay (`ToolRelay`) as its
/// tool server, the relay sends each call here, and the design's `AgentToolHandler` answers it.
///
/// The channel is a Unix socket in a new folder that only this user can open, next to a file with
/// a random token. One connection carries one call: a line `{"token", "tool", "arguments"}` one
/// way and a `ToolResult` line back. If the relay hangs up first, the call's task is cancelled.
///
/// Three things have to hold before a call is passed on. The caller runs as this user; it is this
/// design's agent or was started by it; and it knows the token. The first keeps other users out
/// even if the folder were open, and the second keeps out this user's other programs, the agents
/// of other open designs among them, which could all read the token file.
///
/// Make one per open document, and `stop()` it when the document closes. It refuses every call
/// until `answer(onlyAgent:)` has said which process the agent is.
public final class ToolServer: Sendable {
    public enum StartError: LocalizedError, Equatable {
        case relayMissing(lookedIn: String)
        case channel(String)

        public var errorDescription: String? {
            switch self {
            case .relayMissing(let place): "The helper that gives the agent its tools was not found. Looked in \(place)."
            case .channel(let problem): "The channel for the agent's tools could not be opened: \(problem)."
            }
        }
    }

    /// The relay as it is installed: next to the app's own executable.
    public static var bundledRelay: URL {
        (Bundle.main.executableURL ?? Bundle.main.bundleURL).deletingLastPathComponent()
            .appending(component: ToolRelayCommand.executableName)
    }

    /// How an agent starts the relay for this server. It holds no secret, so it may appear in a
    /// process list: the token is in the folder it names.
    public let command: ToolRelayCommand

    // The names ToolRelay looks for in the folder. The two modules share only Core.
    private static let socketName = "socket"
    private static let tokenName = "token"
    private static let longestRequest = 1 << 20

    private let folder: URL
    private let token: String
    private let handler: any AgentToolHandler
    private struct State {
        var listener: (any DispatchSourceRead)?
        var connections: Set<Int32> = []
        var stopped = false
        /// This design's agent, once one has started.
        var agent: pid_t?
    }
    private let state = Mutex(State())

    /// Opens the channel and starts answering.
    public init(handler: any AgentToolHandler, relay: URL = ToolServer.bundledRelay) throws {
        guard FileManager.default.isExecutableFile(atPath: relay.path) else {
            throw StartError.relayMissing(lookedIn: abbreviatingHome(relay.path))
        }
        self.handler = handler
        token = (0..<4).map { _ in String(format: "%016llx", UInt64.random(in: .min ... .max)) }.joined()

        // mkdtemp makes the folder for this user alone and fails if the name is taken.
        var template = Array(FileManager.default.temporaryDirectory.appending(component: "3dpo-tools-XXXXXX").path.utf8CString)
        guard mkdtemp(&template) != nil else { throw StartError.channel(Self.lastError) }
        folder = URL(filePath: String(decoding: template.dropLast().map { UInt8(bitPattern: $0) }, as: UTF8.self))
        command = ToolRelayCommand(executable: relay, arguments: [folder.path])

        do {
            let tokenFile = folder.appending(component: Self.tokenName)
            guard FileManager.default.createFile(atPath: tokenFile.path, contents: Data(token.utf8), attributes: [.posixPermissions: 0o600]) else {
                throw StartError.channel("the token could not be written")
            }
            try listen(at: folder.appending(component: Self.socketName).path)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    deinit { stop() }

    /// Answers the agent with this process id and what it starts from now on, and no other process.
    /// The process must be a child of this one, as an agent of the app's is.
    public func answer(onlyAgent agent: pid_t) {
        state.withLock { $0.agent = agent }
    }

    /// The process whose calls are answered.
    var agent: pid_t? { state.withLock { $0.agent } }

    /// Closes the channel. Calls in progress are cancelled and get no answer.
    public func stop() {
        let listener = state.withLock { state in
            state.stopped = true
            for connection in state.connections { shutdown(connection, SHUT_RDWR) }
            defer { state.listener = nil }
            return state.listener
        }
        listener?.cancel()
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: listening

    private func listen(at path: String) throws {
        let socket = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard socket >= 0 else { throw StartError.channel(Self.lastError) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let fits = withUnsafeMutableBytes(of: &address.sun_path) { target in
            guard path.utf8.count < target.count else { return false }
            target.copyBytes(from: path.utf8)
            return true
        }
        let bound = fits && withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        } == 0
        guard bound, chmod(path, 0o600) == 0, Darwin.listen(socket, 16) == 0 else {
            let problem = fits ? Self.lastError : "the temporary folder's path is too long"
            close(socket)
            throw StartError.channel(problem)
        }
        _ = fcntl(socket, F_SETFD, FD_CLOEXEC)
        _ = fcntl(socket, F_SETFL, O_NONBLOCK)

        let source = DispatchSource.makeReadSource(fileDescriptor: socket, queue: .global())
        source.setEventHandler { [weak self] in
            while true {
                let connection = accept(socket, nil, nil)
                guard connection >= 0 else { return }
                guard let self, self.add(connection) else {
                    close(connection)
                    continue
                }
                // A thread of its own, because it waits for the relay to hang up while the call runs.
                Thread.detachNewThread { self.serve(connection) }
            }
        }
        source.setCancelHandler { close(socket) }
        state.withLock { $0.listener = source }
        source.resume()
    }

    private func add(_ connection: Int32) -> Bool {
        state.withLock { state in
            guard !state.stopped else { return false }
            state.connections.insert(connection)
            return true
        }
    }

    // MARK: one call

    private struct Request: Decodable {
        var token: String
        var tool: String
        var arguments: JSONValue?
    }

    private func serve(_ connection: Int32) {
        defer {
            state.withLock { state in
                state.connections.remove(connection)
                close(connection)
            }
        }
        var on: Int32 = 1
        setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(connection, F_SETFD, FD_CLOEXEC)
        // An accepted socket inherits the listener's non-blocking mode.
        _ = fcntl(connection, F_SETFL, 0)

        guard let agent, Self.caller(on: connection, descendsFrom: agent) else {
            return Self.send(ToolResult(isError: true, text: "Refused: this design's agent did not start this program."), to: connection)
        }
        var patience = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(connection, SOL_SOCKET, SO_RCVTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
        guard let line = Self.readLine(from: connection),
              let request = try? JSONDecoder().decode(Request.self, from: line), request.token == token else {
            return Self.send(ToolResult(isError: true, text: "Refused: the call did not carry this design's token."), to: connection)
        }
        guard AgentTools.all.contains(where: { $0.name == request.tool }) else {
            return Self.send(ToolResult(isError: true, text: "3-DPO has no tool named \(request.tool)."), to: connection)
        }

        let finished = DispatchSemaphore(value: 0)
        let call = Task { [handler] in
            let result = await handler.call(tool: request.tool, arguments: request.arguments ?? [:])
            DispatchQueue.global().async {
                Self.send(result, to: connection)
                // Ends the wait below. What was sent still arrives.
                shutdown(connection, SHUT_RDWR)
                finished.signal()
            }
        }
        patience.tv_sec = 0
        setsockopt(connection, SOL_SOCKET, SO_RCVTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
        var byte: UInt8 = 0
        while true {
            let count = read(connection, &byte, 1)
            if count == 0 || (count < 0 && errno != EINTR) { break }
        }
        call.cancel()
        finished.wait()
    }

    /// Reads up to a line break. `nil` if the other side stops first, takes too long or sends too much.
    private static func readLine(from connection: Int32) -> Data? {
        var line = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while line.count < longestRequest {
            let count = read(connection, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return nil }
            if let end = buffer[..<count].firstIndex(of: 0x0A) { return line + buffer[..<end] }
            line.append(contentsOf: buffer[..<count])
        }
        return nil
    }

    private static func send(_ result: ToolResult, to connection: Int32) {
        guard let line = try? JSONEncoder().encode(result) + Data("\n".utf8) else { return }
        line.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let count = write(connection, bytes.baseAddress! + sent, bytes.count - sent)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return }
                sent += count
            }
        }
    }

    // MARK: who is calling

    /// Whether the process at the other end runs as this user and is `agent` or descends from it.
    private static func caller(on connection: Int32, descendsFrom agent: pid_t) -> Bool {
        var (user, group) = (uid_t.max, gid_t.max)
        guard getpeereid(connection, &user, &group) == 0, user == geteuid() else { return false }
        var caller: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(connection, SOL_LOCAL, LOCAL_PEERPID, &caller, &size) == 0 else { return false }
        // Process 1 adopts a process whose parent has ended, so the climb ends there at the latest.
        while caller > 1 {
            if caller == agent { return true }
            guard let parent = parent(of: caller), parent != caller else { return false }
            caller = parent
        }
        return false
    }

    private static func parent(of process: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(process, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return pid_t(info.pbi_ppid)
    }

    private static var lastError: String { String(cString: strerror(errno)) }
}
