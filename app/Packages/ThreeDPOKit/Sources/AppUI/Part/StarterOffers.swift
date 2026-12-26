import AppKit
import Core
import SwiftUI

/// The ready-made designs a window without a part offers: each a picture and a name to press.
struct StarterOffers: View {
    let model: WindowModel
    private var starters: [StarterDesign] { model.state.starters }

    var body: some View {
        VStack(spacing: 10) {
            Text("Or start with one of these and change its sizes:").foregroundStyle(.secondary)
            // In one row where there is room for it, which there is unless the panes are pulled wide.
            ViewThatFits(in: .horizontal) {
                row(starters)
                VStack(spacing: Self.gap) {
                    ForEach(Array(stride(from: 0, to: starters.count, by: 3)), id: \.self) { row(Array(starters[$0..<min($0 + 3, starters.count)])) }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Ready-made designs")
        .accessibilityIdentifier("starters")
    }

    private static let gap: CGFloat = 6

    private func row(_ starters: [StarterDesign]) -> some View {
        HStack(alignment: .top, spacing: Self.gap) {
            ForEach(starters) { StarterCard(model: model, starter: $0) }
        }
    }
}

private struct StarterCard: View {
    @Environment(\.look) private var look
    let model: WindowModel
    let starter: StarterDesign

    var body: some View {
        Button { model.open(starter) } label: {
            VStack(spacing: 4) {
                if let image = NSImage(data: starter.picture) {
                    Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit).frame(width: 72, height: 72)
                }
                // Room for two lines under each, so that the cards are alike.
                Text(starter.name).font(look.type.detail).lineLimit(2, reservesSpace: true).multilineTextAlignment(.center)
            }
            .padding(6).frame(width: 88)
            .background(look.colours.card, in: .rect(cornerRadius: look.shape.card))
            .overlay { RoundedRectangle(cornerRadius: look.shape.card).strokeBorder(look.colours.cardBorder) }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Opens this design, ready to change and print")
        .accessibilityLabel(starter.name)
        .accessibilityHint("Opens this ready-made design, which you can then change")
    }
}
