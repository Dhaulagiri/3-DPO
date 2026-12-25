import Darwin
import Foundation
import Synchronization

/// An agent's process: a child that reads lines on its standard input and writes lines to its
/// standard output.
///
/// The agent is a direct child of the app and stays one: it is not detached, started twice over or
/// run through a shell. The tool server relies on that, because it answers a tool call only from
/// this process and its descendants.
///
/// It starts as a program does from a terminal: no signal blocked, none ignored, whatever the
/// thread that starts it has blocked.
///
/// It leads a process group of its own, so that stopping it also stops what it started: its tool
/// relay and any command it is running. It inherits nothing but its three standard streams.
///
/// It does not outlive the app, even when the app is killed. Closing its input is not enough for
/// that, because an agent finishes the turn it is on before it looks at its input again. So a
/// second, very small child sits in the same group and waits on a pipe that only the app holds
/// open. When the app goes, however it goes, the pipe closes and that child kills the group.
///
/// The same shape as `LineProcess` in EngineBridge, which AgentKit may not import.
final class AgentProcess: Sendable {
    struct Exit: Sendable, Equatable {
        /// The exit status, or `nil` if a signal ended it.
        var status: Int32?
        var signal: Int32?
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
        /// Held for the length of a write, which can last as long as the agent does not read.
        /// Only writers wait for it. Never taken while holding `state`.
        let writing = Mutex(())
        init(input: Int32, lifeline: Int32?) { state = Mutex(State(input: input, lifeline: lifeline)) }
    }

    private static let errorTailLength = 4000

    let pid: pid_t
    private let shared: Shared

    /// `environment` is the whole environment the agent gets. `watched: false` leaves out the
    /// child that kills the group when the app dies; only a test wants that.
    init(executable: URL, arguments: [String], environment: [String: String], workingFolder: URL, watched: Bool = true) throws {
        var pipes: [[Int32]] = []
        do {
            for _ in 0..<4 {
                var ends: [Int32] = [-1, -1]
                guard pipe(&ends) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EMFILE) }
                pipes.append(ends)
                for end in ends { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
            }
            pid = try Self.spawn(
                executable.path, arguments, environment: environment.map { "\($0.key)=\($0.value)" }, in: workingFolder.path,
                streams: [pipes[0][0], pipes[1][1], pipes[2][1]], group: 0)
        } catch {
            pipes.joined().forEach { close($0) }
            throw error
        }
        [pipes[0][0], pipes[1][1], pipes[2][1]].forEach { close($0) }
        // Writing to a process that has died is an error to handle, not a signal that ends the app.
        _ = fcntl(pipes[0][1], F_SETNOSIGPIPE, 1)

        // The watcher: reads until the app's end of the pipe closes, then kills the agent's group,
        // which it is in itself. If it cannot be started the agent has already gone.
        var watcher: pid_t?
        let null = watched ? open("/dev/null", O_RDWR | O_CLOEXEC) : -1
        if null >= 0 {
            watcher = try? Self.spawn(
                "/bin/sh", ["-c", "read -r line; kill -KILL -- \"-$0\"", String(pid)], environment: [], in: "/",
                streams: [pipes[3][0], null, null], group: pid)
            close(null)
        }
        close(pipes[3][0])
        var lifeline: Int32? = pipes[3][1]
        if watcher == nil {
            close(pipes[3][1])
            lifeline = nil
        }

        let shared = Shared(input: pipes[0][1], lifeline: lifeline)
        self.shared = shared
        let (output, errors, pid, watcherID) = (pipes[1][0], pipes[2][0], pid, watcher)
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
        Thread.detachNewThread { Self.waitForEnd(of: pid, watcher: watcherID, readers: readers, shared) }
    }

    deinit { terminate() }

    /// The end of what it wrote to standard error.
    var errorTail: String {
        String(decoding: shared.state.withLock { $0.errorTail }, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// How it ended, once it has.
    var exit: Exit? { shared.state.withLock { $0.exit } }

    /// The next line of output, or `nil` once the process has ended. One caller at a time.
    func nextLine() async -> Data? {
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
    func write(_ data: Data) -> Bool {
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

    /// Ends its input, which is how an agent is asked to finish.
    func closeInput() {
        shared.state.withLock { $0.closeInput() }
    }

    /// Kills the process and everything it started.
    func terminate() {
        shared.state.withLock { state in
            state.stopping = true
            if !state.reaping { kill(-pid, SIGKILL) }
        }
    }

    /// Waits for the process to end. False if it is still running when the time is up.
    func waitForExit(upTo limit: Duration) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while exit == nil, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        return exit != nil
    }

    // MARK: inside

    private static func spawn(
        _ path: String, _ arguments: [String], environment: [String], in folder: String, streams: [Int32], group: pid_t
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
            POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))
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
        if !pending.isEmpty { deliver(pending, to: shared) }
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
        // The streams end with the group. The limit is for something that left the group.
        _ = readers.wait(timeout: .now() + 2)
        let signalled = status & 0x7f
        let exit = signalled == 0 ? Exit(status: (status >> 8) & 0xff, signal: nil) : Exit(status: nil, signal: signalled)
        let waiter = shared.state.withLock { state in
            state.closeInput()
            if let lifeline = state.lifeline { close(lifeline) }
            state.lifeline = nil
            state.exit = exit
            defer { state.lineWaiter = nil }
            return state.lineWaiter
        }
        waiter?.resume(returning: nil)
    }
}
