import Core
import Foundation

/// A parameter's numbers as its control shows and takes them. The design keeps lengths in
/// millimetres; the control works in the units the user reads, in round steps of those units.
/// Angles, counts and numbers whose unit the code does not say are the same on both sides.
struct ParameterScale {
    let parameter: Parameter
    let units: DisplayUnits

    private var isLength: Bool { parameter.unit == "mm" }

    var unitLabel: String {
        switch parameter.unit {
        case "deg": "°"
        case "count", nil: ""
        case "mm": units.lengthSymbol
        case let unit?: unit
        }
    }

    func shown(_ stored: Double) -> Double { isLength ? units.length(millimetres: stored) : stored }

    /// A shown number as the design is to keep it.
    func stored(_ shown: Double) -> Double { keeping(isLength ? units.millimetres(length: shown) : shown) }

    /// Whole for a count, otherwise on a hundredth. Inches are kept to a ten-thousandth of a
    /// millimetre, so that 1/16 in stays 1/16 in.
    private func keeping(_ number: Double) -> Double {
        if parameter.isWholeNumber { return number.rounded() }
        let scale: Double = isLength && units == .imperial ? 10_000 : 100
        return (number * scale).rounded() / scale
    }

    // MARK: text

    /// The unit to be read aloud: "inches", "degrees".
    var spokenUnit: String {
        switch unitLabel {
        case "in": "inches"
        case "mm": "millimetres"
        case "°": "degrees"
        default: unitLabel
        }
    }

    /// The value and its unit to be read aloud: "3.937 inches", "45 degrees".
    func spoken(_ value: ParameterValue) -> String {
        guard isLength || unitLabel == "°" else { return text(value) }
        switch value {
        case .number(let number): return "\(self.number(number)) \(spokenUnit)"
        case .tuple(let numbers): return "\(numbers.map(number).joined(separator: " by ")) \(spokenUnit)"
        case .flag, .text: return text(value)
        }
    }

    /// The number as its field shows it, without the unit.
    func number(_ stored: Double) -> String {
        isLength ? units.editableNumber(millimetres: stored) : stored.formatted(.number.precision(.fractionLength(0...2)))
    }

    /// A whole value for a sentence: "3.937 in", "2", "“M3”".
    func text(_ value: ParameterValue) -> String {
        switch value {
        case .number(let number): self.number(number) + (isLength ? " \(units.lengthSymbol)" : "")
        case .tuple(let numbers): numbers.map(number).joined(separator: " × ") + (isLength ? " \(units.lengthSymbol)" : "")
        case .flag(let flag): flag ? "On" : "Off"
        case .text(let text): "“\(text)”"
        }
    }

    /// What typing `text` over `stored` makes of it, or `nil` if it is not a number or is still
    /// the number that was shown. The shown number is rounded, so taking it at its word would
    /// move a value that nobody changed. A length may be a fraction or have a unit of its own.
    func typed(_ text: String, over stored: Double) -> Double? {
        guard let number = read(text), number != read(self.number(stored)) else { return nil }
        let value = keeping(number)
        return value == stored ? nil : value
    }

    /// The number in a text, as the design has it.
    private func read(_ text: String) -> Double? {
        if isLength { return units.millimetres(typed: text) }
        // A format style would take "100 mm" for 100; this wants the whole text.
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter.number(from: text.trimmingCharacters(in: .whitespaces))?.doubleValue
    }

    /// The name and the comment from the code: "WALL: 0.047..0.157 in". A comment on a length
    /// leaves the unit out, so its range is given one. If it has other numbers in it, nothing says
    /// what they are, and the comment is shown as written with a word about its unit.
    var help: String {
        guard var hint = parameter.hint else { return parameter.name }
        guard isLength, units == .imperial else { return "\(parameter.name): \(hint)" }
        let range = /-?\d+(\.\d+)?\.\.-?\d+(\.\d+)?/
        let size = /[-\d.]+ mm(?!\w)/
        hint = hint.replacing(/^mm\b,?\s*/, with: "").replacing(range) { "\($0.output.0) mm" }.replacing(" mm mm", with: " mm")
        if hint.isEmpty { return parameter.name }
        guard !hint.replacing(size, with: "").contains(where: \.isNumber) else {
            return "\(parameter.name) (in mm in the code): \(parameter.hint ?? "")"
        }
        return "\(parameter.name): \(units.text(fromToolkit: hint))"
    }

    // MARK: steps

    /// How far one press of the stepper goes: whole numbers for counts and angles, and finer
    /// steps the narrower the sensible range is. Inches go in hundredths rather than sixteenths,
    /// because the fields show decimals and 0.0625 is not a round one.
    var step: Double {
        let (coarse, medium, fine) = isLength && units == .imperial ? (0.05, 0.01, 0.005) : (1, 0.5, 0.1)
        if parameter.isWholeNumber || parameter.kind == .angle { return 1 }
        if let range = parameter.range {
            let span = range.upperBound - range.lowerBound
            return span <= 5 ? fine : span <= 20 ? medium : coarse
        }
        return abs(parameter.value.number ?? 0) >= 20 ? coarse : medium
    }

    /// The next multiple of the step above or below a value, so that one press from 3.937 in
    /// gives 3.95 and not 3.987.
    func stepped(_ stored: Double, up: Bool) -> Double {
        let steps = shown(stored) / step
        // A value on a multiple already, give or take the arithmetic, goes to the next one.
        return self.stored((up ? (steps + 0.001).rounded(.down) + 1 : (steps - 0.001).rounded(.up) - 1) * step)
    }

    /// Where the slider's knob, put at `position`, sets the value: on the nearest multiple of the
    /// step inside the range. `nil` while the knob has not left the value it stands for.
    func slid(to position: Double, from stored: Double, in range: ClosedRange<Double>) -> Double? {
        guard abs(position - shown(stored)) > step / 1000 else { return nil }
        let low = (shown(range.lowerBound) / step - 0.001).rounded(.up), high = (shown(range.upperBound) / step + 0.001).rounded(.down)
        guard low <= high else { return self.stored(position) }
        return self.stored(min(max((position / step).rounded(), low), high) * step)
    }
}
