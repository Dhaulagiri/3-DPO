import Core
import DesignDocument
import Foundation
@testable import Session
import TestSupport
import Testing

/// An object cut into pieces that print separately. The design's code stays the whole of it, and each
/// bed of the pieces is a print file of its own.
@MainActor @Suite struct SplitTests {
    private static func slice() -> Script.Step { .step(.tool(.init(name: AgentTools.slice.name))) }

    /// A shelf that is too long for the printer.
    private static func bench(_ code: String = Script.block(400, 100, 20), then later: [[Script.Step]] = []) async throws -> Bench {
        let first = [Script.started("s"), Script.write(code), Script.build, Script.ended()]
        let bench = try Bench(scripts: [try Script.session(turns: [first] + later.map { $0 + [Script.ended()] })])
        bench.session.setPrinter(PrinterSettings(model: "Bambu Lab P2S", nozzle: "0.4", plate: "Textured PEI Plate", process: "0.20mm Standard", filament: "Bambu PLA Basic"))
        bench.session.setTitle("Shelf")
        try await bench.turn("A shelf")
        return bench
    }

    private static func change(_ change: SplitChange, _ bench: Bench) async throws {
        bench.session.changeSplit(change)
        try await bench.settle()
    }

    @Test func anObjectThatIsTooBigIsSplitSlicedBedByBedAndUndoneAsOneStep() async throws {
        let bench = try await Self.bench(), code = bench.codeInWorkingFolder
        #expect(bench.state.isOnlyTooBig && bench.state.hasPart && bench.state.printFile == nil)
        #expect(bench.state.activity.text == "Too big to print in one piece")

        bench.session.changeSplit(.chooseCuts)
        #expect(bench.state.isSplitting)
        try await bench.settle()
        #expect(bench.state.split == SplitChoice(cuts: [SplitCut(.x, at: 0)]) && !bench.state.isSplitting && bench.state.splitProblem == nil)
        #expect(bench.state.splitLayout?.pieces.map(\.name) == ["left", "right"])
        #expect(await bench.engine.splits.count == 1, "they are not cut twice")
        let check = try #require(bench.state.checks.first { $0.name == Check.fitsPrinter })
        #expect(check.status == .ok && check.detail == "in 2 pieces, and each of them fits")

        #expect(await bench.engine.sliceRequests.map(\.source) == [.bed(1), .bed(2)])
        #expect(bench.state.printFile == nil, "no bed is the whole object")
        #expect(bench.state.bedPrints.map(\.bed) == [1, 2] && bench.state.bedPrints.map(\.file.name) == ["Shelf, Bed 1 of 2", "Shelf, Bed 2 of 2"])
        #expect(Set(bench.state.bedPrints.map(\.file.file)).count == 2)
        for print in bench.state.bedPrints {
            #expect(!print.file.file.path.hasPrefix(bench.workingFolder.path + "/"), "where an agent cannot write")
            #expect(try String(contentsOf: print.file.file, encoding: .utf8) == "fake sliced bed \(print.bed)")
        }
        let total = try #require(bench.state.sliceSummary)
        #expect(total.seconds == 7200 && total.grams == 100 && total.beds == 2 && bench.state.sliceIsCurrent)
        #expect(bench.state.activity.line(in: .imperial).hasSuffix("· 2 beds"))
        #expect(bench.iterations.count == 1 && bench.head?.metrics?.slice == total && bench.head?.checksFailed == false)
        #expect(bench.codeInWorkingFolder == code)

        #expect(bench.undo.undoActionName == "Split into Pieces")
        try await bench.undoOnce()
        #expect(bench.state.split == nil && bench.state.splitLayout == nil && bench.state.bedPrints.isEmpty && bench.state.isOnlyTooBig)
        #expect(!bench.state.sliceIsCurrent && bench.head?.checksFailed == true)
        try await bench.redoOnce()
        #expect(bench.state.splitLayout?.pieces.count == 2 && bench.state.bedPrints.count == 2)
    }

    @Test func cutsAreMovedAddedAndRemovedEachAsOneStep() async throws {
        let bench = try await Self.bench()
        try await Self.change(.chooseCuts, bench)
        try await Self.change(.move(0, to: -30), bench)
        #expect(bench.state.split?.cuts == [SplitCut(.x, at: -30)] && bench.undo.undoActionName == "Move Cut")
        #expect(bench.state.splitLayout?.pieces.map { $0.size[0] } == [170, 230] && bench.state.bedPrints.count == 2)
        #expect(bench.state.splitLayout?.distance(of: SplitCut(.x, at: -30)) == 170)

        try await Self.change(.add(.x), bench)
        #expect(bench.state.split?.cuts == [SplitCut(.x, at: -30), SplitCut(.x, at: 85)], "in the middle of the longest piece")
        #expect(bench.state.bedPrints.count == 3)
        try await Self.change(.remove(0), bench)
        #expect(bench.state.split?.cuts == [SplitCut(.x, at: 85)])
        #expect(bench.state.splitProblem == "Piece 1, left, is still too big for the printer." && bench.state.bedPrints.isEmpty && bench.state.checksFailed)
        #expect(bench.state.activity.text == "The pieces cannot be printed as they are cut" && bench.state.splitLayout?.pieces.count == 2, "they can be looked at")
        try await Self.change(.remove(0), bench)
        #expect(bench.state.split?.cuts.count == 1, "the last cut stays")

        try await Self.change(.chooseCuts, bench)
        #expect(bench.state.split?.cuts == [SplitCut(.x, at: 0)] && bench.undo.undoActionName == "Choose New Cuts" && bench.state.bedPrints.count == 2)
        try await Self.change(.pegs(.loose), bench)
        #expect(bench.state.splitLayout?.clearance == 0.25 && bench.state.split?.pegs == .loose && bench.state.bedPrints.count == 2)
        try await bench.undoOnce()
        #expect(bench.state.split?.pegs == .normal && bench.state.splitLayout?.clearance == 0.15)
        #expect(bench.iterations.count == 1)
    }

    @Test func aChangedDesignIsCutInTheSamePlacesOrTheUserIsAsked() async throws {
        let bench = try await Self.bench()
        try await Self.change(.chooseCuts, bench)
        try await Self.change(.move(0, to: 100), bench)
        try await bench.set("WIDTH", to: 120)
        #expect(bench.state.split?.cuts == [SplitCut(.x, at: 100)] && bench.state.splitLayout?.pieces.first?.size == [300, 120, 20])
        try await bench.set("LENGTH", to: 280)
        #expect(bench.state.splitProblem == nil && bench.state.bedPrints.count == 2 && bench.head?.metrics?.slice?.beds == 2)

        // It now ends before the cut.
        try await bench.set("LENGTH", to: 180)
        #expect(bench.state.split?.cuts == [SplitCut(.x, at: 100)], "nothing is cut elsewhere by itself")
        #expect(bench.state.splitProblem == "Cut 1 does not go through the object." && bench.state.splitLayout == nil && bench.state.bedPrints.isEmpty)
        #expect(bench.state.hasPart && bench.state.checksFailed)
        try await Self.change(.stop, bench)
        #expect(bench.state.split == nil && bench.state.splitProblem == nil && bench.state.printFile != nil && !bench.state.checksFailed, "it fits now")
        #expect(bench.state.sliceSummary?.beds == nil)
        // An object that fits can be split too.
        try await Self.change(.chooseCuts, bench)
        #expect(bench.state.split?.cuts == [SplitCut(.x, at: 0)] && bench.state.printFile == nil && bench.state.bedPrints.count == 2)
    }

    @Test func aRefusalToSplitIsSaidAndChangesNothing() async throws {
        let bench = try await Self.bench()
        await bench.engine.setSplitError("SliceError: The model is not closed, so it cannot be cut.")
        try await Self.change(.chooseCuts, bench)
        #expect(bench.state.split == nil && bench.state.splitProblem == "The model is not closed, so it cannot be cut." && !bench.state.isSplitting)
        #expect(!bench.undo.undoActionName.contains("Split"))
    }

    @Test func copiesWaitUntilTheObjectIsInOnePieceAgain() async throws {
        let bench = try await Self.bench(Script.block(100, 60, 20))
        bench.session.setCopies(3)
        try await bench.settle()
        #expect(bench.state.shownCopies.count == 2)
        try await Self.change(.chooseCuts, bench)
        #expect(bench.state.copies == 3 && bench.state.shownCopies.isEmpty && !bench.state.canAddCopy && !bench.state.canPrintWith)
        #expect(await bench.engine.sliceRequests.suffix(2).allSatisfy { $0.copies == 1 && $0.others.isEmpty })
        bench.session.setCopies(5)
        #expect(bench.state.copies == 3)
        try await Self.change(.stop, bench)
        #expect(bench.state.shownCopies.count == 2 && bench.state.printFile?.summary.copies == 3)
    }

    @Test func aBedThatCannotBeSlicedIsSaidAndTheSettingsCutItAgain() async throws {
        let bench = try await Self.bench()
        await bench.engine.setSliceError("the nozzle is too large")
        try await Self.change(.chooseCuts, bench)
        #expect(bench.state.bedPrints.isEmpty && bench.state.activity.text.hasPrefix("Slicing failed: bed 1: the nozzle") && !bench.state.sliceIsCurrent)
        await bench.engine.setSliceError(nil)
        let splits = await bench.engine.splits.count
        bench.session.setQuality(.fine)
        try await bench.settle()
        #expect(bench.state.bedPrints.count == 2 && bench.state.sliceIsCurrent)
        #expect(await bench.engine.splits.count == splits + 1)
        // A color tried and put back.
        bench.session.setPartColour("#FF0000")
        try await bench.settle()
        #expect(bench.state.bedPrints.count == 2)
    }

    @Test func theLayersOfOneBedAreRead() async throws {
        let bench = try await Self.bench()
        try await Self.change(.chooseCuts, bench)
        bench.session.readLayers()
        #expect(bench.state.layers == nil, "there is no print of the whole")
        bench.session.readLayers(ofBed: 2)
        #expect(bench.state.layers == .reading && bench.state.layersBed == 2)
        try await bench.wait("the layers") { bench.state.layers?.layers != nil }
        bench.session.readLayers(ofBed: 1)
        #expect(bench.state.layers == .reading && bench.state.layersBed == 1)
        try await bench.wait("the layers") { bench.state.layers?.layers != nil }
        try await Self.change(.move(0, to: 20), bench)
        #expect(bench.state.layers == nil && bench.state.layersBed == nil)
    }

    @Test func theDocumentKeepsWhereItIsCut() async throws {
        let bench = try await Self.bench()
        try await Self.change(.chooseCuts, bench)
        try await Self.change(.move(0, to: 25), bench)
        let file = try await bench.saved(as: "Shelf")
        let again = try await bench.reopened()
        #expect(again.state.split?.cuts == [SplitCut(.x, at: 25)])
        try await again.settle()
        #expect(again.state.splitLayout?.pieces.count == 2 && again.state.bedPrints.count == 2 && again.state.sliceSummary?.beds == 2)
        // A split design is not added to another one's print.
        let other = try await Self.bench(Script.block())
        other.session.printWith(file)
        try await other.settle()
        #expect(other.state.added.isEmpty && other.state.addProblem == "“Shelf” is split into pieces, and those are printed from its own window.")
    }

    @Test func theAgentIsToldAndKeepsEditingTheWhole() async throws {
        let wider = Script.block(400, 120, 20)
        let bench = try await Self.bench(then: [[Script.write(wider), Self.slice()], [Script.say("ok")]])
        try await Self.change(.chooseCuts, bench)
        try await bench.turn("Make it wider")
        let told = try #require(await bench.sent().last)
        #expect(told.contains(AgentText.splitPrefix) && told.contains("x = 0 mm") && told.contains("do not cut it"))
        #expect(bench.iterations.count == 2 && bench.state.size == [400, 120, 20] && bench.state.bedPrints.count == 2 && bench.state.sliceSummary?.beds == 2)
        try await Self.change(.stop, bench)
        try await bench.turn("Thanks")
        #expect(try #require(await bench.sent().last).contains("in one piece again"))
        let report = AgentText.pieces(nil, problem: "Piece 1 is too big.")
        #expect(report.contains("Tell the user"))
    }

    @Test func aDesignersSettingsAreNotForPieces() async throws {
        let bench = try Bench()
        try await bench.settle()
        await bench.engine.setImport(project: ProjectInfo(plates: [ProjectPlate(index: 1, objects: 1)], filaments: [ProjectFilament(slot: 1, name: "Bambu PLA Basic", colour: "#FFFFFF")], layerCommands: 0))
        let file = bench.folder.appending(component: "model.3mf")
        try Data("a project".utf8).write(to: file)
        bench.session.importModel(from: file)
        try await bench.settle()
        #expect(bench.state.projectPrint?.choice == .designers)
        try await Self.change(.chooseCuts, bench)
        #expect(bench.state.projectPrint?.choice == .apps && bench.state.bedPrints.count == 2, "its designer laid out one")
        bench.session.chooseProjectSettings(.designers)
        #expect(bench.state.projectPrint?.choice == .apps)
        try await Self.change(.stop, bench)
        #expect(bench.state.projectPrint?.choice == .designers && bench.state.printFile != nil)
    }
}
