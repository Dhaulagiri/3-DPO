import Core
import SwiftUI

/// What the conversation shows before the first prompt: what to write, examples to start from,
/// and what leaves this Mac.
struct EmptyConversation: View {
    @Environment(\.look) private var look
    let model: WindowModel

    /// The words of a prompt, which go to the agent as they are, so each system has round sizes
    /// of its own instead of converted ones.
    static func examples(in units: DisplayUnits) -> [String] {
        switch units {
        case .imperial: [
            "A small-parts tray, 4 × 2.5 × 1 in, with three compartments.",
            "A headphone hook that clips onto a 1 in desk edge.",
            "A knob for a 0.25 in D-shaft, 1.25 in across.",
        ]
        case .metric: [
            "A small-parts tray, 100 × 60 × 25 mm, with three compartments.",
            "A headphone hook that clips onto a 25 mm desk edge.",
            "A knob for a 6 mm D-shaft, 30 mm across.",
        ]
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Describe the part you want").font(.headline).accessibilityAddTraits(.isHeader)
                Text("Give the measurements that must fit, such as a shelf’s thickness or a shaft’s diameter.")
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Examples").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                ForEach(Self.examples(in: model.state.units), id: \.self) { example in
                    Button { model.startPrompt(with: example) } label: {
                        Text(example).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .background(look.colours.card, in: .rect(cornerRadius: look.shape.example))
                            .overlay { RoundedRectangle(cornerRadius: look.shape.example).strokeBorder(look.colours.cardBorder) }
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help("Put this in the prompt")
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Label("What is sent to \(model.state.agent.company)", systemImage: "arrow.up.forward.circle")
                    .font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Text(Self.disclosure(for: model.state.agent)).foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
    }

    static func disclosure(for agent: AgentKind) -> String {
        """
        Your messages, the faces you select, the files you attach, this design’s code and its build results go to \
        \(agent.displayName), which runs on this Mac under your own \(agent.displayName) login and sends them to \(agent.company). \
        Building, checking and slicing happen on this Mac.
        """
    }
}
