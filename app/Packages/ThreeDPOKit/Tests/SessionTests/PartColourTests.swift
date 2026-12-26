import Core
import Foundation
@testable import Session
import TestSupport
import Testing

/// The colour of a part in one piece, as a swatch chooses it.
@MainActor @Suite struct PartColourTests {
    @Test func aPartColourIsSavedSlicedAndUndoneAsOneStep() async throws {
        let bench = try Bench(scripts: [try Script.session(turns: [[Script.started("s"), Script.write(Script.block()), Script.build, Script.ended()]])])
        bench.session.setPrinter(PrinterSettings(model: "Bambu Lab P2S", nozzle: "0.4", plate: "Textured PEI Plate", process: "0.20mm Standard", filament: "Bambu PLA Basic"))
        try await bench.turn("A block")
        try await bench.settle()
        #expect(bench.state.bodies.isEmpty && bench.state.printer?.colour == nil)
        let slices = await bench.engine.sliceRequests.count

        bench.session.setPartColour("#3A6EA5")
        try await bench.settle()
        #expect(bench.state.printer?.colour == "#3A6EA5" && bench.state.sliceIsCurrent)
        #expect(await bench.engine.sliceRequests.count == slices + 1)
        #expect(bench.package.printerSettings?.contains("colour = \"#3A6EA5\"") == true)
        #expect(bench.iterations.count == 1, "no iteration: the code is the same")
        #expect(bench.undo.undoActionName == "Change Color of Part")
        #expect(bench.session.record.notesForAgent.last?.contains("A part in one piece is printed in #3A6EA5.") == true)

        bench.session.setPartColour("#3A6EA5")
        #expect(bench.undo.undoActionName == "Change Color of Part" && !bench.session.isBusy, "the same colour again does nothing")

        try await bench.undoOnce()
        #expect(bench.state.printer?.colour == nil)
        #expect(bench.package.printerSettings?.contains("colour =") == false)
        try await bench.redoOnce()
        #expect(bench.state.printer?.colour == "#3A6EA5")
    }

    static let loaded = LoadedFilaments(source: .printer("Test printer"), filaments: [
        LoadedFilament(.slot(1), material: "PLA", colour: "#F2C43C"), LoadedFilament(.slot(2), material: nil, colour: nil),
        LoadedFilament(.slot(3), material: "PLA", colour: "#2F5FD0"),
    ])

    @Test func theAgentIsToldWhatThePrinterHasLoadedAndCanColourAPartInOnePiece() async throws {
        let build = Script.Step.step(.tool(.init(name: AgentTools.build.name, arguments: ["colour": "#2f5fd0"])))
        let bench = try Bench(scripts: [try Script.session(turns: [[Script.started("s"), Script.write(Script.block()), build, Script.ended()]])], filaments: Self.loaded)
        bench.session.setPrinter(PrinterSettings(model: "Bambu Lab P2S", nozzle: "0.4", plate: "Textured PEI Plate", process: "0.20mm Standard", filament: "Bambu PLA Basic"))
        try await bench.turn("A blue block")
        try await bench.settle()

        let prompts = await bench.launcher.sessions[0].notes.compactMap { note -> String? in if case .prompt(let text) = note { text } else { nil } }
        let prompt = try #require(prompts.first)
        #expect(prompt.contains("The filaments loaded in the user's printer now, from their Bambu account: slot 1: PLA #F2C43C; slot 2: empty; slot 3: PLA #2F5FD0."))
        #expect(bench.state.printer?.colour == "#2F5FD0")
        #expect(bench.package.printerSettings?.contains("colour = \"#2F5FD0\"") == true)
    }

    @Test func standardColoursAreNotToldAsIfLoaded() {
        let bench = try? Bench(filaments: .standard("No account"))
        bench?.session.tellAgentFilaments()
        #expect(bench?.session.record.notesForAgent.contains { $0.hasPrefix(AgentText.filamentsPrefix) } == false)
    }
}
