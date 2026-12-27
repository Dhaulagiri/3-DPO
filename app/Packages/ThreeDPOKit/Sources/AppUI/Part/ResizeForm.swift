import Core
import SwiftUI

// Resizing the object by its size under it: each side is a button, which asks for a new length or a
// percentage. The other sides follow, so the object keeps its proportions.

extension SizeSide {
    var name: String {
        switch self {
        case .x: "Width"
        case .y: "Depth"
        case .z: "Height"
        }
    }
}

extension Parameter {
    /// The step the toolkit writes to resize a design that was made here: see `threedpo/resize.py`.
    var resizesTheObject: Bool { name.hasPrefix("RESIZE_PERCENT") }
}

extension WindowModel {
    var canResize: Bool { state.hasPart && state.size?.count == 3 && state.buildError == nil && !state.parametersLocked }

    var noResizeReason: String? {
        if canResize { return nil }
        if state.previewing != nil { return "Go back to the current iteration to resize the object" }
        if state.parametersLocked { return "The object can be resized when \(state.agent.displayName) has finished" }
        return "The object can be resized once it builds"
    }

    /// Whether there are parameters to change one dimension with. Those of an imported model are of
    /// what was done to it.
    var hasDimensions: Bool { source == nil && state.parameters.contains { !$0.resizesTheObject } }
}

/// The title block with its cells as buttons.
struct ResizableTitleBlock: View {
    @Environment(\.look) private var look
    let model: WindowModel
    let size: [Double]
    private var units: DisplayUnits { model.state.units }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(zip(SizeSide.allCases, size)), id: \.0) { side, length in
                if side != .x { TitleBlock.rule(look) }
                Button { model.resizing = side } label: { TitleBlock.cell(side.name, units.lengthText(millimetres: length), look) }
                    .buttonStyle(SizeButton()).pointerStyle(model.canResize ? .link : nil)
                    .disabled(!model.canResize)
                    .help(model.noResizeReason ?? "The object’s \(side.name.lowercased()). Click to resize the object.")
                    .accessibilityLabel("\(side.name): \(units.spokenSizeText(millimetres: [length]))")
                    .accessibilityHint(model.noResizeReason ?? "Resizes the object")
                    .popover(isPresented: isAsking(for: side), arrowEdge: .top) { ResizeForm(model: model, side: side) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Overall size: \(units.spokenSizeText(millimetres: size))")
    }

    private func isAsking(for side: SizeSide) -> Binding<Bool> {
        Binding(get: { model.canResize && model.resizing == side },
                set: { if !$0, model.resizing == side { model.resizing = nil } })
    }
}

/// Looks as the plain cell does, and darkens under the pointer and more when pressed.
private struct SizeButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Cell(configuration: configuration) }

    private struct Cell: View {
        let configuration: Configuration
        @State private var isUnderPointer = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .background(.primary.opacity(!isEnabled ? 0 : configuration.isPressed ? 0.18 : isUnderPointer ? 0.08 : 0))
                .contentShape(.rect)
                .onHover { isUnderPointer = $0 }
        }
    }
}

/// Asks for the new length of one side. It goes away when the object has its new size, and stays with
/// the reason if it cannot have it.
struct ResizeForm: View {
    let model: WindowModel
    let side: SizeSide
    @State private var text = ""
    /// What was typed when the object was last asked to be resized.
    @State private var asked: String?
    @FocusState private var focused: Bool

    private var state: DesignState { model.state }
    private var units: DisplayUnits { state.units }
    private var size: [Double] { state.size ?? [] }
    private var scale: MeshScale? { Self.scale(typed: text, for: side, of: size, in: units) }
    private var problem: String? { asked == text ? state.resizeProblem.map { BuildProblem($0).sentence } : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("New \(side.name.lowercased())")
                TextField("New \(side.name.lowercased())", text: $text)
                    .labelsHidden().textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 90)
                    .focused($focused)
                    .accessibilityHint("A length, or a percentage such as 150%")
                Text(text.contains("%") ? " " : units.lengthSymbol).foregroundStyle(.secondary).frame(width: 24, alignment: .leading)
                    .accessibilityHidden(true)
            }
            if let problem {
                Problem(model.shown(problem), symbol: "exclamationmark.triangle.fill").font(.callout)
                    .accessibilityLabel(model.spoken(problem)).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(outcome).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            Text(advice).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                if model.hasDimensions {
                    Button("Show Parameters") {
                        model.resizing = nil
                        model.perform(.showDesign)
                    }
                }
                Spacer()
                Button("Cancel") { model.resizing = nil }.keyboardShortcut(.cancelAction)
                Button("Resize", action: resize).keyboardShortcut(.defaultAction)
                    .disabled(scale == nil || (asked == text && problem == nil))
            }
        }
        .padding(16).frame(width: 340)
        .onAppear {
            text = size.count == 3 ? units.editableNumber(millimetres: size[side.index]) : ""
            focused = true
        }
        .onChange(of: state.size) { model.resizing = nil }
        .onChange(of: units) { old, new in
            let wasAsked = asked == text
            text = Self.retyped(text, of: size.count == 3 ? size[side.index] : nil, from: old, to: new)
            if wasAsked { asked = text }
        }
        .onChange(of: state.resizeProblem) { if let problem { model.say(model.spoken(problem)) } }
    }

    private var outcome: String {
        guard let factor = scale?.factor(for: size) else { return "Type a length, or a percentage such as 150%." }
        return "The object will be \(units.sizeText(millimetres: size.map { $0 * factor }))."
    }

    private var advice: String {
        "Everything scales with it, including holes, walls and clearances."
            + (model.hasDimensions ? " To change one dimension alone, use the design’s parameters." : "")
    }

    private func resize() {
        guard let scale else { return }
        model.changePart { [model, text] in
            asked = text
            model.actions.changeModel(.scale(scale))
        }
    }

    /// What was typed, or `nil` if it is neither a length nor a percentage, or would change nothing.
    /// What the field says once the units have changed under it: the same length, written in the
    /// new ones. A bare number would otherwise be read as so many of the new unit. A percentage,
    /// and anything that is not a length, is left as it was typed.
    static func retyped(_ text: String, of shown: Double?, from old: DisplayUnits, to new: DisplayUnits) -> String {
        guard DisplayUnits.factor(typed: text) == nil, let length = LengthField.millimetres(typed: text, in: old, shown: shown) else { return text }
        return new.editableNumber(millimetres: length)
    }

    static func scale(typed text: String, for side: SizeSide, of size: [Double], in units: DisplayUnits) -> MeshScale? {
        guard size.count == 3, let longest = size.max() else { return nil }
        let typed = DisplayUnits.factor(typed: text).map(MeshScale.factor)
            ?? LengthField.millimetres(typed: text, in: units, shown: size[side.index]).map { .side(side, $0) }
        guard let typed, let factor = typed.factor(for: size), abs(factor - 1) * longest >= 0.01 else { return nil }
        return typed
    }
}
