import Core
import Foundation

/// An agent's process: a child that reads lines on its standard input and writes lines to its
/// standard output.
///
/// The agent is a direct child of the app and stays one: it is not detached, started twice over or
/// run through a shell. The tool server relies on that, because it answers a tool call only from
/// this process and its descendants.
///
/// `ChildProcess` is what starts it, reads it and stops it, together with what it started: its
/// tool relay and any command it is running.
///
/// It does not outlive the app, even when the app is killed. Closing its input is not enough for
/// that, because an agent finishes the turn it is on before it looks at its input again. So a
/// second, very small child sits in the same group and waits on a pipe that only the app holds
/// open. When the app goes, however it goes, the pipe closes and that child kills the group.
final class AgentProcess: Sendable {
    typealias Exit = ChildProcess.Exit

    private let process: ChildProcess

    /// `environment` is the whole environment the agent gets. `watched: false` leaves out the
    /// child that kills the group when the app dies; only a test wants that.
    init(executable: URL, arguments: [String], environment: [String: String], workingFolder: URL, watched: Bool = true) throws {
        let watcher: ((pid_t) -> ChildProcess.Watcher)? = watched ? { Self.killer(ofGroup: $0) } : nil
        process = try ChildProcess(
            executable: executable, arguments: arguments, environment: environment, workingFolder: workingFolder,
            watcher: watcher)
    }

    /// Reads until the app's end of the pipe closes, then kills the agent's group, which it is in
    /// itself.
    private static func killer(ofGroup group: pid_t) -> ChildProcess.Watcher {
        ChildProcess.Watcher(
            executable: URL(filePath: "/bin/sh"), arguments: ["-c", "read -r line; kill -KILL -- \"-$0\"", String(group)])
    }

    /// The agent's own process id, which the tool server is told.
    var pid: pid_t { process.pid }

    /// The end of what it wrote to standard error.
    var errorTail: String { process.errorTail }

    /// How it ended, once it has.
    var exit: Exit? { process.exit }

    /// The next line of output, or `nil` once the process has ended. One caller at a time.
    func nextLine() async -> Data? { await process.nextLine() }

    /// Writes to its standard input, waiting for as long as the agent does not read.
    @discardableResult
    func write(_ data: Data) -> Bool { process.write(data) }

    /// Ends its input, which is how an agent is asked to finish.
    func closeInput() { process.closeInput() }

    /// Kills the agent and everything it started.
    func terminate() { process.terminate() }

    /// Waits for the process to end. False if it is still running when the time is up.
    func waitForExit(upTo limit: Duration) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while exit == nil, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        return exit != nil
    }
}
