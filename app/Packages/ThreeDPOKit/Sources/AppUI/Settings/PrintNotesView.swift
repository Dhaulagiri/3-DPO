import Core
import SwiftUI

/// The user's notes on their prints, in Settings: all of them, each to be changed or deleted.
struct PrintNotesSettings: View {
    let notes: PrintNotes
    let units: DisplayUnits
    @State private var asksToDeleteAll = false

    var body: some View {
        if let problem = notes.problem {
            Section { StatusRow(symbol: "exclamationmark.triangle.fill", colour: \.attention, title: "There is a problem with your notes", detail: problem) }
        }
        Section {
            if notes.notes.isEmpty {
                Text("No notes yet.")
            }
            ForEach(notes.notes) { PrintNoteRow(note: $0, notes: notes, units: units) }
        } header: {
            Text("Notes on your prints")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Note("After you send a design to Bambu Connect, you can note how it printed under Print in its Design tab.")
                Note("Your notes are kept on this Mac, not in your designs, so sharing a design does not share them. They leave this Mac only in what Claude or Codex is told: when you ask for something, it is given your latest notes for the same printer and nozzle, up to \(PrintNotes.mostRelevant).")
                Note("Deleting a note does not remove it from a conversation in which it was already used.")
            }
        }
        if notes.canDeleteAll {
            Section {
                Button("Delete All Notes…", role: .destructive) { asksToDeleteAll = true }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .confirmationDialog("Delete all your print notes?", isPresented: $asksToDeleteAll) {
                        Button("Delete All Notes", role: .destructive) { notes.deleteAll() }
                    } message: {
                        Text("This cannot be undone.")
                    }
            }
        }
    }
}

private struct PrintNoteRow: View {
    let note: PrintNote
    let notes: PrintNotes
    let units: DisplayUnits
    /// The note as it is being changed.
    @State private var draft: PrintNote?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let draft {
                TextField("Note", text: Binding { draft.text } set: { self.draft?.text = String($0.prefix(PrintNote.longest)) }, axis: .vertical)
                    .labelsHidden().textFieldStyle(.roundedBorder).lineLimit(1...4).onSubmit(save)
                Toggle("It came out well", isOn: Binding { draft.cameOutWell } set: { self.draft?.cameOutWell = $0 }).toggleStyle(.checkbox)
                HStack {
                    Spacer()
                    Button("Cancel") { self.draft = nil }
                    Button("Save", action: save).disabled(isEmpty(draft))
                }
            } else {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(note.summary(in: units)).textSelection(.enabled)
                        Text(details).font(.caption).foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Edit") { self.draft = note }.accessibilityLabel("Edit the Note on \(note.print.design)")
                    Button("Delete") { notes.delete(note.id) }.accessibilityLabel("Delete the Note on \(note.print.design)")
                }
            }
        }
    }

    /// "Snack Box · Jan 1, 2026 · Bambu Lab P2S, 0.4 mm nozzle · Bambu PLA Basic · Lid clearance 0.008 in".
    private var details: String {
        let print = note.print
        let clearances = print.clearances.sorted { $0.key < $1.key }.map { "\(Parameter(name: $0.key, value: .number($0.value)).label) \(units.lengthText(millimetres: $0.value))" }
        return ([print.design, note.date.formatted(date: .abbreviated, time: .omitted), "\(print.printer), \(print.nozzle) mm nozzle", print.filament] + clearances)
            .joined(separator: " · ")
    }

    private func isEmpty(_ draft: PrintNote) -> Bool {
        var draft = draft
        draft.text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return draft.isEmpty
    }

    private func save() {
        guard let draft, !isEmpty(draft), notes.keep(draft) else { return }
        self.draft = nil
    }
}
