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
}
