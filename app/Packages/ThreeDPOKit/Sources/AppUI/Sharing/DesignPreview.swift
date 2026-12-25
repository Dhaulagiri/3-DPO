import AppKit
import Core
import SwiftUI

/// What the space bar shows for a saved design in the Finder: its picture, and what is known of
/// the part under it, as the app's window has them. The Quick Look extension puts this in the
/// panel; it is here so that it can be tested.
public struct DesignPreview: View {
    @Environment(\.look) private var look
    @Environment(\.colorScheme) private var scheme
    private let light: NSImage?, dark: NSImage?
    private let iteration: Iteration?
    private let units: DisplayUnits

    /// - Parameters:
    ///   - darkPicture: The picture for a dark panel. The other one is shown without it.
    ///   - iteration: The one the design is at, or `nil` if the document has none.
    public init(picture: Data?, darkPicture: Data? = nil, iteration: Iteration?, units: DisplayUnits) {
        light = picture.flatMap(NSImage.init(data:))
        dark = darkPicture.flatMap(NSImage.init(data:))
        self.iteration = iteration
        self.units = units
    }

    public var body: some View {
        VStack(spacing: 14) {
            if let picture = scheme == .dark ? dark ?? light : light {
                Image(nsImage: picture).resizable().interpolation(.high).scaledToFit()
                    .clipShape(.rect(cornerRadius: look.shape.card))
                    .overlay { RoundedRectangle(cornerRadius: look.shape.card).strokeBorder(look.colours.cardBorder) }
                    .accessibilityLabel("Picture of the part")
            } else {
                ContentUnavailableView("No Part Yet", systemImage: "cube.transparent", description: Text("This design has no picture."))
            }
            if let iteration { facts(iteration) }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(look.colours.panel)
    }

    @ViewBuilder private func facts(_ iteration: Iteration) -> some View {
        if let metrics = iteration.metrics {
            TitleBlock(size: metrics.size, units: units).fixedSize()
                .background(look.colours.caption)
                .clipShape(.rect(cornerRadius: look.shape.caption))
                .overlay { RoundedRectangle(cornerRadius: look.shape.caption).strokeBorder(look.colours.captionBorder) }
        }
        VStack(spacing: 3) {
            ForEach(Self.facts(iteration, units), id: \.self) { Text($0).font(look.type.event).monospacedDigit().foregroundStyle(.secondary) }
        }
        .multilineTextAlignment(.center)
    }

    /// What is said under the part's size: the print's figures, and whether its checks passed.
    static func facts(_ iteration: Iteration?, _ units: DisplayUnits) -> [String] {
        guard let iteration else { return [] }
        guard let metrics = iteration.metrics else { return ["The part does not build"] }
        let failed = metrics.checks.count { $0.status == .fail }
        let checks = metrics.checks.isEmpty ? nil : failed == 0 ? "Checks passed" : failed == 1 ? "1 check failed" : "\(failed) checks failed"
        return [metrics.slice?.figures(in: units), metrics.slice?.colourFigures, checks].compactMap(\.self)
    }
}
