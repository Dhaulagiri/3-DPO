import Core
import SwiftUI

/// Why a part did not build, in a sentence for the person who asked for it. The engine's own
/// message is a line of Python, meant for the agent, and is kept for whoever wants to see it.
struct BuildProblem: Equatable {
    let sentence: String
    /// The message as it came. `nil` when the sentence already says all of it.
    let raw: String?

    init(_ message: String) {
        let message = message.trimmingCharacters(in: .whitespacesAndNewlines)
        // "ValueError: HEIGHT = 0 leaves no solid"
        let match = message.wholeMatch(of: /(?s)([A-Za-z_.]*(?:Error|Exception|Exit)): *(.*)/)
        let kind = match.map { String($0.output.1) } ?? ""
        let words = match.map { String($0.output.2) } ?? message
        let known = Self.known(kind: kind, words: words.lowercased())
        if let known {
            sentence = known
        } else if Self.isPlain(words) {
            let start = words.prefix(1).uppercased() + words.dropFirst()
            sentence = start.hasSuffix(".") ? start : start + "."
        } else {
            sentence = "The design’s code did not make a part."
        }
        raw = known == nil && kind.isEmpty && Self.isPlain(words) ? nil : message
    }

    private static func known(kind: String, words: String) -> String? {
        if words.contains("fillet") { return "A rounded edge is too large for the part around it." }
        if words.contains("chamfer") { return "A bevelled edge is too large for the part around it." }
        if words.contains("runs in a sandbox") { return "The design’s code tried to use something outside its own folder, which 3-DPO does not allow." }
        let mistakes = ["Syntax", "Indentation", "Name", "UnboundLocal", "Import", "ModuleNotFound", "Attribute", "Type", "Key", "Index", "FileNotFound"]
        if mistakes.contains(where: { kind == $0 + "Error" }) { return "There is a mistake in the design’s code." }
        if kind == "SystemExit" { return "The design’s code stopped before it made a part." }
        return nil
    }

    /// Whether the words were written to be read: what a design says of its own measurements, and
    /// not what a library says of its arguments.
    private static func isPlain(_ words: String) -> Bool {
        !words.isEmpty && words.count <= 160 && words.firstMatch(of: /[(){}\[\]<>_=\\\/`]|0x|\w\.\w*[a-z]\w*|[a-z][A-Z]|\b[A-Z]{3,}\b|\n/) == nil
    }
}

/// The engine's own message, shown when it is asked for.
struct ProblemDetails: View {
    let problem: BuildProblem
    /// How the words are shown: with their sizes in the user's units.
    let words: (String) -> String
    /// For a place where all that stands above it is in the middle.
    var isCentred = false
    @State private var isOpen = false

    var body: some View {
        if let raw = problem.raw {
            VStack(alignment: isCentred ? .center : .leading, spacing: 6) {
                DisclosureRow(title: Text("Details"), isOpen: $isOpen).fixedSize(horizontal: isCentred, vertical: false)
                if isOpen {
                    Text(words(raw)).font(.caption.monospaced()).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, isCentred ? 0 : 18)
                }
            }
            .font(.callout).foregroundStyle(.secondary)
        }
    }
}
