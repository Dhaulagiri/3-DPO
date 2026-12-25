import Core
import Darwin
import Foundation
import Synchronization
import Testing

/// The one way the package starts a process, tried with small programs in place of an agent or a
/// worker.
@Suite struct ChildProcessTests {
    static func shell(_ script: String) throws -> ChildProcess {
        try ChildProcess(
            executable: URL(filePath: "/bin/sh"), arguments: ["-c", script], environment: [:],
            workingFolder: FileManager.default.temporaryDirectory)
    }

    @Test func itsLastLineCountsWithoutALineBreak() async throws {
        let process = try Self.shell("printf 'one\\ntwo'")
        #expect(await process.nextLine() == Data("one".utf8))
        #expect(await process.nextLine() == Data("two".utf8))
        #expect(await process.nextLine() == nil)
        #expect(process.endedMidLine)
    }

    @Test func aLastLineWithALineBreakIsNotCutShort() async throws {
        let process = try Self.shell("echo one")
        #expect(await process.nextLine() == Data("one".utf8))
        #expect(await process.nextLine() == nil)
        #expect(!process.endedMidLine)
    }

    /// A program that hangs stops reading, and what does not fit in the pipe waits to be written.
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
        #expect(await process.nextLine() == nil)
        #expect(process.exit == ChildProcess.Exit(status: nil, signal: SIGKILL))
        #expect(!process.write(Data("late\n".utf8)))
    }

    // MARK: signals

    // The app starts its children from tasks, and the threads tasks run on have nearly every signal
    // blocked. A child takes over the blocks of the thread that started it, and hands them on to
    // what it starts in turn, which for the worker is Bambu Studio.

    /// The signals blocked on this thread.
    static func blockedHere() -> [Int32] {
        var blocked = sigset_t()
        pthread_sigmask(SIG_BLOCK, nil, &blocked)
        return (1..<NSIG).filter { sigismember(&blocked, $0) == 1 }
    }

    /// Starts `program` in Python from a task, as the app does. Says what was blocked
    /// on the thread that started it.
    static func python(_ program: String) async throws -> (process: ChildProcess, blockedAtStart: [Int32]) {
        try await Task.detached {
            // no suspension between the two: the same thread measures and starts
            let here = blockedHere()
            let process = try ChildProcess(
                executable: URL(filePath: "/usr/bin/python3"), arguments: ["-I", "-u", "-c", program],
                environment: ["PATH": "/usr/bin:/bin"], workingFolder: FileManager.default.temporaryDirectory)
            return (process, here)
        }.value
    }

    @Test func itStartsWithNoSignalBlockedWhateverThreadStartsIt() async throws {
        let (process, here) = try await Self.python(
            "import signal; print(sorted(int(s) for s in signal.pthread_sigmask(signal.SIG_BLOCK, [])))")
        #expect(here.contains(SIGTERM) && here.contains(SIGCHLD), "this thread blocks nothing, so the test shows nothing")
        #expect(await process.nextLine() == Data("[]".utf8))
    }

    /// Anything outside the app that asks it to end, as the system does at shutdown, is heard.
    @Test func itCanBeAskedToEnd() async throws {
        let (process, _) = try await Self.python("""
            import time
            print("ready")
            time.sleep(3)
            print("still here")
            """)
        #expect(await process.nextLine() == Data("ready".utf8))
        #expect(kill(process.pid, SIGTERM) == 0)
        #expect(await process.nextLine() == nil, "it went on as if nothing had been asked")
    }

    /// What it starts takes over the same blocks, so a program there that waits to be told by
    /// signal that its own child has ended would wait for good.
    @Test func itIsToldWhenItsOwnChildEnds() async throws {
        let (process, _) = try await Self.python("""
            import signal, subprocess, time
            told = []
            signal.signal(signal.SIGCHLD, lambda *_: told.append(True))
            subprocess.Popen(["/usr/bin/true"])
            until = time.time() + 3
            while not told and time.time() < until:
                time.sleep(0.01)
            print("told" if told else "never told")
            """)
        #expect(await process.nextLine() == Data("told".utf8))
    }

    /// A signal the app has chosen to ignore is not ignored by the child because of it.
    @Test func itIgnoresNoSignalBecauseTheAppDoes() async throws {
        let before = signal(SIGUSR1, SIG_IGN)
        defer { signal(SIGUSR1, before) }
        let (process, _) = try await Self.python(
            "import signal; print('ignored' if signal.getsignal(signal.SIGUSR1) == signal.SIG_IGN else 'heard')")
        #expect(await process.nextLine() == Data("heard".utf8))
    }
}
