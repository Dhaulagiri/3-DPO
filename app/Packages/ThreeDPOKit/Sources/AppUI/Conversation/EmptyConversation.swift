import Core
import SwiftUI

/// What the conversation shows before the first prompt: what to write, examples to start from,
/// and what leaves this Mac.
struct EmptyConversation: View {
    @Environment(\.look) private var look
    let model: WindowModel

    static func examples(in units: DisplayUnits) -> [String] { StarterExample.all.map { $0.prompt(in: units) } }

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
        Your messages, the faces you select, the pins you place and their notes, the files you attach, this design’s code and its build results go to \
        \(agent.displayName), which is the \(agent.tool.name) installed on this Mac, and it sends them to \(agent.company) under your own account. \
        That counts against your plan with \(agent.company), or is billed to your API key. \
        Building, checking and slicing happen on this Mac.
        """
    }
}
