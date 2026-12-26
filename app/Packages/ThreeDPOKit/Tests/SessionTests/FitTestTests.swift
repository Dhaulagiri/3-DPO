import Core
import DesignDocument
import Foundation
import TestSupport
import Testing

@testable import Session

/// The fit test piece: made beside the design, from the script an agent wrote, and never part of it.
@MainActor @Suite struct FitTestTests {
    static let box = Script.block(40, 20, 10, extra: "LID_CLEARANCE = 0.2")
    static let script = "CLEARANCE = \"LID_CLEARANCE\"\n"

    /// A box with a lid whose fit an agent has said how to test, without having made the piece.
    private func bench(_ script: String = FitTestTests.script, then more: [[Script.Step]] = [], picture: Bool = false) async throws -> Bench {
        let first = [Script.started("s"), Script.write(Self.box), Script.write(script, to: "designs/block/fit_test.py"), Script.build, Script.ended()]
        let bench = try Bench(scripts: [try Script.session(turns: [first] + more)], picture: picture)
        try await bench.turn("A box with a lid")
        return bench
    }

    private func make(_ bench: Bench, around: Double? = nil) async throws {
        bench.session.makeFitTest(around: around)
        try await bench.settle()
    }

    private func results(_ bench: Bench) async -> [ToolResult] {
        await bench.launcher.sessions[0].notes.compactMap { if case .tool(_, let result) = $0 { result } else { nil } }
    }

    // MARK: making it

    @Test func theAppMakesItFromTheScriptWithoutAnAgent() async throws {
        let bench = try await bench(picture: true)
        #expect(bench.state.fitTestParameter == "LID_CLEARANCE" && bench.state.fitTest == nil)
        let sentBefore = await bench.sent()
        bench.session.makeFitTest(around: nil)
        #expect(bench.state.isMakingFitTest)
        try await bench.settle()

        let test = try #require(bench.state.fitTest)
        #expect(!bench.state.isMakingFitTest && bench.state.fitTestProblem == nil)
        #expect(test.parameter == "LID_CLEARANCE" && test.clearances == [0.1, 0.15, 0.2, 0.25, 0.3])
        #expect(test.picture != nil)
        #expect(await bench.sent() == sentBefore)
        try await make(bench, around: 0.45)
        #expect(bench.state.fitTest?.clearances == [0.35, 0.4, 0.45, 0.5, 0.55])
    }

    @Test func nothingOfTheDesignIsTouched() async throws {
        let bench = try await bench()
        bench.session.setTitle("Tea Box")
        let before = (bench.package.head, bench.iterations.count, bench.codeInWorkingFolder, bench.state.sliceSummary, bench.package.transcript.count)
        let file = try #require(bench.state.printFile), calls = await bench.engine.calls
        try await make(bench)

        #expect(before == (bench.package.head, bench.iterations.count, bench.codeInWorkingFolder, bench.state.sliceSummary, bench.package.transcript.count))
        #expect(bench.state.printFile == file)
        #expect(try Data(contentsOf: file.file) == Data("fake sliced file".utf8))
        #expect(await bench.engine.calls == calls, "it has an engine of its own")
        #expect(!bench.undo.canRedo)
        let piece = try #require(bench.state.fitTest?.printFile)
        #expect(piece.name == "Tea Box fit test piece" && piece.file.lastPathComponent == "block-fit-test.gcode.3mf")
        #expect(piece.file.deletingLastPathComponent().lastPathComponent.hasSuffix("-print"), "the app's own copy")
        #expect(try Data(contentsOf: piece.file) == Data("fake sliced fit test piece".utf8))
    }

    @Test func itIsOfferedOnlyForTheDesignItWasMadeOf() async throws {
        let bench = try await bench()
        try await make(bench)
        let test = try #require(bench.state.fitTest)
        try await bench.set("LENGTH", to: 50)
        #expect(bench.state.fitTest == nil)
        try await bench.undoOnce()
        #expect(bench.state.fitTest == test, "undo brings back the design it is of")
        bench.session.setPrinter(PrinterSettings(model: "Bambu Lab A1", nozzle: "0.4", plate: "Cool Plate", process: "0.20mm Standard", filament: "Bambu PLA Basic"))
        try await bench.settle()
        #expect(bench.state.fitTest == nil, "it was sliced for another printer")
    }

    @Test func withoutAScriptThereIsNothingToMake() async throws {
        let bench = try Bench(scripts: [try Script.session(turns: [[Script.started("s"), Script.write(Self.box), Script.build, Script.ended()]])])
        try await bench.turn("A box with a lid")
        #expect(bench.state.fitTestParameter == nil && bench.state.clearances.map(\.name) == ["LID_CLEARANCE"])
        try await make(bench)
        #expect(bench.state.fitTest == nil && bench.engines.all.count == 1)
    }

    @Test func aScriptThatDoesNotWorkSaysWhyAndTheNextTryClearsIt() async throws {
        let bench = try await bench(Self.script + "# FAKE_BUILD_ERROR\n", then: [[Script.write(Self.script, to: "designs/block/fit_test.py"), Script.ended()]])
        try await make(bench)
        #expect(bench.state.fitTestProblem?.contains("cannot make this fit test piece") == true)
        #expect(bench.state.fitTest == nil && bench.state.printFile != nil && bench.state.activity.phase == .idle)
        try await bench.turn("Fix the test piece")
        try await make(bench)
        #expect(bench.state.fitTestProblem == nil && bench.state.fitTest != nil)
    }

    // MARK: the document

    @Test func theScriptIsKeptWithTheDesignAndIsNoIteration() async throws {
        let bench = try await bench(then: [[Script.write(Self.script + "# smaller\n", to: "designs/block/fit_test.py"), Script.ended()]])
        try await bench.turn("Make the test piece smaller")
        #expect(bench.iterations.count == 1)
        #expect(bench.package.sourceFile(FitTest.script) == Data((Self.script + "# smaller\n").utf8))

        let reopened = try await bench.reopened(removingWorkingFolder: true)
        try await reopened.settle()
        #expect(reopened.state.fitTestParameter == "LID_CLEARANCE")
        try await make(reopened)
        #expect(reopened.state.fitTest != nil)
        await reopened.session.close(removingWorkingFolder: true)
        #expect(!FileManager.default.fileExists(atPath: reopened.session.fitTestFolder.path))
    }

    @Test func aLinkInPlaceOfTheScriptIsNotFollowed() async throws {
        let bench = try await bench()
        let secret = bench.folder.appending(component: "secret.txt"), place = bench.workingFolder.appending(components: "designs", "block", "fit_test.py")
        try Self.script.write(to: secret, atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: place)
        try FileManager.default.createSymbolicLink(at: place, withDestinationURL: secret)
        try await make(bench)
        #expect(bench.state.fitTest == nil && bench.state.fitTestParameter == nil)
    }

    // MARK: the agent's tool

    @Test func theAgentIsToldWhatEachPieceTriesAndWhereToLook() async throws {
        let bench = try await bench(then: [[Script.call(AgentTools.fitTest, ["around_mm": 0.3]), Script.ended()], [Script.call(AgentTools.fitTest, ["around_mm": -1]), Script.ended()]])
        try await bench.turn("Make a fit test piece")
        let result = try #require(await results(bench).last)
        #expect(!result.isError)
        #expect(result.text.contains("Fit test piece for LID_CLEARANCE: 90 x 40 x 6 mm"))
        #expect(result.text.contains("1 dot: 0.2 mm") && result.text.contains("5 dots: 0.4 mm"))
        #expect(result.text.contains("the design was not changed") && !result.text.contains("warning"))
        #expect(result.text.contains("preview: designs/block/out/fit-test/preview.png"))
        #expect(FileManager.default.fileExists(atPath: bench.workingFolder.appending(path: "designs/block/out/fit-test/preview.png").path))
        #expect(bench.state.fitTest?.clearances.first == 0.2 && bench.iterations.count == 1)
        #expect(Words.tool(AgentTools.qualifiedName(AgentTools.fitTest), [:]).done == "Made the fit test piece")

        try await bench.turn("Tighter")
        #expect(await results(bench).last?.text == "around_mm is a clearance in millimeters, from 0 to 10.")
    }

    @Test func thePreviewIsNotWrittenThroughALink() async throws {
        let bench = try await bench(then: [[Script.call(AgentTools.fitTest), Script.ended()]])
        let elsewhere = bench.folder.appending(component: "elsewhere"), out = bench.workingFolder.appending(components: "designs", "block", "out", "fit-test")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: out, withDestinationURL: elsewhere)
        try await bench.turn("Make a fit test piece")
        #expect(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path).isEmpty)
        #expect(FileManager.default.fileExists(atPath: out.appending(component: "preview.png").path))
    }

    @Test func withoutTheScriptTheAgentIsSentToTheGuide() async throws {
        let bench = try Bench(scripts: [try Script.session(turns: [[Script.started("s"), Script.write(Self.box), Script.build, Script.call(AgentTools.fitTest), Script.ended()]])])
        try await bench.turn("A box with a lid, and a test piece")
        let result = try #require(await results(bench).last)
        #expect(result.isError && result.text.contains("FIT-GUIDE.md"))
        #expect(!bench.state.isMakingFitTest)
    }

    @Test func aLongPrintIsPointedOut() {
        let build = FitTestBuild(parameter: "PEG_CLEARANCE", clearances: [0, 0.05], how: "", size: [90, 40, 6], checks: [], mesh: MeshFixtures.box(size: [1, 1, 1]))
        let slice = SliceSummary(seconds: 1801, grams: 9, metres: 3, layers: 30, presets: SlicePresets(machine: "", process: "", plate: ""))
        #expect(AgentText.fitTest(build, slice, preview: nil).contains("well under 30 minutes"))
    }

    @Test func closingTheDesignStopsIt() async throws {
        let bench = try await bench()
        bench.session.makeFitTest(around: nil)
        await bench.session.close()
        try await bench.wait("it to stop") { !bench.session.isBusy }
        #expect(bench.state.fitTest == nil)
    }
}
