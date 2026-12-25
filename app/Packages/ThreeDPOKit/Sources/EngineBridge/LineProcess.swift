import Darwin
import Foundation
import Synchronization

/// A child process that writes lines to its standard output.
///
/// It runs in a process group of its own, so that stopping it also stops whatever it started (the
/// worker runs Bambu Studio), and it inherits nothing but its three standard streams, so that a
/// second child cannot hold the first one's input open. It starts as a program does from a
/// terminal, with no signal blocked and none ignored, whatever thread of the app starts it. It is
/// stopped when this object goes away, and it sees the end of its input if the app dies.
final class LineProcess: Sendable {
    private struct State {
        var lines: [Data] = []
        var waiter: CheckedContinuation<Data?, Never>?
        var errorTail = Data()
        /// The write end of its standard input, until closed.
        var input: Int32?
        /// Told to stop, or seen to have ended. No signal is sent after `reaping`.
        var stopping = false
        var reaping = false
        /// Ended, and everything it printed has been read.
        var finished = false
    }

    /// What the reading threads hold, so that they do not keep the process object alive.
    private final class Shared: Sendable {
        let state: Mutex<State>
        init(input: Int32) { state = Mutex(State(input: input)) }
    }

    private static let errorTailLength = 4000

    let pid: pid_t
    private let shared: Shared

    init(executable: URL, arguments: [String], environment: [String: String], workingFolder: URL) throws {
        var pipes: [[Int32]] = []
        do {
            for _ in 0..<3 {
                var ends: [Int32] = [-1, -1]
                guard pipe(&ends) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EMFILE) }
                pipes.append(ends)
                for end in ends { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
            }
            pid = try Self.spawn(executable, arguments, environment, in: workingFolder, streams: [pipes[0][0], pipes[1][1], pipes[2][1]])
        } catch {
            pipes.joined().forEach { close($0) }
            throw error
        }
        [pipes[0][0], pipes[1][1], pipes[2][1]].forEach { close($0) }
        // Writing to a process that has died is an error to handle, not a signal that ends the app.
        _ = fcntl(pipes[0][1], F_SETNOSIGPIPE, 1)

        let shared = Shared(input: pipes[0][1])
        self.shared = shared
        let (output, errors, pid) = (pipes[1][0], pipes[2][0], pid)
        let readers = DispatchGroup()
        readers.enter()
        Thread.detachNewThread {
            Self.readLines(from: output, into: shared)
            readers.leave()
        }
        readers.enter()
        Thread.detachNewThread {
            Self.readErrors(from: errors, into: shared)
            readers.leave()
        }
        Thread.detachNewThread { Self.waitForEnd(of: pid, readers: readers, shared) }
    }

    deinit { terminate() }

    /// False once the process has ended or been told to.
    var isUsable: Bool { shared.state.withLock { !$0.stopping } }

    /// The end of what it wrote to standard error.
    var errorTail: String {
        String(decoding: shared.state.withLock { $0.errorTail }, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The next line of output, or `nil` once the process has ended. One caller at a time.
    func nextLine() async -> Data? {
        await withCheckedContinuation { continuation in
            let ready: Data?? = shared.state.withLock { state in
                if !state.lines.isEmpty { return .some(state.lines.removeFirst()) }
                if state.finished { return .some(nil) }
                state.waiter = continuation
                return nil
            }
            if let ready { continuation.resume(returning: ready) }
        }
    }

    /// Writes to its standard input. False if the process is no longer there to read it.
    @discardableResult
    func write(_ data: Data) -> Bool {
        shared.state.withLock { state in
            guard let input = state.input else { return false }
            return data.withUnsafeBytes { bytes in
                var sent = 0
                while sent < bytes.count {
                    let count = Darwin.write(input, bytes.baseAddress! + sent, bytes.count - sent)
                    if count < 0 {
                        if errno == EINTR { continue }
                        return false
                    }
                    sent += count
                }
                return true
            }
        }
    }

    func closeInput() { Self.closeInput(shared) }

    /// Kills the process and everything it started.
    func terminate() {
        shared.state.withLock { state in
            state.stopping = true
            if !state.reaping { kill(-pid, SIGKILL) }
        }
    }

    // MARK: inside

    private static func spawn(
        _ executable: URL, _ arguments: [String], _ environment: [String: String], in folder: URL, streams: [Int32]
    ) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        for (target, stream) in streams.enumerated() { posix_spawn_file_actions_adddup2(&actions, stream, Int32(target)) }
        posix_spawn_file_actions_addchdir(&actions, folder.path)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // The threads tasks run on have nearly every signal blocked, and a child takes over the
        // blocks of the thread that started it.
        var none = sigset_t()
        var all = sigset_t()
        sigemptyset(&none)
        sigfillset(&all)
        posix_spawnattr_setsigmask(&attributes, &none)
        posix_spawnattr_setsigdefault(&attributes, &all)
        posix_spawnattr_setflags(&attributes, Int16(
            POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))
        posix_spawnattr_setpgroup(&attributes, 0)

        var argv = ([executable.path] + arguments).map { strdup($0) }
        argv.append(nil)
        defer { argv.forEach { free($0) } }
        var envp = environment.map { strdup("\($0.key)=\($0.value)") }
        envp.append(nil)
        defer { envp.forEach { free($0) } }
        var pid: pid_t = 0
        let result = posix_spawn(&pid, executable.path, &actions, &attributes, argv, envp)
        guard result == 0 else { throw POSIXError(.init(rawValue: result) ?? .EINVAL) }
        return pid
    }

    /// Reads until the stream ends, then closes it.
    private static func read(_ stream: Int32, _ receive: (UnsafeRawBufferPointer) -> Void) {
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 65536, alignment: 1)
        defer {
            buffer.deallocate()
            close(stream)
        }
        while true {
            let count = Darwin.read(stream, buffer.baseAddress!, buffer.count)
            if count > 0 {
                receive(UnsafeRawBufferPointer(rebasing: buffer[..<count]))
            } else if count == 0 || errno != EINTR {
                return
            }
        }
    }

    private static func readLines(from stream: Int32, into shared: Shared) {
        var pending = Data()
        read(stream) { bytes in
            var rest = bytes[...]
            while let end = rest.firstIndex(of: 0x0A) {
                pending.append(contentsOf: rest[..<end])
                rest = rest[(end + 1)...]
                let line = pending
                pending = Data()
                if !line.isEmpty { deliver(line, to: shared) }
            }
            pending.append(contentsOf: rest)
        }
    }

    private static func deliver(_ line: Data, to shared: Shared) {
        let waiter = shared.state.withLock { state in
            let waiter = state.waiter
            state.waiter = nil
            if waiter == nil { state.lines.append(line) }
            return waiter
        }
        waiter?.resume(returning: line)
    }

    private static func readErrors(from stream: Int32, into shared: Shared) {
        read(stream) { bytes in
            shared.state.withLock { state in
                state.errorTail.append(contentsOf: bytes)
                state.errorTail = Data(state.errorTail.suffix(errorTailLength))
            }
        }
    }

    private static func waitForEnd(of pid: pid_t, readers: DispatchGroup, _ shared: Shared) {
        // Wait without collecting the process first, so that its id stays taken until whatever it
        // left behind in its group has been killed.
        var info = siginfo_t()
        while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) == -1, errno == EINTR {}
        shared.state.withLock { state in
            state.stopping = true
            state.reaping = true
        }
        kill(-pid, SIGKILL)
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1, errno == EINTR {}
        closeInput(shared)
        // The streams end with the group. The limit is for something that left the group.
        _ = readers.wait(timeout: .now() + 2)
        let waiter = shared.state.withLock { state in
            state.finished = true
            let waiter = state.waiter
            state.waiter = nil
            return waiter
        }
        waiter?.resume(returning: nil)
    }

    private static func closeInput(_ shared: Shared) {
        shared.state.withLock { state in
            if let input = state.input { close(input) }
            state.input = nil
        }
    }
}
