import Core
import SwiftUI

extension SliceSummary {
    /// The change from an earlier slice, "+2 min, +1.4 g", or `nil` when it rounds to nothing.
    func change(from earlier: SliceSummary) -> String? {
        let minutes = Int(((seconds - earlier.seconds) / 60).rounded())
        let grams = grams - earlier.grams
        if minutes == 0, abs(grams) < 0.05 { return nil }
        return String(format: "%+d min, %+.1f g", minutes, grams)
    }
}

extension SlicePresets {
    /// "0.20 mm Standard" for the slicer's own "0.20mm Standard @BBL P2S". The printer it is for is
    /// chosen in Settings and need not be said again.
    var processName: String {
        let name = process.firstRange(of: " @").map { String(process[..<$0.lowerBound]) } ?? process
        return name.replacing(/^(\d+(?:\.\d+)?)mm\b/) { "\($0.output.1) mm" }
    }
}

extension Parameter {
    /// `WALL_THICKNESS` as "Wall thickness".
    var label: String {
        let words = name.replacingOccurrences(of: "_", with: " ").lowercased()
        return words.prefix(1).uppercased() + words.dropFirst()
    }
}

extension AgentKind {
    var company: String { self == .claude ? "Anthropic" : "OpenAI" }

    /// The agent and the model it runs, as people write them and without saying the agent's name
    /// twice: "Claude Sonnet 5.5" for "claude-sonnet-5-5", "Codex · GPT-5.2" for "gpt-5.2", just
    /// "Claude" for a model called "claude", and a name of some other kind as it is.
    func subtitle(model: String?) -> String {
        guard let model, !model.isEmpty, model.lowercased() != rawValue else { return displayName }
        if let match = model.lowercased().wholeMatch(of: /claude-([a-z]+)-(\d+)(?:-(\d{1,2}))?(?:-\d{8})?(?:\[.*\])?/) {
            let version = [match.output.2, match.output.3].compactMap { $0.map(String.init) }.joined(separator: ".")
            return "Claude \(match.output.1.capitalized) \(version)"
        }
        if model.lowercased().hasPrefix("gpt-") {
            return "\(displayName) · GPT-" + model.dropFirst(4).split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
        }
        return model.lowercased().hasPrefix(rawValue) ? model : "\(displayName) · \(model)"
    }
}

/// Something that went wrong. The symbol has the colour and the words have the text's own, because
/// red text this small is hard to read.
struct Problem: View {
    @Environment(\.look) private var look
    let text: String
    let symbol: String

    init(_ text: String, symbol: String) {
        self.text = text
        self.symbol = symbol
    }

    var body: some View {
        Label { Text(text) } icon: { Image(systemName: symbol).foregroundStyle(look.colours.failed) }
    }
}

/// A row that shows and hides the rows after it. Not a `DisclosureGroup`: its triangle does not
/// answer a press from an assistive program, and an action added to the group is passed on to
/// every row in it.
struct DisclosureRow: View {
    let title: Text
    @Binding var isOpen: Bool

    var body: some View {
        Button { isOpen.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: isOpen ? "chevron.down" : "chevron.forward").imageScale(.small).foregroundStyle(.secondary)
                    .frame(width: 12)
                title
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(isOpen ? "Shown" : "Hidden")
    }
}

extension View {
    /// What VoiceOver reads in place of text that can be selected. Such text is an element of its
    /// own, which a label put on it does not change.
    func spoken(_ words: String) -> some View {
        accessibilityElement(children: .ignore).accessibilityLabel(words)
    }
}
