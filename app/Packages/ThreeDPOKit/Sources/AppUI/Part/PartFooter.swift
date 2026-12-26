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
        VStack(spacing: 10) {
            if model.showsLayers { LayerPanel(model: model) }
            bar
        }
    }

    @ViewBuilder private var bar: some View {
        if isOneRow {
            HStack(spacing: 12) {
                if state.hasPart { SizeCaption(model: model, showsGrid: true).fixedSize().accessibilitySortPriority(1) }
                Spacer(minLength: 0)
                selection
                Spacer(minLength: 0)
                if state.hasPart { views() }
            }
            .fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(spacing: 10) {
                if !model.showsLayers { selection.frame(height: 40) }
                if state.hasPart {
                    ViewThatFits(in: .horizontal) {
                        row(showsGrid: true, showsViews: true)
                        row(showsGrid: true, showsViews: true, namesLayers: false)
                        row(showsGrid: false, showsViews: true, namesLayers: false)
                        row(showsGrid: true, showsViews: false)
                        row(showsGrid: false, showsViews: false, namesLayers: false)
                    }
                }
            }
        }
    }

    private func row(showsGrid: Bool, showsViews: Bool, namesLayers: Bool = true) -> some View {
        HStack(spacing: 0) {
            SizeCaption(model: model, showsGrid: showsGrid).fixedSize()
            Spacer(minLength: 12)
            if showsViews { views(namesLayers: namesLayers) } else { layerSwitch(isNamed: namesLayers) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func views(namesLayers: Bool = true) -> some View {
        HStack(spacing: 10) {
            layerSwitch(isNamed: namesLayers)
            ViewButtons(model: model)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    /// An earlier iteration has no print file to show the layers of.
    @ViewBuilder private func layerSwitch(isNamed: Bool) -> some View {
        if state.previewing == nil { LayerSwitch(model: model, isNamed: isNamed).fixedSize(horizontal: true, vertical: false) }
    }

    private var selection: some View {
        ZStack { if let selection = state.selection, !model.showsLayers { SelectionCapsule(model: model, selection: selection) } }
            .accessibilityElement(children: .contain)
            .accessibilitySortPriority(2)
    }
}

/// The size as the title block of a drawing: a cell for each side, and one for the grid under the
/// part, so that the grid is a ruler.
private struct SizeCaption: View {
    @Environment(\.look) private var look
    let model: WindowModel
    let showsGrid: Bool
    private var size: [Double]? { model.state.size }
    private var units: DisplayUnits { model.state.units }

    var body: some View {
        HStack(spacing: 0) {
            if let size {
                ResizableTitleBlock(model: model, size: size)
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
            ForEach(Array(zip(SizeSide.allCases, size)), id: \.0) { side, length in
                if side != .x { Self.rule(look) }
                Self.cell(side.name, units.lengthText(millimetres: length), look)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Overall size: \(units.spokenSizeText(millimetres: size))")
    }

    static func rule(_ look: Look) -> some View { Rectangle().fill(look.colours.captionBorder).frame(width: 1) }

    static func cell(_ name: String, _ value: String, _ look: Look) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(name).font(look.type.detail).foregroundStyle(.secondary)
            Text(value).font(look.type.size).monospacedDigit()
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

/// Fills its cell, and darkens under the pointer and more when pressed. The chosen one of several
/// stays dark.
struct PaperButton: ButtonStyle {
    var isChosen = false
    var width: CGFloat = 36

    func makeBody(configuration: Configuration) -> some View { Cell(configuration: configuration, isChosen: isChosen, width: width) }

    private struct Cell: View {
        let configuration: Configuration
        let isChosen: Bool
        let width: CGFloat
        @State private var isUnderPointer = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .foregroundStyle(isEnabled ? .primary : .tertiary)
                .frame(width: width).frame(minHeight: 32, maxHeight: .infinity)
                .background(.primary.opacity(!isEnabled ? 0 : configuration.isPressed ? 0.18 : isChosen ? 0.13 : isUnderPointer ? 0.08 : 0))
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
    func onPaper() -> some View { modifier(Paper()) }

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
