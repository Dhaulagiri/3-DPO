import AppKit
import Core
import SwiftUI

/// Object or layers, in cells as the standard views beside it. Where there is no room for the
/// words it is one button with a symbol, which stays dark while the layers are shown.
struct LayerSwitch: View {
    @Environment(\.look) private var look
    let model: WindowModel
    var isNamed = true

    var body: some View {
        HStack(spacing: 0) {
            if isNamed {
                cell("Object", shows: false)
                TitleBlock.rule(look)
                cell("Layers", shows: true)
            } else {
                Button("Layers", systemImage: "square.3.layers.3d") { model.showLayers(!model.showsLayers) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(PaperButton(isChosen: model.showsLayers))
                    .disabled(model.printFileToSend == nil)
                    .help(model.showsLayers ? "Show the object" : layersHelp)
                    .accessibilityAddTraits(model.showsLayers ? .isSelected : [])
            }
        }
        .onPaper()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("What the 3D view shows")
    }

    private var layersHelp: String {
        model.printFileToSend == nil ? "The layers can be shown once the design has been sliced" : "Show the sliced print layer by layer"
    }

    private func cell(_ title: String, shows layers: Bool) -> some View {
        let isChosen = model.showsLayers == layers
        return Button { model.showLayers(layers) } label: { Text(title).fontWeight(isChosen ? .semibold : .regular) }
            .buttonStyle(PaperButton(isChosen: isChosen, width: 58))
            .disabled(layers && model.printFileToSend == nil)
            .help(layers ? layersHelp : "Show the object")
            .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

/// Which layer is shown, what happens in it and what its colours mean. Its height is the same for
/// every layer of a print, so that nothing moves while the slider does.
struct LayerPanel: View {
    @Environment(\.look) private var look
    let model: WindowModel

    var body: some View {
        content
            .padding(.horizontal, 14).padding(.vertical, 10)
            .frame(maxWidth: 620)
            .onPaper()
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Sliced print")
    }

    @ViewBuilder private var content: some View {
        if let print = model.print {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(model.layerTitle).font(look.type.size)
                    Text("\(model.layerHeight) high").font(look.type.size).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .monospacedDigit().lineLimit(1)
                // The slider says both, and what changes.
                .accessibilityHidden(true)
                LayerSlider(layer: model.shownLayer, count: print.layers.count, words: model.spokenLayer) { model.show(layer: $0) }
                    .disabled(print.layers.count < 2)
                // The line is there for every layer, and says something in few of them.
                Text(model.layerChanges ?? " ").font(.callout).lineLimit(1).help(model.layerChanges ?? "")
                    .accessibilityHidden(true)
                Legend(model: model, print: print)
                if let note = model.layerNote {
                    Text(note).font(look.type.detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        } else if case .failed(let reason)? = model.state.layers {
            HStack(spacing: 10) {
                Problem("The layers could not be shown. \(reason)", symbol: "exclamationmark.triangle.fill").fixedSize(horizontal: false, vertical: true)
                Button("Try Again") { model.actions.readLayers() }.fixedSize()
            }
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Reading the layers…")
            }
        }
    }
}

/// The filaments by colour and name, and what is printed besides the object, each of which can be
/// left out to see past it. Supports are hatched, here and in the picture.
private struct Legend: View {
    let model: WindowModel
    let print: PrintLayers
    private var extras: [(kind: PrintLayers.Kind, name: String)] {
        [(.support, "Supports"), (.tower, "Prime tower")].filter { print.kinds.contains($0.0) }
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { filaments; toggles }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 14) { filaments }
                HStack(spacing: 14) { toggles }
            }
        }
        .font(.callout)
    }

    @ViewBuilder private var filaments: some View {
        ForEach(print.filaments, id: \.self) { slot in
            let name = model.filamentName(slot)
            HStack(spacing: 5) {
                Swatch(hex: model.filamentColours[slot])
                Text(name.prefix(1).uppercased() + name.dropFirst()).lineLimit(1)
            }
            .fixedSize()
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder private var toggles: some View {
        ForEach(extras, id: \.kind) { kind, name in
            Toggle(isOn: Binding { !model.layers.hidden.contains(kind) } set: { _ in model.toggle(kind) }) {
                HStack(spacing: 5) {
                    if kind == .support { HatchedSwatch() }
                    Text(name).lineLimit(1)
                }
            }
            .toggleStyle(.checkbox)
            .fixedSize()
            .accessibilityLabel("Show \(name.lowercased())")
        }
    }
}

/// The hatching that supports have in the picture, whatever filament they are printed in.
private struct HatchedSwatch: View {
    @Environment(\.look) private var look

    var body: some View {
        Canvas { context, size in
            var lines = Path()
            for x in stride(from: -size.height, to: size.width, by: 4) {
                lines.move(to: CGPoint(x: x, y: size.height))
                lines.addLine(to: CGPoint(x: x + size.height, y: 0))
            }
            context.stroke(lines, with: .style(look.colours.captionBorder), lineWidth: 1.2)
        }
        .overlay { Rectangle().strokeBorder(look.colours.captionBorder) }
        .frame(width: 18, height: 14)
        .accessibilityHidden(true)
    }
}

/// A slider that stops at every layer. SwiftUI's moves by a share of its length with the arrow keys
/// and VoiceOver, which on a tall print is several layers.
private struct LayerSlider: NSViewRepresentable {
    let layer: Int
    let count: Int
    let words: String
    let show: (Int) -> Void

    func makeNSView(context: Context) -> LayerNSSlider {
        let slider = LayerNSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
        slider.isContinuous = true
        slider.setAccessibilityLabel("Layer")
        return slider
    }

    func updateNSView(_ slider: LayerNSSlider, context: Context) {
        slider.show = show
        slider.maxValue = Double(max(count - 1, 1))
        if slider.integerValue != layer { slider.integerValue = layer }
        slider.isEnabled = context.environment.isEnabled
        slider.setAccessibilityValueDescription(words)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LayerNSSlider, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 300, height: nsView.intrinsicContentSize.height)
    }
}

final class LayerNSSlider: NSSlider {
    var show: (Int) -> Void = { _ in }

    /// A click on it gives it the arrow keys, also without Full Keyboard Access.
    override var acceptsFirstResponder: Bool { isEnabled }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }

    override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        show(Int(doubleValue.rounded()))
        return true
    }

    private func step(by step: Int) {
        let to = min(max(Int(doubleValue.rounded()) + step, 0), Int(maxValue))
        integerValue = to
        show(to)
    }

    /// The arrows go one layer, Page Up and Page Down ten, and Home and End to the first and the last.
    override func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .upArrow?, .rightArrow?: step(by: 1)
        case .downArrow?, .leftArrow?: step(by: -1)
        case .pageUp?: step(by: 10)
        case .pageDown?: step(by: -10)
        case .home?: step(by: -Int(maxValue))
        case .end?: step(by: Int(maxValue))
        default: super.keyDown(with: event)
        }
    }

    override func accessibilityPerformIncrement() -> Bool {
        step(by: 1)
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        step(by: -1)
        return true
    }
}
