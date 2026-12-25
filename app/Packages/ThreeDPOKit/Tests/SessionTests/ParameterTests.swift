import Core
import DesignDocument
import Foundation
import TestSupport
import Testing

@testable import Session

/// The parameter controls: the part follows at once, and the change becomes an iteration after a pause.
@MainActor
@Suite struct ParameterTests {
    @Test func aChangeBecomesOneIterationAfterAPause() async throws {
        let bench = try Bench("block-claude")
        try await bench.turn(firstPrompt)
        let height = try #require(bench.state.parameters.first { $0.name == "HEIGHT" })

        bench.session.setParameter("HEIGHT", to: .number(14))
        // At once: the control shows the value, and nothing is recorded yet.
        #expect(bench.state.pendingValues == ["HEIGHT": .number(14)])
        #expect(bench.state.value(of: height) == .number(14))
        #expect(!bench.session.allowsUndo, "an undo must not land in the middle of a change")
        try await bench.wait("the part to follow the control") { bench.state.size == [40, 20, 14] }
        #expect(bench.iterations.count == 1)
        #expect(!bench.state.sliceIsCurrent, "the print figures are for the part as it was")
        #expect(bench.package.code.contains("HEIGHT = 10"))

        try await bench.settle()
        #expect(bench.iterations.count == 2)
        let tweak = bench.iterations[1]
        #expect(tweak.kind == .tweak)
        #expect(tweak.agent == nil)
        #expect(tweak.parent == bench.iterations[0].id)
        #expect(tweak.parameters["HEIGHT"] == .number(14))
        #expect(tweak.metrics?.size == [40, 20, 14])
        #expect(tweak.metrics?.slice != nil)
        #expect(bench.package.code.contains("HEIGHT = 14"))
        #expect(bench.codeInWorkingFolder == bench.package.code)
        #expect(bench.state.pendingValues.isEmpty)
        #expect(bench.state.parameters.first { $0.name == "HEIGHT" }?.value == .number(14))
        #expect(bench.state.sliceIsCurrent)
        #expect(bench.state.activity.text == "Sliced")
        #expect(bench.undo.undoActionName == "Change HEIGHT")
        #expect(bench.session.allowsUndo)
        #expect(await bench.engine.calls.contains("apply"))
    }

    @Test func theSummaryIsInTheUnitsTheUserReads() async throws {
        let inches = try Bench("block-claude")
        try await inches.turn(firstPrompt)
        try await inches.set("HEIGHT", to: 14)
        let shown = DisplayUnits.imperial
        #expect(inches.iterations[1].summary == "HEIGHT \(shown.lengthNumber(millimetres: 10)) → \(shown.lengthNumber(millimetres: 14)) in")

        let millimetres = try Bench("block-claude", units: .metric)
        try await millimetres.turn(firstPrompt)
        try await millimetres.set("HEIGHT", to: 14)
        #expect(millimetres.iterations[1].summary == "HEIGHT 10 → 14 mm")
    }

    @Test func aChangeIsWordedWithItsUnit() {
        let us = Locale(identifier: "en_US")
        let wall = Parameter(name: "WALL", value: .number(1.6), kind: .length, unit: "mm")
        #expect(Words.change(wall, to: .number(2), in: .imperial, locale: us) == "WALL 0.063 → 0.079 in")
        #expect(Words.change(wall, to: .number(2), in: .metric, locale: us) == "WALL 1.6 → 2 mm")
        let length = Parameter(name: "LENGTH", value: .number(100), kind: .length, unit: "mm")
        #expect(Words.change(length, to: .number(120), in: .imperial, locale: us) == "LENGTH 3.94 → 4.72 in")
        // What is not a length is the same in both.
        let count = Parameter(name: "DIVIDERS", value: .number(2), kind: .count)
        #expect(Words.change(count, to: .number(3), in: .imperial, locale: us) == "DIVIDERS 2 → 3")
        let angle = Parameter(name: "TILT", value: .number(30), kind: .angle, unit: "deg")
        #expect(Words.change(angle, to: .number(45), in: .imperial, locale: us) == "TILT 30 → 45°")
        let flag = Parameter(name: "LID", value: .flag(false), kind: .flag)
        #expect(Words.change(flag, to: .flag(true), in: .metric, locale: us) == "LID off → on")
        #expect(Words.changeAction(["WALL"]) == "Change WALL")
        #expect(Words.changeAction(["WALL", "LENGTH"]) == "Change 2 Parameters")
    }

    @Test func aDragIsOneIterationAndOnlyItsNewestValueIsBuilt() async throws {
        let bench = try Bench("block-claude")
        try await bench.turn(firstPrompt)

        for value in [11.0, 12, 13] { bench.session.setParameter("HEIGHT", to: .number(value)) }
        bench.session.setParameter("LENGTH", to: .number(50))
        try await bench.settle()

        #expect(bench.iterations.count == 2)
        #expect(bench.state.size == [50, 20, 13])
        #expect(bench.undo.undoActionName == "Change 2 Parameters")
        #expect(bench.iterations[1].parameters["LENGTH"] == .number(50))
        #expect(await bench.engine.calls.filter { $0 == "live" }.count == 1)
        #expect(await bench.engine.calls.filter { $0 == "apply" }.count == 1)
    }

    @Test func aValueThatDoesNotBuildIsReportedAndTheLastGoodPartStays() async throws {
        let bench = try Bench("block-claude")
        try await bench.turn(firstPrompt)
        await bench.engine.setDoesNotBuild("HEIGHT", at: 0)
        let code = bench.package.code

        try await bench.set("HEIGHT", to: 0)

        #expect(bench.iterations.count == 1, "a value that does not build never becomes an iteration")
        #expect(bench.state.failedValue == FailedValue(parameter: "HEIGHT", value: .number(0), message: "ValueError: HEIGHT = 0 leaves no solid"))
        #expect(bench.state.pendingValues == ["HEIGHT": .number(0)], "the control keeps the value, with the reason beside it")
        #expect(bench.state.size == [40, 20, 10])
        #expect(bench.state.mesh != nil)
        #expect(bench.package.code == code)
        #expect(bench.codeInWorkingFolder == code)
        #expect(bench.state.activity == Activity(.failed, "This value does not build"))
        #expect(await !bench.engine.calls.contains("apply"))
        #expect(bench.session.allowsUndo, "it does not lock the rest of the app")

        // A value that builds takes its place.
        try await bench.set("HEIGHT", to: 12)
        #expect(bench.state.failedValue == nil)
        #expect(bench.state.pendingValues.isEmpty)
        #expect(bench.iterations.count == 2)
        #expect(bench.state.size == [40, 20, 12])
    }

    @Test func aValueThatDoesNotBuildDoesNotHoldBackTheOthers() async throws {
        let bench = try Bench("block-claude")
        try await bench.turn(firstPrompt)
        await bench.engine.setDoesNotBuild("HEIGHT", at: 0)

        try await bench.set("LENGTH", to: 60)
        bench.session.setParameter("WIDTH", to: .number(30))
        bench.session.setParameter("HEIGHT", to: .number(0))
        try await bench.settle()

        #expect(bench.iterations.count == 3)
        #expect(bench.state.size == [60, 30, 10])
        #expect(bench.state.failedValue?.parameter == "HEIGHT")
        #expect(bench.state.pendingValues == ["HEIGHT": .number(0)])
        #expect(bench.package.code.contains("HEIGHT = 10"))
    }

    @Test func theControlsAreLockedWhileTheAgentWorks() async throws {
        let bench = try Bench("block-claude", pace: .milliseconds(2))
        try await bench.turn(firstPrompt)
        bench.session.send(Prompt("Make the hole 8 mm."))
        #expect(bench.state.parametersLocked)

        bench.session.setParameter("HEIGHT", to: .number(14))
        #expect(bench.state.pendingValues.isEmpty)
        try await bench.settle()

        #expect(!bench.state.parametersLocked)
        #expect(bench.iterations.map(\.kind) == [.agent, .agent])
        #expect(bench.package.code.contains("HEIGHT = 10"))
    }

    @Test func aChangeStillPendingIsRecordedBeforeThePromptThatFollowsIt() async throws {
        let bench = try Bench("block-claude")
        try await bench.turn(firstPrompt)

        bench.session.setParameter("HEIGHT", to: .number(14))
        bench.session.send(Prompt("Make the hole 8 mm."))
        try await bench.settle()

        #expect(bench.iterations.map(\.kind) == [.agent, .tweak, .agent])
        // The agent is told what the user did, in the code's own millimetres.
        let sent = await bench.launcher.sessions[0].notes.compactMap { if case .prompt(let text) = $0 { text } else { nil } }.last
        #expect(sent == "Make the hole 8 mm.\n\nSince your last turn, in the app: The user changed HEIGHT from 10 to 14 with the app’s controls, and the code has the new value.")
        #expect(bench.session.record.notesForAgent.isEmpty, "it is told once")
    }

    @Test func aChangeMarksTheDesignAsTweakedUntilAnAgentWritesTheCodeAgain() async throws {
        let bench = try Bench("block-claude")
        try await bench.turn(firstPrompt)
        #expect(!bench.session.record.tweaked)
        try await bench.set("HEIGHT", to: 14)
        #expect(bench.session.record.tweaked)
        try await bench.undoOnce()
        #expect(!bench.session.record.tweaked)
        try await bench.redoOnce()
        #expect(bench.session.record.tweaked)
        try await bench.turn("Make the hole 8 mm.")
        #expect(!bench.session.record.tweaked)
    }
}
