import Core
import DesignDocument
import Foundation
import Synchronization
import TestSupport
import Testing

@testable import Session

@MainActor
@Suite struct TimeWorked {
    /// A clock that moves only when the test moves it.
    private final class Time: Sendable {
        private let seconds = Mutex<TimeInterval>(0)
        var now: Date { Date(timeIntervalSinceReferenceDate: seconds.withLock { $0 }) }
        func pass(_ more: TimeInterval) { seconds.withLock { $0 += more } }
    }

    @Test func aTurnKeepsTheTimeWorkedAndNotTheTimeWaitedForTheUser() async throws {
        let script = try Script.session(turns: [[
            Script.started("s"),
            .step(.event(.permission(PermissionRequest(id: "p", tool: "Bash", summary: "ls", input: ["command": "ls"])))),
            .step(.awaitPermission(id: "p", recorded: .allow)),
            Script.say("Listed."),
            .step(.awaitCancel),
            Script.ended(.cancelled),
        ]])
        let time = Time()
        let bench = try Bench(
            folder: try Fixtures.temporaryFolder("session"), launcher: ScriptedAgentLauncher([script]), package: nil, record: nil,
            now: { time.now })
        bench.session.send(Prompt("List the files."))
        try await bench.wait("the request") { bench.permissions.last?.state == .pending }
        time.pass(600)
        #expect(bench.state.turnClock?.worked(at: time.now) == 0)

        bench.session.answer(permission: "p", with: .allow)
        try await bench.wait("the answer") { bench.texts.last == "assistant: Listed." }
        time.pass(15)
        #expect(bench.state.turnClock?.worked(at: time.now) == 15)
        bench.session.stop()
        try await bench.settle()

        #expect(bench.state.turnClock == nil)
        #expect(bench.package.transcript.compactMap(\.worked) == [15])

        let reopened = try await bench.reopened()
        #expect(reopened.package.transcript.compactMap(\.worked) == [15])
    }
}
