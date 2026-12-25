@testable import AgentKit
import Darwin
import Foundation
import Synchronization
import TestSupport
import Testing

/// The agent's process, with `/bin/sh` standing in for an agent.
@Suite struct AgentProcessTests {
    static func shell(_ script: String, environment: [String: String] = [:], watched: Bool = true) throws -> AgentProcess {
        try AgentProcess(
            executable: URL(filePath: "/bin/sh"), arguments: ["-c", script], environment: environment,
            workingFolder: FileManager.default.temporaryDirectory, watched: watched)
    }

    static func isRunning(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 || errno == EPERM }

    /// True once none of them is running, waiting up to `limit` for that.
    static func haveEnded(_ pids: [pid_t], within limit: Duration = .seconds(5)) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while pids.contains(where: isRunning), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        return !pids.contains(where: isRunning)
    }

    static func numbers(_ line: Data?) -> [pid_t] {
        String(decoding: line ?? Data(), as: UTF8.self).split(separator: " ").compactMap { pid_t($0) }
    }

    /// The signals this thread has blocked.
    static func blockedHere() -> [Int32] {
        var blocked = sigset_t()
        pthread_sigmask(SIG_BLOCK, nil, &blocked)
        return (1..<NSIG).filter { sigismember(&blocked, $0) == 1 }
    }

    /// The app starts an agent from a task, and the threads tasks run on have nearly every signal
    /// blocked, the one that says "a child of yours has ended" among them. A child takes over
    /// the blocks of the thread that started it. Codex learns that a command has finished from
    /// that signal alone: started with it blocked, it ran its commands and never saw them end.
    @Test func theAgentStartsWithNoSignalBlockedWhateverThreadStartsIt() async throws {
        let (here, process) = try await Task.detached {
            // no suspension between the two: the same thread measures and starts
            (Self.blockedHere(), try AgentProcess(
                executable: URL(filePath: "/usr/bin/env"),
                arguments: ["python3", "-c", "import signal; print(sorted(int(s) for s in signal.pthread_sigmask(signal.SIG_BLOCK, [])))"],
                environment: ["PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"],
                workingFolder: FileManager.default.temporaryDirectory))
        }.value
        #expect(here.contains(SIGCHLD), "this thread blocks nothing, so the test shows nothing")
        #expect(await process.nextLine() == Data("[]".utf8))
    }

    /// The same thing as the agent meets it: a program that starts a command and waits to be told
    /// by signal that it has ended.
    @Test func anAgentIsToldWhenItsOwnChildEnds() async throws {
        let waitsToBeTold = """
            import signal, subprocess, time
            told = []
            signal.signal(signal.SIGCHLD, lambda *_: told.append(True))
            subprocess.Popen(["/usr/bin/true"])
            until = time.time() + 3
            while not told and time.time() < until:
                time.sleep(0.01)
            print("told" if told else "never told")
            """
        let process = try await Task.detached {
            try AgentProcess(
                executable: URL(filePath: "/usr/bin/env"), arguments: ["python3", "-c", waitsToBeTold],
                environment: ["PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"],
                workingFolder: FileManager.default.temporaryDirectory)
        }.value
        #expect(await process.nextLine() == Data("told".utf8))
    }

    /// A signal the app has chosen to ignore is not ignored by the agent because of it.
    @Test func theAgentIgnoresNoSignalBecauseTheAppDoes() async throws {
        let before = signal(SIGUSR2, SIG_IGN)
        defer { signal(SIGUSR2, before) }
        let process = try Self.shell("trap 'echo heard' USR2; kill -USR2 $$; echo done")
        #expect(await process.nextLine() == Data("heard".utf8))
        #expect(await process.nextLine() == Data("done".utf8))
    }

    @Test func linesGoBothWaysAndTheExitStatusIsKept() async throws {
        let process = try Self.shell("while read -r line; do echo \"heard $line\"; done; echo done; echo problem >&2; exit 3")
        #expect(process.write(Data("one\ntwo\n".utf8)))
        #expect(await process.nextLine() == Data("heard one".utf8))
        #expect(await process.nextLine() == Data("heard two".utf8))
        process.closeInput()
        #expect(await process.nextLine() == Data("done".utf8))
        #expect(await process.nextLine() == nil)
        #expect(process.exit == AgentProcess.Exit(status: 3, signal: nil))
        #expect(process.errorTail == "problem")
        #expect(!process.write(Data("late\n".utf8)))
    }

    @Test func itGetsOnlyTheEnvironmentItIsGiven() async throws {
        setenv("THREEDPO_TEST_NOT_PASSED_ON", "1", 1)
        let process = try Self.shell("echo \"${GIVEN}|${THREEDPO_TEST_NOT_PASSED_ON}|$(pwd -P)\"", environment: ["GIVEN": "yes", "PATH": "/usr/bin:/bin"])
        let folder = String(cString: realpath(FileManager.default.temporaryDirectory.path, nil))
        #expect(String(decoding: await process.nextLine() ?? Data(), as: UTF8.self) == "yes||\(folder)")
    }

    /// The tool server answers only this process and its descendants, so the agent must be a plain child.
    @Test func theAgentIsADirectChildInAGroupOfItsOwn() async throws {
        let process = try Self.shell("echo \"$$ $PPID $(ps -o pgid= -p $$)\"; read -r line", environment: ["PATH": "/usr/bin:/bin"])
        let numbers = Self.numbers(await process.nextLine())
        #expect(numbers == [process.pid, getpid(), process.pid])
        process.terminate()
    }

    @Test func stoppingItStopsWhatItStarted() async throws {
        // a child of the agent's own, as a tool relay or a running command would be
        let process = try Self.shell("sleep 300 & echo \"$$ $!\"; read -r line")
        let pids = Self.numbers(await process.nextLine())
        #expect(pids.count == 2 && pids.allSatisfy(Self.isRunning))
        process.terminate()
        #expect(await Self.haveEnded(pids))
        #expect(await process.nextLine() == nil)
        #expect(process.exit == AgentProcess.Exit(status: nil, signal: SIGKILL))
    }

    @Test func itsLastLineCountsWithoutALineBreak() async throws {
        let process = try Self.shell("printf 'one\\ntwo'")
        #expect(await process.nextLine() == Data("one".utf8))
        #expect(await process.nextLine() == Data("two".utf8))
        #expect(await process.nextLine() == nil)
    }

    /// An agent that hangs stops reading, and what does not fit in the pipe waits to be written.
    @Test func itCanBeStoppedWhileAWriteToItIsStuck() async throws {
        let process = try Self.shell("echo ready; sleep 300")
        #expect(await process.nextLine() == Data("ready".utf8))
        let written = Mutex<Bool?>(nil)
        let stopped = Mutex(false)
        try await withThrowingTaskGroup(of: Void.self) { group in
            // threads, because each of these would block one if it had to wait
            group.addTask {
                await withCheckedContinuation { done in
                    Thread.detachNewThread {
                        let result = process.write(Data(repeating: 0x61, count: 1 << 20))
                        written.withLock { $0 = result }
                        done.resume()
                    }
                }
            }
            try await Task.sleep(for: .milliseconds(300))
            #expect(written.withLock { $0 } == nil, "the write was to be stuck")
            group.addTask {
                await withCheckedContinuation { done in
                    Thread.detachNewThread {
                        process.closeInput()
                        process.terminate()
                        stopped.withLock { $0 = true }
                        done.resume()
                    }
                }
            }
            let deadline = ContinuousClock.now + .seconds(5)
            while !stopped.withLock({ $0 }), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
            #expect(stopped.withLock { $0 }, "stopping it waited for the write")
            // whatever happened, let the write end
            kill(-process.pid, SIGKILL)
            try await group.waitForAll()
        }
        #expect(written.withLock { $0 } == false)
        #expect(await process.waitForExit(upTo: .seconds(5)))
        #expect(process.exit == AgentProcess.Exit(status: nil, signal: SIGKILL))
        #expect(!process.write(Data("late\n".utf8)))
    }

    @Test func whatItStartedDoesNotOutliveIt() async throws {
        let process = try Self.shell("sleep 300 & echo \"$!\"")
        let pids = Self.numbers(await process.nextLine())
        #expect(pids.count == 1)
        #expect(await Self.haveEnded(pids))
        #expect(await process.waitForExit(upTo: .seconds(5)))
        #expect(process.exit == AgentProcess.Exit(status: 0, signal: nil))
    }

    @Test func waitingForItToEndGivesUpInTime() async throws {
        let process = try Self.shell("read -r line")
        #expect(await process.waitForExit(upTo: .milliseconds(100)) == false)
        process.closeInput()
        #expect(await process.waitForExit(upTo: .seconds(5)))
    }

    @Test func aProgramThatIsNotThereIsAnError() {
        #expect(throws: POSIXError.self) {
            try AgentProcess(executable: URL(filePath: "/nowhere/agent"), arguments: [], environment: [:], workingFolder: FileManager.default.temporaryDirectory)
        }
    }

    // MARK: the app dies

    /// Where the host process in the two tests below writes the ids of what it started. The tests
    /// run at the same time, so each has a variable of its own.
    static func notesVariable(watched: Bool) -> String { "THREEDPO_TEST_HOST_NOTES_\(watched ? "WATCHED" : "UNWATCHED")" }

    /// Runs in a process of its own, as the app would: starts a stand-in agent that ignores the end
    /// of its input and has a child of its own, notes their ids, and is killed outright.
    static func hostThatIsKilled(watched: Bool) async throws {
        let agent = try shell("trap '' HUP TERM INT; sleep 300 & echo \"$$ $!\"; while :; do sleep 1; done", watched: watched)
        let line = await agent.nextLine() ?? Data()
        try line.write(to: URL(filePath: String(cString: getenv(notesVariable(watched: watched)))))
        // The process object must still be there when the host dies: letting go of it stops the
        // agent, which is not what is being tested. The loop waits for the signal to land.
        withExtendedLifetime(agent) {
            kill(getpid(), SIGKILL)
            while true { pause() }
        }
    }

    static func agentsLeftBy(watched: Bool, _ host: @Sendable () async -> Void) async throws -> [pid_t] {
        let notes = try Fixtures.temporaryFolder("host").appending(component: "pids")
        defer { try? FileManager.default.removeItem(at: notes.deletingLastPathComponent()) }
        setenv(notesVariable(watched: watched), notes.path, 1)
        await host()
        let pids = numbers(try Data(contentsOf: notes))
        try #require(pids.count == 2)
        return pids
    }

    @Test func killingTheHostLeavesNoAgentBehind() async throws {
        let pids = try await Self.agentsLeftBy(watched: true) {
            await #expect(processExitsWith: .signal(SIGKILL)) { try await Self.hostThatIsKilled(watched: true) }
        }
        #expect(await Self.haveEnded(pids), "the agent or its child outlived the host")
    }

    /// The same without the watcher, to show that the test above would notice an agent left behind.
    @Test func withoutTheWatcherTheAgentWouldBeLeftBehind() async throws {
        let pids = try await Self.agentsLeftBy(watched: false) {
            await #expect(processExitsWith: .signal(SIGKILL)) { try await Self.hostThatIsKilled(watched: false) }
        }
        #expect(await Self.haveEnded(pids, within: .seconds(1)) == false)
        pids.forEach { kill($0, SIGKILL) }
        #expect(await Self.haveEnded(pids))
    }
}
