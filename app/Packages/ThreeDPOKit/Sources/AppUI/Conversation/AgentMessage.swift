import AppKit
import SwiftUI

/// What the agent said, drawn from its Markdown.
struct AgentMessage: View {
    let text: String
    /// More of it is on its way.
    let isArriving: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(AgentMarkdown(text, isArriving: isArriving).blocks) { BlockView(block: $0) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contextMenu {
            // Each paragraph is selected on its own, so this is the way to take all of it.
            Button("Copy Message") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        }
    }
}

private struct BlockView: View {
    @Environment(\.look) private var look
    let block: AgentMarkdown.Block

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if block.depth > 0 {
                Text(block.marker ?? "").monospacedDigit().foregroundStyle(.secondary)
                    .frame(minWidth: 14, alignment: .trailing)
            }
            content
        }
        .padding(.leading, CGFloat(max(block.depth - 1, 0)) * 18)
        .padding(.leading, block.isQuoted ? 10 : 0)
        .overlay(alignment: .leading) { if block.isQuoted { Capsule().fill(.quaternary).frame(width: 3) } }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var content: some View {
        switch block.kind {
        case .paragraph: Text(block.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        case .heading(let level):
            Text(block.text).font(level == 1 ? .title3.weight(.semibold) : .headline).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        case .code:
            Text(block.text).font(.callout.monospaced()).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(look.colours.code, in: .rect(cornerRadius: look.shape.code))
        case .rule: Divider()
        case .row(let isHeader):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                ForEach(Array(block.cells.enumerated()), id: \.offset) { _, cell in
                    Text(cell).fontWeight(isHeader ? .semibold : nil).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .font(.callout)
        }
    }
}
