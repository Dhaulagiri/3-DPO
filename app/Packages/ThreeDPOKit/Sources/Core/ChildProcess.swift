import Darwin
import Foundation
import Synchronization

/// A child process that reads lines on its standard input and writes lines to its standard
/// output. The agents and the geometry worker both run as this, and nothing else in the package
/// starts a process: Tests/ArchitectureTests fails if something does.
///
/// It is a direct child of the app: not detached and not run through a shell. It starts as a
/// program does from a terminal, with no signal blocked and none ignored, whatever thread of the
/// app starts it. It leads a process group of its own, so that stopping it also stops whatever it
/// started. It inherits nothing but its three standard streams, so that a second child cannot
/// hold the first one's input open.
///
/// It is stopped when this object goes away. If the app dies it sees the end of its input, which
/// is enough for a program that looks at its input. One that may not needs a `watcher`.
public final class ChildProcess: Sendable {
    public struct Exit: Sendable, Equatable {
        /// The exit status, or `nil` if a signal ended it.
        public var status: Int32?
        public var signal: Int32?

        public init(status: Int32?, signal: Int32?) {
            self.status = status
            self.signal = signal
        }
    }

    /// A program to run beside the child, in the child's group.
    public struct Watcher: Sendable {
        public var executable: URL
        public var arguments: [String]

        public init(executable: URL, arguments: [String]) {
            self.executable = executable
            self.arguments = arguments
        }
    }

    private struct State {
        var lines: [Data] = []
        var lineWaiter: CheckedContinuation<Data?, Never>?
        var errorTail = Data()
        /// The write end of its standard input, until closed.
        var input: Int32?
        /// A write is under way outside the lock. The input is then closed by whoever is writing,
        /// so that its number cannot come to mean another file in the meantime.
        var isWriting = false
        /// The write end of the pipe the watcher waits on, until closed.
        var lifeline: Int32?
        /// Told to stop, or seen to have ended. No signal is sent after `reaping`.
        var stopping = false
        var reaping = false
        /// Its output stopped without a line break after the last line.
        var endedMidLine = false
        /// Ended, and everything it printed has been read.
        var exit: Exit?

        mutating func closeInput() {
            if let input, !isWriting { close(input) }
            input = nil
        }
    }

    /// What the reading threads hold, so that they do not keep the process object alive.
    private final class Shared: Sendable {
        let state: Mutex<State>
        /// Held for the length of a write, which can last as long as the process does not read.
        /// Only writers wait for it. Never taken while holding `state`.
        let writing = Mutex(())
        init(input: Int32, lifeline: Int32?) { state = Mutex(State(input: input, lifeline: lifeline)) }
    }

    private static let errorTailLength = 4000

    public let pid: pid_t
    private let shared: Shared

    /// `environment` is the whole environment the process gets.
    ///
    /// `watcher` is told the process id, which is also the group's, and names a program to start
    /// in that group. Its input is a pipe that only the app holds open, so the input ends when the
    /// app does, however that comes about. It is started before the process can be collected, so
    /// the id cannot have come to mean another process, and it is stopped with the group.
    ///
    /// `awayFromTerminal` has it lead a session of its own, so that nothing it starts can ask a
    /// question in the terminal the app may have been opened from.
    public init(
        executable: URL, arguments: [String], environment: [String: String], workingFolder: URL,
        awayFromTerminal: Bool = false, watcher makeWatcher: ((pid_t) -> Watcher)? = nil
    ) throws {
        var pipes: [[Int32]] = []
        do {
            for _ in 0..<(makeWatcher == nil ? 3 : 4) {
                var ends: [Int32] = [-1, -1]
                guard pipe(&ends) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EMFILE) }
                pipes.append(ends)
                for end in ends { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
            }
            pid = try Self.spawn(
                executable.path, arguments, environment: environment.map { "\($0.key)=\($0.value)" }, in: workingFolder.path,
                streams: [pipes[0][0], pipes[1][1], pipes[2][1]], group: 0, ownSession: awayFromTerminal)
        } catch {
            pipes.joined().forEach { close($0) }
            throw error
        }
        [pipes[0][0], pipes[1][1], pipes[2][1]].forEach { close($0) }
        // Writing to a process that has died is an error to handle, not a signal that ends the app.
        _ = fcntl(pipes[0][1], F_SETNOSIGPIPE, 1)

        // If the watcher cannot be started, the process has already gone.
        var watcherID: pid_t?
        var lifeline: Int32?
        if let makeWatcher {
            let watcher = makeWatcher(pid)
            let null = open("/dev/null", O_RDWR | O_CLOEXEC)
            if null >= 0 {
                watcherID = try? Self.spawn(
                    watcher.executable.path, watcher.arguments, environment: [], in: "/",
                    streams: [pipes[3][0], null, null], group: pid)
                close(null)
            }
            close(pipes[3][0])
            if watcherID == nil { close(pipes[3][1]) } else { lifeline = pipes[3][1] }
        }

        let shared = Shared(input: pipes[0][1], lifeline: lifeline)
        self.shared = shared
        let (output, errors, pid, watcher) = (pipes[1][0], pipes[2][0], pid, watcherID)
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
        Thread.detachNewThread { Self.waitForEnd(of: pid, watcher: watcher, readers: readers, shared) }
    }

    deinit { terminate() }

    /// False once the process has ended or been told to.
    public var isUsable: Bool { shared.state.withLock { !$0.stopping } }

    /// True once its output has ended without a line break after the last line. That line is
    /// delivered like any other, but the process may have died while writing it.
    public var endedMidLine: Bool { shared.state.withLock { $0.endedMidLine } }

    /// The end of what it wrote to standard error.
    public var errorTail: String {
        String(decoding: shared.state.withLock { $0.errorTail }, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// How it ended, once it has.
    public var exit: Exit? { shared.state.withLock { $0.exit } }

    /// The next line of output, or `nil` once the process has ended. One caller at a time.
    public func nextLine() async -> Data? {
        await withCheckedContinuation { continuation in
            let ready: Data?? = shared.state.withLock { state in
                if !state.lines.isEmpty { return .some(state.lines.removeFirst()) }
                if state.exit != nil { return .some(nil) }
                state.lineWaiter = continuation
                return nil
            }
            if let ready { continuation.resume(returning: ready) }
        }
    }

    /// Writes to its standard input, waiting for as long as the process does not read. False if it
    /// is no longer there to read it. Stopping the process ends the wait.
    @discardableResult
    public func write(_ data: Data) -> Bool {
        shared.writing.withLock { _ in
            let input = shared.state.withLock { state in
                state.isWriting = state.input != nil
                return state.input
            }
            guard let input else { return false }
            defer {
                shared.state.withLock { state in
                    state.isWriting = false
                    // closed in the meantime
                    if state.input == nil { close(input) }
                }
            }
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

    /// Ends its input, once a write that is under way is done.
    public func closeInput() {
        shared.state.withLock { $0.closeInput() }
    }

    /// Kills the process and everything it started. Never waits for a write.
    public func terminate() {
        shared.state.withLock { state in
            state.stopping = true
            if !state.reaping { kill(-pid, SIGKILL) }
        }
    }

    // MARK: inside

    private static func spawn(
        _ path: String, _ arguments: [String], environment: [String], in folder: String, streams: [Int32], group: pid_t, ownSession: Bool = false
    ) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        for (target, stream) in streams.enumerated() { posix_spawn_file_actions_adddup2(&actions, stream, Int32(target)) }
        posix_spawn_file_actions_addchdir(&actions, folder)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // No signal blocked and none ignored. A child takes both from the thread and the process
        // that start it, and a thread that runs tasks has nearly every signal blocked, among them
        // the one that tells a program its own child has ended. Codex waits for exactly that one
        // to learn that a command it ran has finished.
        var none = sigset_t()
        var all = sigset_t()
        sigemptyset(&none)
        sigfillset(&all)
        posix_spawnattr_setsigmask(&attributes, &none)
        posix_spawnattr_setsigdefault(&attributes, &all)
        posix_spawnattr_setflags(&attributes, Int16(
            // The leader of a session leads a group too, so it is stopped with what it started all the same.
            (ownSession ? POSIX_SPAWN_SETSID : POSIX_SPAWN_SETPGROUP) | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))
        posix_spawnattr_setpgroup(&attributes, group)

        var argv = ([path] + arguments).map { strdup($0) }
        argv.append(nil)
        defer { argv.forEach { free($0) } }
        var envp = environment.map { strdup($0) }
        envp.append(nil)
        defer { envp.forEach { free($0) } }
        var pid: pid_t = 0
        let result = posix_spawn(&pid, path, &actions, &attributes, argv, envp)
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
        // The last line, if the process ended without a line break after it.
        if !pending.isEmpty {
            shared.state.withLock { $0.endedMidLine = true }
            deliver(pending, to: shared)
        }
    }

    private static func deliver(_ line: Data, to shared: Shared) {
        let waiter = shared.state.withLock { state in
            let waiter = state.lineWaiter
            state.lineWaiter = nil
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

    private static func waitForEnd(of pid: pid_t, watcher: pid_t?, readers: DispatchGroup, _ shared: Shared) {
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
        if let watcher {
            var ignored: Int32 = 0
            while waitpid(watcher, &ignored, 0) == -1, errno == EINTR {}
        }
        // Before waiting for the streams: something that left the group may be reading this input,
        // and hears here that nothing more will come.
        shared.state.withLock { state in
            state.closeInput()
            if let lifeline = state.lifeline { close(lifeline) }
            state.lifeline = nil
        }
        // The streams end with the group. The limit is for something that left the group.
        _ = readers.wait(timeout: .now() + 2)
        let signalled = status & 0x7f
        let exit = signalled == 0 ? Exit(status: (status >> 8) & 0xff, signal: nil) : Exit(status: nil, signal: signalled)
        let waiter = shared.state.withLock { state in
            state.exit = exit
            defer { state.lineWaiter = nil }
            return state.lineWaiter
        }
        waiter?.resume(returning: nil)
    }
}
