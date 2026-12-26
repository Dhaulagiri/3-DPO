import Core
import SwiftUI

/// A note on the last print of this design that was sent to Bambu Connect. The app cannot see the
/// printer, so the place is simply there from then on, also when the design is opened again, and
/// nothing asks for it to be filled in.
struct PrintNoteRows: View {
    let model: WindowModel
    let print: SentPrint
    private var notes: PrintNotes { model.setup.printNotes }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Note on the print you sent").fontWeight(.medium).accessibilityAddTraits(.isHeader)
            if let note = notes.latest(about: print), !model.writesAnotherPrintNote {
                Label(note.summary(in: model.state.units), systemImage: "note.text").font(.callout)
                Text("You can change or delete it in Settings, under Notes.").font(.caption).foregroundStyle(.secondary)
                Button("Add Another Note") { model.writesAnotherPrintNote = true }
            } else {
                TextField("Note on the print you sent", text: Bindable(model).printNote, prompt: Text("Such as “lid too tight”"), axis: .vertical)
                    .labelsHidden().textFieldStyle(.roundedBorder).lineLimit(1...4)
                    .onSubmit { model.addPrintNote() }
                    .onChange(of: model.printNote) {
                        // The field would go on showing what a note does not hold.
                        if model.printNote.count > PrintNote.longest { model.printNote = String(model.printNote.prefix(PrintNote.longest)) }
                    }
                    .accessibilityIdentifier("print-note")
                HStack {
                    Button("Add Note") { model.addPrintNote() }.disabled(!model.canAddPrintNote)
                    Button("It Came Out Well") { model.addPrintNote(cameOutWell: true) }
                }
                Text("Once it has printed, you can note how it came out. Claude and Codex take your notes into account when they design for the same printer and nozzle. They are not saved in the design.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let problem = notes.problem {
                Label(problem, systemImage: "exclamationmark.triangle").font(.caption)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

extension WindowModel {
    /// The last print of this design that was sent, which a note would be about.
    var sentPrint: SentPrint? { setup.printNotes.lastSent(of: state.designID) }

    var canAddPrintNote: Bool { !printNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Keeps what was typed, with whether it came out well. What could not be saved stays in the field.
    func addPrintNote(cameOutWell: Bool = false) {
        guard let sentPrint, cameOutWell || canAddPrintNote,
              setup.printNotes.keep(PrintNote(print: sentPrint, text: printNote, cameOutWell: cameOutWell)) else { return }
        (printNote, writesAnotherPrintNote) = ("", false)
        say("Note added.")
    }
}

extension PrintNote {
    /// "It came out well. “A little stringy”", "Too tight, with 0.008 in of clearance on each side".
    func summary(in units: DisplayUnits) -> String {
        var said: [String] = []
        if cameOutWell { said.append("It came out well.") }
        if let fit {
            let words = switch fit.fit {
            case .tooTight: "Too tight"
            case .tooLoose: "Too loose"
            case .fits: "Fits"
            }
            said.append("\(words), with \(units.lengthText(millimetres: fit.clearance)) of clearance on each side.")
        }
        if !text.isEmpty { said.append("“\(text)”") }
        return said.joined(separator: " ")
    }
}
