import Core
import SwiftUI

/// Changes to an imported model that need no agent. Sizes are typed in the user's units and
/// handed on in millimetres. Each change is one iteration, which Undo takes back.
struct ChangeModelSection: View {
    let model: WindowModel
    @State private var longest: Double?
    @State private var thickness: Double? = Self.usual.thickness
    @State private var margin: Double? = 0
    @State private var clearance: Double? = Self.usual.clearance
    @State private var opening = 0

    /// In millimetres.
    static let usual = (thickness: 2.0, clearance: 0.3)

    private var state: DesignState { model.state }
    private var units: DisplayUnits { state.units }

    var body: some View {
        FoldingSection(model: model, id: "change-model", title: "Change the Model") {
            Group {
                    let side = state.size?.max() ?? 0
                    LengthField(label: "Longest side", units: units, start: side, millimetres: $longest)
                    Button("Scale to This Size") { scale() }
                        .disabled(longest.map { $0 <= 0 || abs($0 - side) < 0.01 } ?? true)

                    LengthField(label: "Base thickness", units: units, start: Self.usual.thickness, millimetres: $thickness)
                    LengthField(label: "Base margin", units: units, start: 0, millimetres: $margin)
                    Button("Add Base") { addBase() }.disabled((thickness ?? 0) <= 0 || (margin ?? -1) < 0)

                    if let measurement = state.measurement {
                        MeasurementRows(measurement: measurement, units: units)
                        if !measurement.openings.isEmpty { peg(for: measurement.openings) }
                    } else {
                        Button("Measure and Find Openings") { model.actions.changeModel(.measure) }
                    }
            }
            .disabled(state.parametersLocked)
        }
    }

    @ViewBuilder private func peg(for openings: [CircularOpening]) -> some View {
        Picker("Opening", selection: $opening) {
            ForEach(Array(openings.enumerated()), id: \.offset) { index, opening in
                Text(Self.name(of: opening, at: index, in: units)).tag(index)
            }
        }
        if openings.indices.contains(opening) {
            Text(Self.place(of: openings[opening], in: units)).font(.caption).foregroundStyle(.secondary)
        }
        LengthField(label: "Clearance", units: units, start: Self.usual.clearance, millimetres: $clearance)
        Button("Make a Peg for This Opening") { makePeg(for: openings) }
            .disabled((clearance ?? -1) < 0 || !openings.indices.contains(opening))
        Text("The peg takes the model’s place. Undo or Go Back brings the model back.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    /// By letter, because the agent counts openings from 0 and a person from 1.
    static func name(of opening: CircularOpening, at index: Int, in units: DisplayUnits) -> String {
        let letter = index < 26 ? String(UnicodeScalar(UInt8(65 + index))) : "\(index + 1)"
        return "\(letter): \(units.lengthText(millimetres: opening.diameter)) across, along \(opening.axis.uppercased())"
    }

    static func place(of opening: CircularOpening, in units: DisplayUnits) -> String {
        let places = zip(["X", "Y", "Z"], opening.centre).map { "\($0) \(units.lengthText(millimetres: $1))" }
        return "Its center is at " + places.joined(separator: ", ")
    }

    private func scale() {
        guard let longest, longest > 0 else { return }
        model.changePart { [model] in
            model.actions.changeModel(.scale(.longestSide(longest)))
        }
    }

    private func addBase() {
        guard let thickness, let margin, thickness > 0, margin >= 0 else { return }
        model.changePart { [model] in model.actions.changeModel(.addBase(thickness: thickness, margin: margin)) }
    }

    private func makePeg(for openings: [CircularOpening]) {
        guard let clearance, clearance >= 0, openings.indices.contains(opening) else { return }
        model.changePart { [model, opening] in
            model.actions.changeModel(.fitTo(opening: opening, clearance: clearance))
        }
    }
}

private struct MeasurementRows: View {
    let measurement: MeshMeasurement
    let units: DisplayUnits

    var body: some View {
        LabeledContent("Size", value: units.sizeText(millimetres: measurement.size))
        LabeledContent("Volume", value: units.volumeText(cubicMillimetres: measurement.volume))
        LabeledContent("Flat area on the bed", value: units.areaText(squareMillimetres: measurement.flatBottomArea))
        if measurement.bodies > 1 { LabeledContent("Separate pieces", value: "\(measurement.bodies)") }
        if measurement.openings.isEmpty {
            Text("No circular openings were found.").font(.callout).foregroundStyle(.secondary)
        }
    }
}

/// A length typed in the user's units and kept in millimetres. `nil` while what is typed is not a
/// number.
struct LengthField: View {
    let label: String
    let units: DisplayUnits
    /// What it says until the user types, in millimetres.
    let start: Double
    @Binding var millimetres: Double?
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        LabeledContent(label) {
            HStack(spacing: 4) {
                TextField(label, text: $text)
                    .labelsHidden().textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 60)
                    .focused($focused)
                    .onSubmit(tidy)
                    .onChange(of: focused) { if !focused { tidy() } }
                    .onChange(of: text) { millimetres = Self.millimetres(typed: text, in: units, shown: millimetres) }
                Text(units.lengthSymbol).font(.caption).foregroundStyle(.secondary).frame(width: 20, alignment: .leading)
            }
        }
        .onChange(of: start, initial: true) { show(start) }
        .onChange(of: units) { show(millimetres ?? start) }
    }

    private func show(_ value: Double) {
        millimetres = value
        text = units.editableNumber(millimetres: value)
    }

    /// Once it is typed, a fraction or a length in another unit is written as the field writes
    /// them, and what is not a length goes back to what was there to begin with.
    ///
    /// It reads the text, because the focus can go before the change to the text has been noticed.
    private func tidy() { show(Self.millimetres(typed: text, in: units, shown: millimetres) ?? start) }

    /// The length that was typed, to a ten-thousandth of a millimetre. While the field still says
    /// what `shown` is written as, it is `shown`: the text is rounded, and the length is not.
    static func millimetres(typed: String, in units: DisplayUnits, shown: Double?) -> Double? {
        let typed = typed.trimmingCharacters(in: .whitespaces)
        if let shown, typed == units.editableNumber(millimetres: shown) { return shown }
        return units.millimetres(typed: typed).map { ($0 * 10_000).rounded() / 10_000 }
    }
}
