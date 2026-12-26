import Core
import DesignDocument
import Foundation
@testable import Session
import TestSupport
import Testing

/// Draft, Standard, Fine and Strong: the user's choice, and the agent's.
@MainActor @Suite struct QualityTests {
    private static func slice(_ arguments: JSONValue) -> Script.Step { .step(.tool(.init(name: AgentTools.slice.name, arguments: arguments))) }

    /// A block that has been built and sliced, with what each later turn does.
    private static func bench(_ later: [[Script.Step]] = []) async throws -> Bench {
        let first = [Script.started("s"), Script.write(Script.block()), Script.build, Script.ended()]
        let bench = try Bench(scripts: [try Script.session(turns: [first] + later.map { $0 + [Script.ended()] })])
        bench.session.setPrinter(PrintAndImportTests.printer)
        try await bench.turn("A block")
        return bench
    }

    private static func answers(_ bench: Bench) async -> [ToolResult] {
        await bench.launcher.sessions[0].notes.compactMap { if case .tool(_, let result) = $0 { result } else { nil } }
    }

    @Test func aQualityIsShownSlicedSavedAndUndoneAsOneStep() async throws {
        let bench = try await Self.bench()
        let standard = try #require(bench.state.sliceSummary), slices = await bench.engine.sliceRequests.count
        #expect(bench.state.printer?.quality == .standard && standard.quality == .standard && bench.state.qualities.count == 4)

        bench.session.setQuality(.strong)
        #expect(bench.state.printer?.quality == .strong && !bench.state.sliceIsCurrent && bench.state.printFile == nil, "at once")
        try await bench.settle()
        let strong = try #require(bench.state.sliceSummary)
        #expect(bench.state.sliceIsCurrent && strong.quality == .strong && strong.grams > standard.grams && strong.seconds > standard.seconds)
        #expect(await bench.engine.sliceRequests.count == slices + 1)
        #expect(bench.iterations.count == 1 && bench.head?.metrics?.slice == strong)
        #expect(bench.package.printerSettings?.contains("quality = \"strong\"") == true)
        #expect(bench.session.record.notesForAgent.last?.contains("Strong, which the user chose") == true)

        #expect(bench.undo.undoActionName == "Change Print Quality")
        try await bench.undoOnce()
        #expect(bench.state.printer?.quality == .standard && !bench.session.record.qualityIsTheUsers)
        #expect(bench.state.sliceIsCurrent && bench.state.sliceSummary == standard && bench.iterations.count == 1)
        try await bench.redoOnce()
        #expect(bench.state.printer?.quality == .strong && bench.session.record.qualityIsTheUsers && bench.state.sliceSummary == strong)

        let again = try await bench.reopened()
        try await again.settle()
        #expect(again.state.printer?.quality == .strong && again.session.record.qualityIsTheUsers && again.state.sliceSummary == strong)
    }

    @Test func anOlderDocumentIsStandardAndNobodysChoice() async throws {
        let bench = try await Self.bench()
        let saved = try JSONEncoder().encode(bench.session.record)
        #expect(!String(decoding: saved, as: UTF8.self).contains("quality"))
        #expect(try !JSONDecoder().decode(SessionRecord.self, from: saved).qualityIsTheUsers)
    }

    @Test func aQualityThePrinterDoesNotHaveIsNotChosen() async throws {
        let bench = try await Self.bench([[Self.slice(["quality": "draft"])]])
        await bench.engine.setMissing(.draft, because: "Draft is not available.")
        bench.session.setQuality(.fine)
        try await bench.settle()
        try await bench.undoOnce()
        bench.session.setQuality(.draft)
        #expect(bench.state.printer?.quality == .standard && !bench.session.isBusy)

        try await bench.turn("A rough one")
        #expect(await Self.answers(bench).last == ToolResult(isError: true, text: "Draft is not available. Nothing was changed."))
        #expect(bench.state.printer?.quality == .standard)
    }

    @Test func theAgentChoosesOneAndTheConversationSaysSo() async throws {
        let bench = try await Self.bench([[Self.slice(["quality": "best"]), Self.slice(["quality": "strong"]), Self.slice([:])]])
        try await bench.turn("It is a hook for a coat")
        let answers = await Self.answers(bench).suffix(3).map(\.self)
        #expect(answers.map(\.isError) == [true, false, false] && answers[0].text.hasPrefix("quality can be draft, standard, fine, strong."))
        #expect(answers[1].text.contains("  quality:  strong") && answers[2].text.contains("  quality:  strong"), "left out, the choice stays")
        #expect(bench.state.printer?.quality == .strong && bench.state.sliceSummary?.quality == .strong && !bench.session.record.qualityIsTheUsers)
        #expect(bench.texts.filter { $0.contains("set Print Quality to Strong for this design") }.count == 1)

        #expect(bench.undo.undoActionName == "Change Print Quality")
        try await bench.undoOnce()
        #expect(bench.state.printer?.quality == .standard && bench.state.sliceSummary?.quality == .standard)
    }

    @Test func whatTheUserChoseStaysUnlessTheyAskForAnother() async throws {
        let bench = try await Self.bench([
            [Self.slice(["quality": "strong"])],
            [Self.slice(["quality": "strong", "quality_asked_for": true])],
        ])
        bench.session.setQuality(.fine)
        try await bench.settle()
        try await bench.turn("It is a hook")
        let kept = try #require(await Self.answers(bench).last)
        #expect(!kept.isError && kept.text.contains("  quality:  fine") && kept.text.contains("the user chose the print quality Fine in the app, so it was kept"))
        #expect(bench.state.printer?.quality == .fine)

        try await bench.turn("Make it strong")
        #expect(bench.state.printer?.quality == .strong && bench.session.record.qualityIsTheUsers, "they asked, so it is theirs")
    }

    @Test func aProjectPrintedAsDesignedKeepsItsDesigners() async throws {
        let bench = try Bench(scripts: [try Script.session(turns: [[Script.started("s"), Self.slice(["quality": "strong"]), Script.ended()]])])
        bench.session.setPrinter(PrintAndImportTests.printer)
        try await bench.settle()
        await bench.engine.setImport(project: ProjectInfo(plates: [ProjectPlate(index: 1, objects: 1)], filaments: [ProjectFilament(slot: 1, name: "Bambu PLA Basic", colour: "#FFFFFF")], layerCommands: 0))
        let file = bench.folder.appending(component: "box.3mf")
        try Data("a project".utf8).write(to: file)
        bench.session.importModel(from: file)
        try await bench.settle()
        #expect(bench.state.projectPrint?.choice == .designers && bench.state.sliceSummary?.quality == nil)

        bench.session.setQuality(.strong)
        #expect(bench.state.printer?.quality == .standard && !bench.session.isBusy)
        try await bench.turn("Is it strong?")
        #expect(await Self.answers(bench).last?.text.contains("so its print quality was left alone") == true)
        #expect(bench.state.printer?.quality == .standard)

        // With the app's own settings it counts, and going back to the designer's leaves it.
        bench.session.chooseProjectSettings(.apps)
        bench.session.setQuality(.strong)
        try await bench.settle()
        #expect(bench.state.sliceSummary?.quality == .strong)
        bench.session.chooseProjectSettings(.designers)
        try await bench.settle()
        #expect(bench.state.sliceSummary?.quality == nil && bench.state.sliceIsCurrent && bench.state.printer?.quality == .strong)
    }

    @Test func nothingIsChosenDuringATurnOrWhileAnEarlierIterationIsLookedAt() async throws {
        let bench = try await Self.bench()
        try await bench.set("LENGTH", to: 60)
        bench.session.preview(bench.iterations[0].id)
        bench.session.setQuality(.draft)
        #expect(bench.state.printer?.quality == .standard)
    }
}
