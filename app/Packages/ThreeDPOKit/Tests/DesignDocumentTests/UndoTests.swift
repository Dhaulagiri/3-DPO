import Core
@testable import DesignDocument
import Foundation
import Testing

@MainActor
@Suite struct UndoTests {
    let editor = DesignEditor()
    var package: DesignPackage { editor.package }
    var undoManager: UndoManager { editor.undoManager }

    @Test func undoAndRedoCrossAgentTurnsAndTweaks() {
        editor.agentTurn("a clip for a 7 mm cable", code: clip)
        editor.tweak("WIDTH", to: 18)
        let third = editor.tweak("BASE_THICKNESS", to: 4)
        let beforeRewrite = package.code
        editor.agentTurn("start over, simpler", code: rewrite)
        let fifth = editor.tweak("WIDTH", to: 20)

        #expect(undoManager.undoActionName == "Change WIDTH")
        undoManager.undo()
        #expect(package.code == rewrite)
        #expect(undoManager.undoActionName == "Agent Change")
        undoManager.undo()
        #expect(package.code == beforeRewrite, "a whole-file rewrite is undone byte for byte")
        #expect(package.head == third.id)
        undoManager.undo()
        undoManager.undo()
        #expect(package.code == clip)
        undoManager.undo()
        #expect(package.code == "")
        #expect(package.head == nil)
        #expect(!undoManager.canUndo)

        for _ in 0..<5 { undoManager.redo() }
        #expect(package.value("WIDTH") == 20)
        #expect(package.head == fifth.id)
        #expect(package.history.count == 5, "undo and redo record no iterations")
        #expect(package.history.allSatisfy { !$0.undone })
    }

    @Test func undoKeepsTheConversationAndLogsItself() {
        editor.agentTurn("make a clip", code: clip)
        editor.agentTurn("start over", code: rewrite)
        undoManager.undo()
        undoManager.redo()
        #expect(package.log == ["make a clip", "done", "#1", "start over", "done", "#2", "Undid Agent Change.", "Redid Agent Change."])
    }

    /// Live values go to the engine and never reach the document.
    @Test func aSliderDragIsOneIterationAndOneUndoStep() {
        editor.agentTurn("clip", code: clip)
        var dragged = package.code
        for width in 16...22 { dragged = setting("WIDTH", to: width, in: dragged) }
        editor.record(NewIteration(kind: .tweak, summary: "WIDTH 16 → 22", code: dragged), actionName: "Change WIDTH")
        #expect(package.history.count == 2)
        #expect(package.value("WIDTH") == 22)
        undoManager.undo()
        #expect(package.code == clip)
    }

    @Test func aNewEditAfterUndoDropsRedoAndMarksTheUndoneIteration() {
        let first = editor.agentTurn("clip", code: clip)
        let second = editor.agentTurn("start over", code: rewrite)
        undoManager.undo()
        #expect(package.iteration(second.id)?.undone == false, "redo can still bring it back")
        let third = editor.tweak("WIDTH", to: 19)
        #expect(!undoManager.canRedo)
        #expect(third.parent == first.id)
        #expect(package.history.map(\.undone) == [false, true, false])
        #expect(package.code(of: second.id) == rewrite, "it is still in the history")
        #expect(package.lineage(of: third.id) == [third.id, first.id])
    }

    @Test func twoIterationsInOnePassOfTheRunLoopAreTwoUndoSteps() {
        #expect(undoManager.groupsByEvent, "as in the app")
        editor.agentTurn("clip", code: clip)
        editor.tweak("WIDTH", to: 20)
        undoManager.undo()
        #expect(package.code == clip)
        #expect(undoManager.groupsByEvent)
    }

    @Test func anEditorThatIsReplacedTakesItsUndoStepsWithIt() {
        let undoManager = UndoManager()
        var editor: DesignEditor? = DesignEditor(package: DesignPackage(), undoManager: undoManager)
        editor?.agentTurn("clip", code: clip)
        #expect(undoManager.canUndo)
        editor = nil
        #expect(!undoManager.canUndo)
    }

    @Test func everyChangeIsReportedIncludingUndo() {
        var changes: [DesignPackage.Change] = []
        package.onChange = { changes.append($0) }
        let first = editor.record(NewIteration(kind: .tweak, summary: "", code: clip))
        undoManager.undo()
        undoManager.redo()
        package.append(TranscriptItem(.note("hello")))
        package.setPinned(true, for: first.id)
        package.setPinned(true, for: first.id)
        #expect(changes == [.iterationAdded(first.id), .headMoved, .headMoved, .transcript, .details])
    }
}

@MainActor
@Suite struct GoBackTests {
    let editor = DesignEditor()
    var package: DesignPackage { editor.package }

    @Test func goingBackThenContinuingKeepsLaterIterations() throws {
        editor.agentTurn("clip", code: clip)
        for (i, width) in (17...21).enumerated() { editor.tweak("WIDTH", to: width, metrics: metrics(30, 2000 + Double(i))) }
        let third = package.history[2]
        let seventh = try #require(editor.restore(third.id))
        #expect(package.value("WIDTH") == 18)
        let eighth = editor.tweak("CABLE_DIAMETER", to: 8)

        #expect(package.history.count == 8, "nothing after #3 was removed")
        #expect(package.history.allSatisfy { !$0.undone }, "going back is a step on top, not an undo")
        #expect(seventh.kind == .restore)
        #expect(seventh.restoredFrom == third.id)
        #expect(seventh.metrics == third.metrics)
        #expect(seventh.summary == "Went back to #3")
        #expect(package.lineage(of: eighth.id) == package.history.map(\.id).reversed(), "one straight line")

        editor.undoManager.undo()
        #expect(editor.undoManager.undoActionName == "Go Back to #3")
        editor.undoManager.undo()
        #expect(package.value("WIDTH") == 21)
    }

    @Test func goingBackAgainAndAgainKeepsGoingBack() throws {
        editor.agentTurn("clip", code: clip)
        for width in 17...19 { editor.tweak("WIDTH", to: width) }
        for expected in [18.0, 17, 16] {
            editor.restore(try #require(package.iterationBeforeHead))
            #expect(package.value("WIDTH") == expected)
        }
        #expect(package.iterationBeforeHead == nil)
    }

    @Test func comparesTwoIterations() throws {
        let first = editor.agentTurn("clip", code: clip, metrics: metrics(30, 2272))
        let second = editor.tweak("WIDTH", to: 20, metrics: metrics(30, 2840))
        let third = editor.agentTurn("start over", code: rewrite, metrics: metrics(34, 2600))

        let tweak = try #require(package.compare(first.id, second.id))
        #expect(tweak.parameters == [.init(name: "WIDTH", from: .number(16), to: .number(20))])
        #expect(tweak.removedLines == ["WIDTH = 16  # 8..40"])
        #expect(tweak.insertedLines == ["WIDTH = 20"])
        #expect(tweak.volumeDelta == 568)

        let big = try #require(package.compare(second.id, third.id))
        #expect(big.sizeDelta == [4, 0, 0])
        #expect(big.parameters.contains(.init(name: "LENGTH", from: nil, to: .number(34))))
        #expect(big.parameters.contains { $0.name == "HOLDER_WALL" && $0.to == nil })
        #expect(big.removedLines.count > 30)
    }

    @Test func anAgentIterationPointsAtItsPrompt() throws {
        editor.agentTurn("clip", code: clip)
        let second = editor.agentTurn("start over", code: rewrite)
        let turn = try #require(second.turn)
        #expect(package.log[turn] == "start over")
        #expect(editor.tweak("WIDTH", to: 3).turn == nil)
    }
}
