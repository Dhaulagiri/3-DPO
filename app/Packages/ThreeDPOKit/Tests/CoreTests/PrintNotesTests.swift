import Core
import Foundation
import Testing

/// The user's notes on their prints. Every file is in a temporary folder of the test's own.
@MainActor @Suite struct PrintNotesTests {
    private let folder = FileManager.default.temporaryDirectory.appending(component: "3dpo-notes-\(UUID().uuidString)")
    private var file: URL { folder.appending(components: "3-DPO", "Print notes.json") }

    private func print(_ day: Double = 0, printer: String = "Bambu Lab P2S", nozzle: String = "0.4") -> SentPrint {
        SentPrint(date: Date(timeIntervalSince1970: day * 86_400 + 0.123456), design: "Snack Box", printer: printer, nozzle: nozzle, filament: "Bambu PLA Basic", clearances: ["LID_CLEARANCE": 0.2])
    }

    @Test func notesAndWhatWasSentAreThereAgainNextTime() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let design = UUID()
        let notes = PrintNotes(file: file)
        notes.sent(print(), of: design)
        #expect(notes.keep(PrintNote(print: print(), text: "  lid too tight\n")))
        #expect(notes.record(FitResult(.tooTight, clearance: 0.1), of: print()))

        let again = PrintNotes(file: file)
        #expect(again.notes == notes.notes && again.notes.count == 2)
        #expect(again.notes.last?.text == "lid too tight")
        #expect(again.notes.first?.fit == FitResult(.tooTight, clearance: 0.1))
        let sent = try #require(again.lastSent(of: design))
        #expect(sent == print() && again.latest(about: sent) != nil)
        #expect(again.lastSent(of: UUID()) == nil)
    }

    @Test func aNoteIsChangedAndDeletedAndAnEmptyOneIsNotKept() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let notes = PrintNotes(file: file)
        #expect(!notes.keep(PrintNote(print: print(), text: "  ")) && notes.notes.isEmpty)
        var note = PrintNote(print: print(), text: "legs snapped")
        notes.keep(note)
        note.text = String(repeating: "x", count: 1000)
        notes.keep(note)
        #expect(notes.notes.map(\.text.count) == [PrintNote.longest])
        notes.keep(PrintNote(print: print(), cameOutWell: true))
        notes.delete(note.id)
        #expect(notes.notes.map(\.cameOutWell) == [true])
        notes.deleteAll()
        #expect(PrintNotes(file: file).notes.isEmpty && !notes.canDeleteAll)
    }

    @Test func onlyTheNewestNotesOnTheSamePrinterAndNozzleAreRelevant() {
        let notes = PrintNotes()
        for day in 0..<20 { notes.keep(PrintNote(date: Date(timeIntervalSince1970: Double(day)), print: print(Double(day)), text: "\(day)")) }
        notes.keep(PrintNote(print: print(nozzle: "0.2"), text: "other nozzle"))
        notes.keep(PrintNote(print: print(printer: "Bambu Lab A1"), text: "other printer"))
        let mine = PrinterSettings(model: "Bambu Lab P2S", nozzle: "0.4", plate: "", process: "", filament: "")
        #expect(notes.relevant(to: mine).map(\.text) == (8..<20).reversed().map(String.init))
    }

    @Test func aFileThatCannotBeReadIsLeftAloneUntilTheNotesAreDeleted() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not notes".utf8).write(to: file)
        let notes = PrintNotes(file: file), design = UUID()
        #expect(notes.problem != nil && notes.canDeleteAll)
        notes.sent(print(), of: design)
        #expect(notes.lastSent(of: design) != nil)
        #expect(!notes.keep(PrintNote(print: print(), text: "a")) && notes.notes.isEmpty)
        #expect(try Data(contentsOf: file) == Data("not notes".utf8))
        #expect(notes.deleteAll() && notes.problem == nil)
        #expect(notes.keep(PrintNote(print: print(), text: "a")) && PrintNotes(file: file).notes.count == 1)
    }

    @Test func aNoteThatCannotBeSavedIsNotShownAsKept() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        // A file where the folder would be.
        try Data().write(to: folder)
        let notes = PrintNotes(file: file)
        #expect(!notes.keep(PrintNote(print: print(), text: "a")) && notes.notes.isEmpty && notes.problem != nil)
    }

    @Test func aPrintSaysWhatItWasMadeWith() throws {
        let state = DesignState(title: "Snack Box", parameters: [
            Parameter(name: "LID_CLEARANCE", value: .number(0.2)), Parameter(name: "SCREW_CLEARANCE_RADIUS", value: .number(2.1)), Parameter(name: "WALL", value: .number(2)),
        ])
        let filaments = [("Bambu PLA Basic @BBL P2S", 1), ("Bambu PLA Basic @BBL P2S", 2), ("Bambu PETG HF @BBL P2S", 3)].map { FilamentUsage(slot: $0.1, name: $0.0, grams: 1, metres: 1) }
        let summary = SliceSummary(seconds: 60, grams: 3, metres: 3, layers: 10, presets: SlicePresets(machine: "", process: "", plate: ""), filaments: filaments)
        #expect(SentPrint(summary, of: state) == nil, "the printer is not known")
        state.printer = PrinterSettings(model: "Bambu Lab P2S", nozzle: "0.4", plate: "", process: "", filament: "Bambu PLA Basic")
        let print = try #require(SentPrint(summary, of: state))
        #expect(print.filament == "Bambu PLA Basic, Bambu PETG HF" && print.clearances == ["LID_CLEARANCE": 0.2])
        #expect(print.design == "Snack Box" && print.printer == "Bambu Lab P2S" && print.nozzle == "0.4")
    }
}
