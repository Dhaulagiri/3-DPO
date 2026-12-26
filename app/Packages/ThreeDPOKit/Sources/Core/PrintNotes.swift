import Foundation
import Observation

// How the user's earlier prints went, in their own words, for the agent to design the next one by.
// The app cannot see the printer, so everything here is what the user said. It belongs to the person
// and not to a design: none of it is ever written into a document.

/// One print as it was handed to Bambu Connect. Whether it was printed is not known.
public struct SentPrint: Codable, Hashable, Sendable {
    public var date: Date
    /// The design's name at the time.
    public var design: String
    /// As in `PrinterSettings`: "Bambu Lab P2S" and "0.4".
    public var printer: String
    public var nozzle: String
    /// "Bambu PLA Basic", or several with commas between them.
    public var filament: String
    /// The clearances the design's code had, in millimetres, by the parameter's name: every length
    /// whose name ends in `CLEARANCE`. Empty where the code names none.
    public var clearances: [String: Double]

    public init(date: Date, design: String, printer: String, nozzle: String, filament: String, clearances: [String: Double] = [:]) {
        self.date = date
        self.design = design
        self.printer = printer
        self.nozzle = nozzle
        self.filament = filament
        self.clearances = clearances
    }

    /// A design's print as it is sent now.
    @MainActor
    public init?(_ summary: SliceSummary, of state: DesignState, at date: Date = .now) {
        guard let printer = state.printer else { return nil }
        var filaments: [String] = []
        for name in summary.filaments.map(\.shortName) where !filaments.contains(name) {
            filaments.append(name)
        }
        let clearances = state.parameters.filter(\.isClearance).compactMap { parameter in parameter.value.number.map { (parameter.name, $0) } }
        self.init(
            date: date, design: state.title, printer: printer.model, nozzle: printer.nozzle,
            filament: filaments.isEmpty ? printer.filament : filaments.joined(separator: ", "),
            clearances: Dictionary(clearances, uniquingKeysWith: { first, _ in first }))
    }
}

/// How two printed parts went together, at a clearance that is known.
public struct FitResult: Codable, Hashable, Sendable {
    public enum Fit: String, Codable, Hashable, Sendable, CaseIterable {
        case tooTight, tooLoose, fits
    }

    public var fit: Fit
    /// The gap on each side between the parts, in millimetres.
    public var clearance: Double

    public init(_ fit: Fit, clearance: Double) {
        self.fit = fit
        self.clearance = clearance
    }
}

/// What the user said of one print.
public struct PrintNote: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    /// When it was written.
    public var date: Date
    public var print: SentPrint
    /// In the user's words. Empty if they only said that it came out well, or how it fits.
    public var text: String
    public var cameOutWell: Bool
    public var fit: FitResult?

    public init(id: UUID = UUID(), date: Date = .now, print: SentPrint, text: String = "", cameOutWell: Bool = false, fit: FitResult? = nil) {
        self.id = id
        self.date = date
        self.print = print
        self.text = Self.fitted(text)
        self.cameOutWell = cameOutWell
        self.fit = fit
    }

    /// As many characters as a note may have. An agent reads several with each design.
    public static let longest = 300

    static func fitted(_ text: String) -> String { String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(longest)) }

    /// Whether it says anything.
    public var isEmpty: Bool { text.isEmpty && !cameOutWell && fit == nil }
}

/// The user's notes on their prints, kept in a file of the app's own. The app has one for all its
/// windows. Without a file, as in every test and every launch with stand-ins, it keeps them in memory.
@MainActor @Observable
public final class PrintNotes {
    private struct Contents: Codable {
        var notes: [PrintNote] = []
        /// The last print sent of each design, so that a note can be added when the design is opened
        /// again, by which time it may have been printed.
        var sent: [UUID: SentPrint] = [:]
        /// The last fit test piece sent of each design. `nil` in a file from before there were any.
        var fitTests: [UUID: SentFitTest]?
    }

    /// As many of the designs that were sent as are remembered.
    static let mostSent = 100
    /// As many notes as an agent is given.
    public static let mostRelevant = 12

    private var contents = Contents()
    /// Why the notes could not be read or saved, for the user.
    public private(set) var problem: String?
    /// The file is there and could not be read. It is left as it is until the user deletes the notes.
    private var isUnreadable = false
    @ObservationIgnored private let file: URL?

    public init(file: URL? = nil) {
        self.file = file
        guard let file, FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { return }
        do {
            contents = try JSONDecoder().decode(Contents.self, from: Data(contentsOf: file))
        } catch {
            isUnreadable = true
            problem = Self.unreadable
        }
    }

    private static let unreadable = "Your print notes could not be read, so none can be added. Their file was left as it is. Delete all notes in Settings to start again."

    /// Newest first.
    public var notes: [PrintNote] { contents.notes.sorted { $0.date > $1.date } }
    /// Whether there is anything to delete.
    public var canDeleteAll: Bool { isUnreadable || !contents.notes.isEmpty }

    // MARK: what was sent

    /// Remembers that a design was handed to Bambu Connect, in place of the last time it was.
    public func sent(_ print: SentPrint, of design: UUID) {
        var changed = contents
        changed.sent[design] = print
        if changed.sent.count > Self.mostSent, let oldest = changed.sent.min(by: { $0.value.date < $1.value.date }) { changed.sent[oldest.key] = nil }
        // A note can still be written while the design is open, saved or not.
        if !save(changed) { contents = changed }
    }

    public func lastSent(of design: UUID) -> SentPrint? { contents.sent[design] }

    // MARK: fit test pieces

    /// Remembers that a fit test piece of a design was handed to Bambu Connect, in place of the last
    /// one, so that the user can say which piece fitted when the design is opened again.
    public func sent(_ test: SentFitTest, of design: UUID) {
        var changed = contents, tests = changed.fitTests ?? [:]
        tests[design] = test
        if tests.count > Self.mostSent, let oldest = tests.min(by: { $0.value.print.date < $1.value.print.date }) { tests[oldest.key] = nil }
        changed.fitTests = tests
        if !save(changed) { contents = changed }
    }

    public func lastFitTest(of design: UUID) -> SentFitTest? { contents.fitTests?[design] }

    /// Keeps what the user said of the last fit test piece, and notes it for later designs in place of
    /// what they said of the same one before. Says whether it was saved; `problem` says why not.
    @discardableResult
    public func answer(_ answer: SentFitTest.Answer, of design: UUID, at date: Date = .now) -> Bool {
        guard var test = lastFitTest(of: design), let result = test.result(of: answer) else { return false }
        let earlier = contents.notes, print = test.print
        test.print.clearances = [test.parameter: result.clearance]
        test.answer = answer
        // The answer is shown while the app is open, saved or not. The note saves it with itself.
        contents.fitTests?[design] = test
        contents.notes.removeAll { $0.print == print }
        guard record(result, of: test.print, at: date) else {
            contents.notes = earlier
            return false
        }
        return true
    }

    // MARK: notes

    /// The last note on this print.
    public func latest(about print: SentPrint) -> PrintNote? { notes.first { $0.print == print } }

    /// Adds a note, or replaces the one with its id. Says whether it was saved; `problem` says why not.
    @discardableResult
    public func keep(_ note: PrintNote) -> Bool {
        var note = note
        note.text = PrintNote.fitted(note.text)
        guard !note.isEmpty else { return false }
        var changed = contents
        if let index = changed.notes.firstIndex(where: { $0.id == note.id }) { changed.notes[index] = note } else { changed.notes.append(note) }
        return save(changed)
    }

    /// Adds how a print fitted: what a fit test piece, or anything else that knows the clearance, has
    /// to say. The agent is told it with the notes.
    @discardableResult
    public func record(_ fit: FitResult, of print: SentPrint, text: String = "", at date: Date = .now) -> Bool {
        keep(PrintNote(date: date, print: print, text: text, fit: fit))
    }

    @discardableResult
    public func delete(_ id: PrintNote.ID) -> Bool {
        var changed = contents
        changed.notes.removeAll { $0.id == id }
        return save(changed)
    }

    /// Deletes every note, and a file that could not be read with them.
    @discardableResult
    public func deleteAll() -> Bool {
        var changed = contents
        changed.notes = []
        let wasUnreadable = isUnreadable
        isUnreadable = false
        guard save(changed) else {
            isUnreadable = wasUnreadable
            return false
        }
        return true
    }

    /// The notes on prints from the same printer and nozzle, newest first, and no more than an agent
    /// is to read.
    public func relevant(to printer: PrinterSettings) -> [PrintNote] {
        Array(notes.lazy.filter { $0.print.printer == printer.model && $0.print.nozzle == printer.nozzle }.prefix(Self.mostRelevant))
    }

    /// Takes the change only if it could be saved, so that what is shown is what will be there.
    private func save(_ changed: Contents) -> Bool {
        guard !isUnreadable else {
            problem = Self.unreadable
            return false
        }
        if let file {
            do {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try JSONEncoder().encode(changed).write(to: file, options: .atomic)
            } catch {
                problem = "Your print notes could not be saved: \(error.localizedDescription)"
                return false
            }
        }
        contents = changed
        problem = nil
        return true
    }
}
