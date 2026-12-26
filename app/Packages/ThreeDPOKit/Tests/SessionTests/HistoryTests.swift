import Core
import DesignDocument
import Foundation
import TestSupport
import Testing

@testable import Session

/// Going back, looking at an earlier iteration, and undo and redo of everything that makes an iteration.
@MainActor
@Suite struct HistoryTests {
    /// The recorded block after its two turns: a 6 mm hole, then 8 mm.
    private func twoTurns() async throws -> Bench {
        let bench = try Bench("block-claude")
        try await bench.turn(firstPrompt)
        try await bench.turn("Make the hole 8 mm.")
        return bench
    }

    private func hole(_ bench: Bench) -> ParameterValue? {
        bench.state.parameters.first { $0.name == "HOLE_DIAMETER" }?.value
    }

    @Test func thePartsFacesAreNamedUntilAnEarlierOneIsOnScreen() async throws {
        let bench = try await twoTurns()
        #expect(bench.state.shownFaces.map(\.label).first == "Flat face on the left")
        #expect(bench.state.shownFaces.count == bench.state.mesh?.faces.count)
        bench.session.preview(bench.iterations[0].id)
        try await bench.settle()
        #expect(bench.state.shownFaces.isEmpty)
        bench.session.preview(nil)
        try await bench.settle()
        #expect(bench.state.shownFaces.count == 6)
        // Undone to before there was a part.
        bench.undo.undo()
        bench.undo.undo()
        try await bench.settle()
        #expect(bench.state.faces.isEmpty)
    }

    // MARK: go back

    @Test func goingBackAddsAStepAndRemovesNothing() async throws {
        let bench = try await twoTurns()
        let (first, second) = (bench.iterations[0], bench.iterations[1])
        let slices = await bench.engine.calls.filter { $0 == "slice" }.count

        bench.session.goBack()
        try await bench.settle()

        #expect(bench.iterations.count == 3)
        let back = bench.iterations[2]
        #expect(back.kind == .restore)
        #expect(back.restoredFrom == first.id)
        #expect(back.parent == second.id)
        #expect(bench.package.head == back.id)
        #expect(bench.package.code == bench.package.code(of: first.id))
        #expect(bench.codeInWorkingFolder == bench.package.code, "the agent finds the code it would have to change")
        #expect(hole(bench) == .number(6))
        #expect(bench.undo.undoActionName == "Go Back to #1")
        // What was measured then still holds, and is shown at once. It is sliced again only for
        // its print file.
        #expect(bench.state.sliceSummary == first.metrics?.slice)
        #expect(bench.state.sliceIsCurrent)
        #expect(await bench.engine.calls.filter { $0 == "slice" }.count == slices + 1)
        #expect(bench.state.printFile != nil)

        // There is nothing before the first iteration to go back to.
        bench.session.goBack()
        try await bench.settle()
        #expect(bench.iterations.count == 3)
    }

    @Test func goingBackTwiceQuicklyGoesBackTwoSteps() async throws {
        let bench = try await twoTurns()
        try await bench.set("HEIGHT", to: 14)
        for _ in 1...4 { bench.session.goBack() }
        try await bench.settle()
        #expect(bench.iterations.dropFirst(3).map(\.summary) == ["Went back to #2", "Went back to #1"], "and no further than the first")
        #expect(bench.package.code == bench.package.code(of: bench.iterations[0].id))
        #expect(bench.codeInWorkingFolder == bench.package.code)
        #expect(bench.state.activity.text == "Sliced")
    }

    @Test func goingBackWhileAParameterMovesGoesToWhatWasThereBeforeIt() async throws {
        let bench = try await twoTurns()
        bench.session.setParameter("HEIGHT", to: .number(14))
        bench.session.goBack()
        try await bench.settle()
        #expect(bench.iterations.dropFirst(2).map(\.kind) == [.tweak, .restore])
        #expect(bench.head?.restoredFrom == bench.iterations[1].id)
    }

    @Test func restoringTheSameIterationTwiceQuicklyMakesOneStep() async throws {
        let bench = try await twoTurns()
        let first = bench.iterations[0].id
        bench.session.restore(first)
        bench.session.restore(first)
        try await bench.settle()
        #expect(bench.iterations.count == 3)
        #expect(bench.head?.restoredFrom == first)
    }

    @Test func anyEarlierIterationCanBeMadeCurrentAgain() async throws {
        let bench = try await twoTurns()
        try await bench.set("HEIGHT", to: 14)
        let second = bench.iterations[1]

        bench.session.restore(second.id)
        try await bench.settle()

        #expect(bench.iterations.map(\.kind) == [.agent, .agent, .tweak, .restore])
        #expect(bench.iterations[3].restoredFrom == second.id)
        #expect(bench.state.size == [40, 20, 10])
        #expect(hole(bench) == .number(8))
        #expect(!bench.session.record.tweaked)

        // Restoring where the design already is does nothing.
        bench.session.restore(bench.iterations[3].id)
        try await bench.settle()
        #expect(bench.iterations.count == 4)
    }

    @Test func theAgentIsToldThatTheCodeMovedUnderIt() async throws {
        let bench = try await twoTurns()
        bench.session.goBack()
        try await bench.settle()
        try await bench.undoOnce()
        try await bench.redoOnce()
        #expect(bench.session.record.notesForAgent == [
            "The user moved the design through its history: designs/block/part.py now holds iteration 3. Read it again before you change it.",
        ], "only where it ended up")

        try await bench.turn("What now?")
        let sent = await bench.launcher.sessions[0].notes.compactMap { if case .prompt(let text) = $0 { text } else { nil } }.last
        #expect(sent?.hasPrefix("What now?\n\nSince your last turn, in the app: The user moved the design through its history:") == true)
        #expect(bench.session.record.notesForAgent.isEmpty)
    }

    // MARK: an old version of the file

    /// The document as it is now, read as the system hands an old version of its file over.
    private func version(of bench: Bench) throws -> DesignPackage {
        try DesignPackage(fileWrapper: bench.package.fileWrapper())
    }

    /// Restores `version` while `change` is behind other work, or already being built.
    private func expectRestored(
        _ version: DesignPackage, in bench: Bench, past change: () async throws -> Void, _ location: SourceLocation = #_sourceLocation
    ) async throws {
        let (count, other) = (bench.iterations.count, Gate())
        bench.session.work.add { _ in await other.wait() }
        try await change()
        bench.session.restoreVersion(version)
        let restored = try #require(bench.head)
        await other.open()
        try await bench.settle()

        #expect(bench.iterations.count == count + 1, sourceLocation: location)
        #expect(bench.package.head == restored.id, "the design is where the user went back to", sourceLocation: location)
        #expect(bench.package.code == version.code, sourceLocation: location)
        #expect(bench.codeInWorkingFolder == version.code, sourceLocation: location)
        #expect(bench.session.built?.hash == restored.codeHash, sourceLocation: location)
        #expect(bench.state.size == restored.metrics?.size, sourceLocation: location)
        #expect(bench.state.pendingValues.isEmpty, sourceLocation: location)
        #expect(!bench.state.isTurnRunning, sourceLocation: location)
    }

    @Test func aParameterChangeThatWasWaitingIsNotPutOnTopOfARestoredVersion() async throws {
        let bench = try await twoTurns()
        let old = try version(of: bench)
        try await bench.set("HEIGHT", to: 14)
        try await expectRestored(old, in: bench) {
            bench.session.setParameter("HEIGHT", to: .number(16))
            try await bench.wait("the control to be still") { bench.session.commitTimer == nil }
        }
        #expect(!bench.session.record.notesForAgent.contains { $0.contains("to 16") })
    }

    @Test func aTurnThatWasEndingIsNotPutOnTopOfARestoredVersion() async throws {
        let script = try Script.session(turns: [
            [Script.started("s"), Script.write(Script.block()), Script.build, Script.ended()],
            [Script.say("Working."), Script.write(Script.block(50)), Script.ended()],
        ])
        let bench = try Bench(scripts: [script], pace: .milliseconds(30))
        try await bench.turn("A block")
        let old = try version(of: bench)
        try await bench.set("HEIGHT", to: 14)

        bench.session.send(Prompt("Longer"))
        try await bench.wait("the agent to be working") { bench.texts.last == "assistant: Working." }
        try await expectRestored(old, in: bench) {
            try await bench.wait("the turn to be ending") { bench.session.turn?.isEnding == true }
        }
    }

    @Test func aTurnThatEndsAfterAVersionWasRestoredLeavesItAlone() async throws {
        let script = try Script.session(turns: [
            [Script.started("s"), Script.write(Script.block()), Script.build, Script.ended()],
            [Script.say("Working."), .step(.awaitCancel), Script.write(Script.block(50)), Script.ended(.cancelled)],
        ])
        let bench = try Bench(scripts: [script], pace: .milliseconds(30))
        try await bench.turn("A block")
        let old = try version(of: bench)
        try await bench.set("HEIGHT", to: 14)

        bench.session.send(Prompt("Longer"))
        try await bench.wait("the agent to be working") { bench.texts.last == "assistant: Working." }
        try await expectRestored(old, in: bench) {}
    }

    // MARK: undo and redo

    @Test func undoAndRedoOfAnAgentTurn() async throws {
        let bench = try await twoTurns()
        let (first, second) = (bench.iterations[0], bench.iterations[1])

        try await bench.undoOnce()
        #expect(bench.package.head == first.id)
        #expect(bench.state.head == first.id)
        #expect(bench.iterations.count == 2, "undo moves the design and removes no record")
        #expect(bench.package.code.contains("HOLE_DIAMETER = 6"))
        #expect(bench.codeInWorkingFolder == bench.package.code)
        #expect(hole(bench) == .number(6))
        #expect(bench.state.sliceIsCurrent)
        #expect(bench.notes.last == "Undid Agent Change.")
        #expect(bench.undo.canRedo)

        try await bench.redoOnce()
        #expect(bench.package.head == second.id)
        #expect(bench.codeInWorkingFolder?.contains("HOLE_DIAMETER = 8") == true)
        #expect(hole(bench) == .number(8))
        #expect(bench.notes.last == "Redid Agent Change.")
    }

    @Test func undoingTheFirstIterationLeavesAnEmptyDesign() async throws {
        let bench = try await twoTurns()
        try await bench.undoOnce()
        try await bench.undoOnce()

        #expect(bench.package.head == nil)
        #expect(!bench.state.hasPart)
        #expect(bench.state.size == nil)
        #expect(bench.state.parameters.isEmpty)
        #expect(bench.state.checks.isEmpty)
        #expect(bench.state.sliceSummary == nil)
        #expect(bench.codeInWorkingFolder == Bench.template.code)
        #expect(bench.state.activity == .idle)
        #expect(!bench.undo.canUndo)

        try await bench.redoOnce()
        try await bench.redoOnce()
        #expect(bench.package.head == bench.iterations[1].id)
        #expect(bench.state.size == [40, 20, 10])
        #expect(hole(bench) == .number(8))
    }

    @Test func undoAndRedoOfAParameterChange() async throws {
        let bench = try await twoTurns()
        try await bench.set("HEIGHT", to: 14)
        #expect(bench.state.size == [40, 20, 14])

        try await bench.undoOnce()
        #expect(bench.package.head == bench.iterations[1].id)
        #expect(bench.state.size == [40, 20, 10])
        #expect(bench.package.code.contains("HEIGHT = 10"))
        #expect(bench.codeInWorkingFolder == bench.package.code)
        #expect(bench.state.pendingValues.isEmpty)
        #expect(bench.notes.last == "Undid Change HEIGHT.")

        try await bench.redoOnce()
        #expect(bench.package.head == bench.iterations[2].id)
        #expect(bench.state.size == [40, 20, 14])
        #expect(bench.codeInWorkingFolder?.contains("HEIGHT = 14") == true)
    }

    @Test func undoAndRedoOfGoingBack() async throws {
        let bench = try await twoTurns()
        bench.session.goBack()
        try await bench.settle()
        #expect(hole(bench) == .number(6))

        try await bench.undoOnce()
        #expect(bench.package.head == bench.iterations[1].id)
        #expect(hole(bench) == .number(8))
        #expect(bench.iterations.count == 3)
        #expect(bench.notes.last == "Undid Go Back to #1.")

        try await bench.redoOnce()
        #expect(bench.package.head == bench.iterations[2].id)
        #expect(hole(bench) == .number(6))
    }

    @Test func undoWaitsForATurnToEnd() async throws {
        let bench = try Bench("block-claude", pace: .milliseconds(2))
        try await bench.turn(firstPrompt)
        #expect(bench.session.allowsUndo)
        bench.session.send(Prompt("Make the hole 8 mm."))
        #expect(!bench.session.allowsUndo)
        try await bench.settle()
        #expect(bench.session.allowsUndo)
    }

    @Test func aValueThatDidNotBuildIsDroppedByUndo() async throws {
        let bench = try await twoTurns()
        await bench.engine.setDoesNotBuild("HEIGHT", at: 0)
        try await bench.set("HEIGHT", to: 0)
        #expect(bench.state.failedValue != nil)

        try await bench.undoOnce()
        #expect(bench.state.failedValue == nil)
        #expect(bench.state.pendingValues.isEmpty)
        #expect(bench.package.head == bench.iterations[0].id)
    }

    // MARK: looking at an earlier iteration

    @Test func anEarlierIterationCanBeLookedAtWithoutChangingTheDesign() async throws {
        let bench = try Bench("block-claude")
        try await bench.turn(firstPrompt)
        try await bench.set("HEIGHT", to: 14)
        bench.session.selectFace(FacePick(face: 5))
        try await bench.settle()
        let (first, changes) = (bench.iterations[0], bench.changes)

        bench.session.preview(first.id)
        #expect(bench.state.previewing == first.id)
        #expect(bench.state.size == [40, 20, 10], "the size shown is the size of the part on screen")
        #expect(bench.state.parametersLocked)
        #expect(bench.state.selection == nil, "a face of the current part is not a face of that one")
        bench.session.setParameter("HEIGHT", to: .number(20))
        #expect(bench.state.pendingValues.isEmpty)

        bench.session.preview(nil)
        #expect(bench.state.previewing == nil)
        #expect(bench.state.size == [40, 20, 14])
        #expect(bench.state.selection?.face == 5)
        #expect(!bench.state.parametersLocked)
        try await bench.settle()
        #expect(bench.changes == changes, "looking is not a change to the document")
        #expect(bench.iterations.count == 2)
        #expect(bench.engines.all.count == 1)
    }

    @Test func lookingAtTheCurrentIterationIsNotAPreview() async throws {
        let bench = try await twoTurns()
        bench.session.preview(bench.iterations[1].id)
        #expect(bench.state.previewing == nil)
    }

    @Test func aPromptEndsThePreview() async throws {
        let bench = try await twoTurns()
        bench.session.preview(bench.iterations[0].id)
        try await bench.turn("What did I ask?")
        #expect(bench.state.previewing == nil)
        #expect(bench.state.size == [40, 20, 10])
    }

    @Test func anIterationWhoseShapeWasDroppedIsRebuiltToBeLookedAt() async throws {
        let bench = try Bench("block-claude")
        try await bench.turn(firstPrompt)
        // Only the newest ten iterations keep their 3D data.
        for step in 1...11 { try await bench.set("HEIGHT", to: Double(10 + step)) }
        let first = bench.iterations[0]
        #expect(bench.package.cachedFile(PackageLayout.Cached.mesh, of: first.id) == nil)
        let (changes, code) = (bench.changes, bench.codeInWorkingFolder)

        bench.session.preview(first.id)
        #expect(bench.state.previewing == first.id)
        #expect(bench.state.size == [40, 20, 21], "until it is rebuilt, what is on screen is still the current part")
        try await bench.settle()

        #expect(bench.state.size == [40, 20, 10])
        #expect(bench.engines.all.count == 2, "it is built beside the design, by an engine of its own")
        #expect(bench.engines.all[1].fake.design.workingFolder.lastPathComponent == bench.workingFolder.lastPathComponent + "-earlier")
        #expect(bench.codeInWorkingFolder == code, "the design's own folder is left alone")
        #expect(bench.changes == changes)

        bench.session.preview(nil)
        #expect(bench.state.size == [40, 20, 21])
    }

    // MARK: pinning

    @Test func pinningIsSavedAndIsNotAnUndoStep() async throws {
        let bench = try await twoTurns()
        let first = bench.iterations[0]
        let changes = bench.changes
        bench.session.setKept(true, for: first.id)
        #expect(bench.state.iterations[0].kept)
        #expect(bench.changes == changes + 1)
        #expect(bench.undo.undoActionName == "Agent Change")
        bench.session.setKept(false, for: first.id)
        #expect(!bench.state.iterations[0].kept)
    }
}
