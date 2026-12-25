import AppKit
import Core
import SwiftUI

/// Which iteration a turn or a change produced, with its picture and its figures. A click shows it.
struct IterationEntry: View {
    let model: WindowModel
    let iteration: Iteration
    @Environment(\.look) private var look

    private var number: Int { model.state.number(of: iteration.id) ?? 0 }
    private var isShown: Bool { (model.state.previewing ?? model.state.head) == iteration.id }
    /// Passing is what is expected, so only the rest is marked.
    private var needsMark: Bool { iteration.checksFailed || iteration.metrics?.checks.contains { $0.status != .ok } ?? true }

    var body: some View {
        Button { model.show(iteration.id) } label: { content.contentShape(.rect) }
            .buttonStyle(.plain)
            .help("Show this iteration")
            .contextMenu { IterationMenu(model: model, iteration: iteration) }
            .accessibilityLabel("Show iteration \(number), \(iteration.spokenOutcome(in: model.state.units))")
    }

    private var content: some View {
        HStack(spacing: 0) {
            if model.state.previews[iteration.id] != nil {
                IterationPicture(state: model.state, iteration: iteration.id).frame(width: 56, height: 56)
                Rectangle().fill(look.colours.cardBorder).frame(width: 1)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text("Iteration \(number)").fontWeight(.semibold)
                    if needsMark { CheckSymbol(iteration: iteration).imageScale(.small) }
                }
                Text(iteration.outcome(in: model.state.units)).font(look.type.status).monospacedDigit().foregroundStyle(.secondary)
                    .lineLimit(2).multilineTextAlignment(.leading)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            Spacer(minLength: 0)
        }
        .frame(minHeight: 56)
        .fixedSize(horizontal: false, vertical: true)
        .background(look.colours.card)
        .clipShape(.rect(cornerRadius: look.shape.card))
        .overlay {
            // The one on screen has the heavier line round it.
            RoundedRectangle(cornerRadius: look.shape.card)
                .strokeBorder(isShown ? look.colours.captionBorder : look.colours.cardBorder, lineWidth: isShown ? 1.5 : 1)
        }
    }
}

/// An iteration's small picture, as light or as dark as what is around it. An iteration made
/// before there were two has only the light one.
struct IterationPicture: View {
    let state: DesignState
    let iteration: Iteration.ID
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let data = scheme == .dark ? state.darkPreviews[iteration] ?? state.previews[iteration] : state.previews[iteration],
           let image = NSImage(data: data) {
            Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
        }
    }
}
