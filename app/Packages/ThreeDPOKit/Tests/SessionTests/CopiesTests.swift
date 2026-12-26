import Core
import DesignDocument
import Foundation
@testable import Session
import TestSupport
import Testing

/// Several of the design at once: the count is the app's, and the code stays one object.
@MainActor @Suite struct CopiesTests {
    private static func bench(_ code: String = Script.block()) async throws -> Bench {
        let bench = try Bench(scripts: [try Script.session(turns: [[Script.started("s"), Script.write(code), Script.build, Script.ended()]])])
        bench.session.setPrinter(PrinterSettings(model: "Bambu Lab P2S", nozzle: "0.4", plate: "Textured PEI Plate", process: "0.20mm Standard", filament: "Bambu PLA Basic"))
        try await bench.turn("A block")
        return bench
    }

    @Test func aCountIsShownSlicedSavedAndUndoneAsOneStep() async throws {
        let bench = try await Self.bench()
        let one = try #require(bench.state.sliceSummary), code = bench.codeInWorkingFolder
        #expect(bench.state.copies == 1 && bench.state.placement == nil && one.copies == 1)

        bench.session.setCopies(4)
        #expect(bench.state.copies == 4 && !bench.state.sliceIsCurrent && bench.state.printFile == nil, "at once")
        try await bench.settle()
        #expect(bench.state.shownCopies == [[-46, 0], [-92, 0], [-138, 0]])
        #expect(await bench.engine.sliceRequests.last == SliceRequest(copies: 4))
        #expect(bench.state.sliceIsCurrent && bench.state.printFile?.summary.copies == 4)
        #expect(bench.state.activity.line(in: .imperial).contains("· 4 copies"))
        #expect(try #require(bench.state.sliceSummary).grams > 3 * one.grams)
        #expect(bench.state.size == [40, 20, 10], "the size is of one")
        #expect(bench.iterations.count == 1 && bench.codeInWorkingFolder == code)
        #expect(bench.head?.metrics?.slice?.copies == 4)
        #expect(bench.session.record.notesForAgent.last?.contains("4 copies") == true)

        #expect(bench.undo.undoActionName == "Change Copies")
        try await bench.undoOnce()
        #expect(bench.state.copies == 1 && bench.state.shownCopies.isEmpty && bench.state.sliceSummary == one && bench.state.sliceIsCurrent)
        try await bench.redoOnce()
        #expect(bench.state.copies == 4 && bench.state.sliceSummary?.copies == 4)
    }

    @Test func eachPasteAddsOneAndASeriesOfThemIsSlicedOnce() async throws {
        let bench = try await Self.bench()
        let slices = await bench.engine.sliceRequests.count
        for _ in 1...3 { bench.session.pasteCopy() }
        try await bench.settle()
        #expect(bench.state.copies == 4 && bench.undo.undoActionName == "Paste Copy")
        #expect(await bench.engine.sliceRequests.count == slices + 1)
        try await bench.undoOnce()
        #expect(bench.state.copies == 3 && bench.state.sliceSummary?.copies == 3)
    }

    @Test func aChangeToTheDesignIsAChangeToEveryCopy() async throws {
        let bench = try await Self.bench()
        bench.session.setCopies(2)
        try await bench.set("LENGTH", to: 60)
        #expect(bench.state.shownCopies == [[-66, 0]], "they move apart as it grows")
        #expect(bench.state.sliceSummary?.copies == 2 && bench.state.sliceIsCurrent)
        #expect(bench.iterations.count == 2)

        try await bench.undoOnce()
        #expect(bench.state.copies == 2 && bench.state.shownCopies == [[-46, 0]])
    }

    @Test func copiesThatDoNotFitAreSaidAndNotSliced() async throws {
        let bench = try await Self.bench()
        await bench.engine.setCopiesThatFit(3)
        let slices = await bench.engine.sliceRequests.count
        bench.session.setCopies(5)
        try await bench.settle()
        #expect(bench.state.copies == 5 && bench.state.copiesThatFit == 3 && bench.state.shownCopies.count == 2)
        #expect(bench.state.activity == Activity(.failed, "Only 3 of 5 copies fit on the bed"))
        #expect(bench.state.printFile == nil && !bench.state.sliceIsCurrent)
        #expect(await bench.engine.sliceRequests.count == slices)
        #expect(!bench.state.canAddCopy)
        bench.session.pasteCopy()
        #expect(bench.state.copies == 5)

        bench.session.setCopies(3)
        try await bench.settle()
        #expect(bench.state.copiesThatFit == nil && bench.state.printFile?.summary.copies == 3)
        #expect(!bench.state.canAddCopy, "the bed is full")
    }

    @Test func theAgentIsToldThatTheyDoNotFit() async throws {
        let bench = try Bench(scripts: [try Script.session(turns: [
            [Script.started("s"), Script.write(Script.block()), Script.build, Script.ended()],
            [Script.write(Script.block(60)), Script.slice, Script.ended()],
        ])])
        try await bench.turn("A block")
        await bench.engine.setCopiesThatFit(1)
        bench.session.setCopies(2)
        try await bench.settle()
        try await bench.turn("Longer")
        let answers = await bench.launcher.sessions[0].notes.compactMap { if case .tool(_, let result) = $0 { result?.text } else { nil } }
        #expect(answers.last?.contains("not sliced: Only 1 of 2 copies fit on the bed.") == true)
    }

    @Test func aCountOutOfRangeOrDuringATurnOrAnEarlierIterationIsIgnored() async throws {
        let bench = try await Self.bench()
        for count in [0, -1, CopyPlacement.most + 1, 1] { bench.session.setCopies(count) }
        #expect(bench.state.copies == 1 && !bench.session.isBusy)
        try await bench.set("LENGTH", to: 60)
        bench.session.setCopies(2)
        try await bench.settle()
        bench.session.preview(bench.iterations[0].id)
        #expect(bench.state.shownCopies.isEmpty && !bench.state.canAddCopy)
        bench.session.setCopies(3)
        bench.session.pasteCopy()
        #expect(bench.state.copies == 2)
        bench.session.preview(nil)
        #expect(bench.state.shownCopies.count == 1)
    }

    @Test func theCountIsSavedAndAnOlderDocumentHasOne() async throws {
        let bench = try await Self.bench()
        let before = try JSONEncoder().encode(bench.session.record)
        #expect(!String(decoding: before, as: UTF8.self).contains("copies\":"))
        #expect(try JSONDecoder().decode(SessionRecord.self, from: before).copies == 1)

        bench.session.setCopies(3)
        let again = try await bench.reopened()
        try await again.settle()
        #expect(again.state.copies == 3 && again.state.shownCopies.count == 2 && again.state.sliceSummary?.copies == 3 && again.state.printFile != nil)
    }

    @Test func anImportedProjectInCopiesIsPrintedWithTheAppsSettingsUntilThereIsOneAgain() async throws {
        let bench = try Bench()
        try await bench.settle()
        await bench.engine.setImport(project: ProjectInfo(plates: [ProjectPlate(index: 1, objects: 1)], filaments: [ProjectFilament(slot: 1, name: "Bambu PLA Basic", colour: "#FFFFFF")], layerCommands: 0))
        let file = bench.folder.appending(component: "box.3mf")
        try Data("a project".utf8).write(to: file)
        bench.session.importModel(from: file)
        try await bench.settle()
        #expect(bench.state.projectPrint?.choice == .designers)

        bench.session.setCopies(2)
        try await bench.settle()
        #expect(bench.state.projectPrint?.choice == .apps)
        #expect(await bench.engine.sliceRequests.last == SliceRequest(copies: 2))
        bench.session.chooseProjectSettings(.designers)
        #expect(bench.state.projectPrint?.choice == .apps, "its designer laid out one")

        bench.session.setCopies(1)
        try await bench.settle()
        #expect(bench.state.projectPrint?.choice == .designers)
        #expect(await bench.engine.sliceRequests.last?.source != .design)
    }
}
