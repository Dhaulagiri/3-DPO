import Darwin
@testable import EngineBridge
import Foundation
import Testing

/// How the worker is started, tried with small programs in its place.
///
/// The app starts a worker from a task, and the threads tasks run on have nearly every signal
/// blocked. A child takes over the blocks of the thread that started it, and hands them on to
/// what it starts in turn, which for the worker is Bambu Studio.
@Suite struct LineProcessTests {
    /// The signals blocked on this thread.
    static func blockedHere() -> [Int32] {
        var blocked = sigset_t()
        pthread_sigmask(SIG_BLOCK, nil, &blocked)
        return (1..<NSIG).filter { sigismember(&blocked, $0) == 1 }
    }

    /// Starts `program` in Python from a task, as the app starts a worker. Says what was blocked
    /// on the thread that started it.
    static func python(_ program: String) async throws -> (process: LineProcess, blockedAtStart: [Int32]) {
        try await Task.detached {
            // no suspension between the two: the same thread measures and starts
            let here = blockedHere()
            let process = try LineProcess(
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

    /// A signal the app has chosen to ignore is not ignored by the worker because of it.
    @Test func itIgnoresNoSignalBecauseTheAppDoes() async throws {
        let before = signal(SIGUSR1, SIG_IGN)
        defer { signal(SIGUSR1, before) }
        let (process, _) = try await Self.python(
            "import signal; print('ignored' if signal.getsignal(signal.SIGUSR1) == signal.SIG_IGN else 'heard')")
        #expect(await process.nextLine() == Data("heard".utf8))
    }
}
