import Core
import SwiftUI

/// What stands along the bottom of the part's area: its size, what is selected and the standard
/// views, in one row where there is room. Where there is not, the selection has a row of its own
/// above the rest, which is kept free also when nothing is selected: the part does not move when
/// it is clicked, and is never covered.
struct PartFooter: View {
    /// The narrowest area with room for one row.
    static let widthForOneRow: CGFloat = 880

    let model: WindowModel
    /// The width of the part's area, between the panes.
    let width: CGFloat
    private var state: DesignState { model.state }
    private var isOneRow: Bool { width >= Self.widthForOneRow }

    var body: some View {
        if isOneRow {
            HStack(spacing: 12) {
                if state.hasPart { SizeCaption(size: state.size, units: state.units, showsGrid: true).fixedSize().accessibilitySortPriority(1) }
                Spacer(minLength: 0)
                selection
                Spacer(minLength: 0)
                if state.hasPart { ViewButtons(model: model).fixedSize(horizontal: true, vertical: false) }
            }
            .fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(spacing: 10) {
                selection.frame(height: 40)
                if state.hasPart {
                    ViewThatFits(in: .horizontal) {
                        row(showsGrid: true, showsViews: true)
                        row(showsGrid: false, showsViews: true)
                        row(showsGrid: true, showsViews: false)
                        row(showsGrid: false, showsViews: false)
                    }
                }
            }
        }
    }

    private func row(showsGrid: Bool, showsViews: Bool) -> some View {
        HStack(spacing: 0) {
            SizeCaption(size: state.size, units: state.units, showsGrid: showsGrid).fixedSize()
            Spacer(minLength: showsViews ? 12 : 0)
            if showsViews { ViewButtons(model: model).fixedSize(horizontal: true, vertical: false) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var selection: some View {
        ZStack { if let selection = state.selection { SelectionCapsule(model: model, selection: selection) } }
            .accessibilityElement(children: .contain)
            .accessibilitySortPriority(2)
    }
}

/// The size as the title block of a drawing: a cell for each side, and one for the grid under the
/// part, so that the grid is a ruler.
private struct SizeCaption: View {
    @Environment(\.look) private var look
    let size: [Double]?
    let units: DisplayUnits
    let showsGrid: Bool

    var body: some View {
        HStack(spacing: 0) {
            if let size {
                TitleBlock(size: size, units: units)
                    .help("The part’s overall size: width × depth × height")
            }
            if showsGrid || size == nil {
                if size != nil { TitleBlock.rule(look) }
                TitleBlock.cell("Grid", units.lengthText(millimetres: units.gridSpacing), look)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Bed grid: \(units.spokenGridCaption)")
            }
        }
        .onPaper()
        .accessibilityElement(children: .contain)
    }
}

/// A part's width, depth and height, each in a cell of its own.
struct TitleBlock: View {
    @Environment(\.look) private var look
    let size: [Double]
    let units: DisplayUnits

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(zip(["Width", "Depth", "Height"], size).enumerated()), id: \.offset) { index, side in
                if index > 0 { Self.rule(look) }
                Self.cell(side.0, units.lengthText(millimetres: side.1), look)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Overall size: \(units.spokenSizeText(millimetres: size))")
    }

    static func rule(_ look: Look) -> some View { Rectangle().fill(look.colours.captionBorder).frame(width: 1) }

    static func cell(_ name: String, _ value: String, _ look: Look) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(name).font(look.type.detail).foregroundStyle(.secondary)
            Text(value).font(look.type.size).monospacedDigit().textSelection(.enabled)
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
    }
}

/// The standard views, one press away, in cells as the title block across from them.
private struct ViewButtons: View {
    @Environment(\.look) private var look
    let model: WindowModel
    private static let commands: [(command: Command, symbol: String)] = [
        (.viewTop, "square.tophalf.filled"), (.viewFront, "square.bottomhalf.filled"), (.viewRight, "square.righthalf.filled"),
        (.viewIsometric, "cube"), (.zoomToFit, "arrow.up.left.and.down.right.magnifyingglass"),
    ]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Self.commands, id: \.command) { command, symbol in
                if command != .viewTop { TitleBlock.rule(look) }
                Button { model.perform(command) } label: { Label(command.title, systemImage: symbol).labelStyle(.iconOnly) }
                    .buttonStyle(PaperButton())
                    .help(command.title).disabled(!model.isEnabled(command))
            }
        }
        .onPaper()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Standard views")
    }
}

/// Fills its cell, and darkens under the pointer and more when pressed.
private struct PaperButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Cell(configuration: configuration) }

    private struct Cell: View {
        let configuration: Configuration
        @State private var isUnderPointer = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .foregroundStyle(isEnabled ? .primary : .tertiary)
                .frame(width: 36).frame(minHeight: 32, maxHeight: .infinity)
                .background(.primary.opacity(!isEnabled ? 0 : configuration.isPressed ? 0.18 : isUnderPointer ? 0.08 : 0))
                .contentShape(.rect)
                .onHover { isUnderPointer = $0 }
        }
    }
}

private struct SelectionCapsule: View {
    @Environment(\.look) private var look
    let model: WindowModel
    let selection: Selection
    var body: some View {
        HStack(spacing: 10) {
            name
                .help(model.name(of: selection))
                .accessibilityLabel("Selected: \(model.spokenName(of: selection))")
            Button(Command.askAboutThis.title) { model.perform(.askAboutThis) }.fixedSize()
            Button("Clear Selection", systemImage: "xmark") { model.perform(.clearSelection) }
                .labelStyle(.iconOnly).fixedSize()
        }
        .floats()
    }

    /// As much of it as there is room for, and never half a word: the short name goes without its
    /// symbol, and then on two lines, before that.
    private var name: some View {
        let short = model.shortName(of: selection)
        return ViewThatFits(in: .horizontal) {
            marked(model.name(of: selection))
            marked(short)
            Text(short).lineLimit(1)
            Text(short).font(look.type.detail).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func marked(_ words: String) -> some View {
        Label { Text(words) } icon: { Image(systemName: "scope").foregroundStyle(look.colours.own) }.lineLimit(1)
    }
}

extension View {
    /// Paper laid over the part. It covers a little of what is under it, and all of it for
    /// someone who asked the Mac for less transparency or more contrast.
    fileprivate func onPaper() -> some View { modifier(Paper()) }

    /// A capsule of controls that floats over the part. The system makes the glass opaque where
    /// it is asked for less transparency.
    func floats() -> some View { modifier(FloatingCapsule()) }
}

private struct Paper: ViewModifier {
    @Environment(\.look) private var look
    @Environment(\.accessibilityReduceTransparency) private var isOpaque
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .background(look.colours.caption.opacity(isOpaque || contrast == .increased ? 1 : look.colours.captionOpacity))
            .clipShape(.rect(cornerRadius: look.shape.caption))
            .overlay { RoundedRectangle(cornerRadius: look.shape.caption).strokeBorder(look.colours.captionBorder) }
    }
}

private struct FloatingCapsule: ViewModifier {
    @Environment(\.look) private var look

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, look.space.capsule.width).padding(.vertical, look.space.capsule.height)
            .glassEffect(.regular, in: .capsule)
            .accessibilityElement(children: .contain)
    }
}
