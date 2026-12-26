import Core
import SwiftUI

/// The design's parameters as controls, one form section per heading in its code.
struct ParameterSections: View {
    let model: WindowModel
    private var state: DesignState { model.state }

    /// Runs of parameters under one heading, in the code's order.
    private var groups: [(heading: String?, parameters: [Parameter])] {
        parameters.reduce(into: []) { groups, parameter in
            if let last = groups.last, last.heading == parameter.group {
                groups[groups.count - 1].parameters.append(parameter)
            } else {
                groups.append((parameter.group, [parameter]))
            }
        }
    }

    /// The design's parameters, or those of the earlier iteration on screen with the values it had.
    private var parameters: [Parameter] {
        guard state.previewing != nil else { return state.parameters }
        let values = model.shownIteration?.parameters ?? [:]
        return state.parameters.compactMap { parameter in
            guard let value = values[parameter.name] else { return nil }
            var parameter = parameter
            parameter.value = value
            return parameter
        }
    }

    private var emptyText: String {
        if !state.hasPart { "Parameters appear once there is a part." }
        else if state.previewing != nil { "This iteration has no parameters." }
        else if state.activity.phase == .building { "Reading the parameters…" }
        else { "This design has no parameters to adjust." }
    }

    var body: some View {
        if parameters.isEmpty {
            FoldingSection(model: model, id: "parameters", title: "Parameters") {
                Text(emptyText)
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
            FoldingSection(model: model, id: index == 0 ? "parameters" : "parameters: \(group.heading ?? "")",
                           title: index == 0 ? group.heading.map { "Parameters: \($0)" } ?? "Parameters" : group.heading ?? "Other",
                           summary: "\(group.parameters.count) \(group.parameters.count == 1 ? "setting" : "settings")",
                           problem: problem(in: group.parameters)) {
                ForEach(group.parameters) { ParameterRow(model: model, parameter: $0) }
            } footer: {
                if index == 0, let resizedNote { Text(resizedNote).font(.caption).foregroundStyle(.secondary) }
                if index == 0, let lockedReason { Text(lockedReason).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    /// The value in this group that does not build.
    private func problem(in parameters: [Parameter]) -> String? {
        guard state.previewing == nil, let failed = state.failedValue, parameters.contains(where: { $0.name == failed.parameter }) else { return nil }
        return "\(failed.parameter): \(failed.message)"
    }

    /// The lengths of a design that was resized are those from before, which the object shows otherwise.
    private var resizedNote: String? {
        let steps = parameters.filter(\.resizesTheObject)
        guard steps.count == 1, let percent = steps[0].value.number, percent != 100 else { return nil }
        return "The object is resized to \(percent.formatted(.number.precision(.fractionLength(0...1))))% of the lengths here."
    }

    private var lockedReason: String? {
        guard state.parametersLocked else { return nil }
        return state.isTurnRunning ? "Locked while \(state.agent.displayName) works." : "Locked while you look at an earlier iteration."
    }
}

struct ParameterRow: View {
    @Environment(\.look) private var look
    let model: WindowModel
    let parameter: Parameter
    private var scale: ParameterScale { ParameterScale(parameter: parameter, units: model.state.units) }

    /// Marks what has to do with the selected face, here and in the Selection section.
    static let selectionSymbol = "scope"
    private var changesSelection: Bool { model.state.selectionParameters.contains(parameter.name) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent {
                control
            } label: {
                HStack(spacing: 4) {
                    Text(parameter.label).help(scale.help)
                    if changesSelection {
                        Image(systemName: Self.selectionSymbol).imageScale(.small).foregroundStyle(look.colours.own)
                            .help("Changes the selected face").accessibilityLabel("Changes the selected face")
                    }
                }
            }
            if parameter.value.number != nil, let range = parameter.range {
                Slider(value: position(in: range), in: scale.shown(range.lowerBound)...scale.shown(range.upperBound)) { Text(parameter.label) }
                    .labelsHidden().controlSize(.small)
                    .accessibilityValue(scale.spoken(current))
            }
            if let failed = model.state.failedValue, failed.parameter == parameter.name, !isEarlier { failure(failed) }
        }
        .disabled(model.state.parametersLocked)
    }

    @ViewBuilder private var control: some View {
        switch parameter.value {
        case .number(let own):
            let number = current.number ?? own
            HStack(spacing: 4) {
                NumberField(label: parameter.label, scale: scale, stored: number) { set($0) }
                unit.frame(width: 20, alignment: .leading)
                // The range is a hint, so the stepper goes past it.
                Stepper(parameter.label) { set(scale.stepped(number, up: true)) } onDecrement: { set(scale.stepped(number, up: false)) }
                    .labelsHidden()
                    .accessibilityValue(scale.spoken(current))
                    .accessibilityIdentifier("stepper-\(parameter.name)")
            }
        case .flag:
            Toggle(parameter.label, isOn: Binding(get: { current.flag ?? false }, set: { model.set(parameter, to: .flag($0)) }))
                .labelsHidden()
        case .text:
            WordField(label: parameter.label, value: text) { model.set(parameter, to: .text($0)) ? $0 : nil }
        case .tuple(let own):
            let numbers = if case .tuple(let numbers) = current, numbers.count == own.count { numbers } else { own }
            HStack(spacing: 4) {
                ForEach(numbers.indices, id: \.self) { index in
                    NumberField(label: "\(parameter.label), value \(index + 1) of \(numbers.count)", scale: scale, stored: numbers[index], width: 54) {
                        var changed = numbers
                        changed[index] = $0
                        return model.set(parameter, to: .tuple(changed))
                    }
                }
                unit
            }
        }
    }

    private var unit: some View {
        // A space keeps the row's height and alignment when there is no unit.
        Text(scale.unitLabel.isEmpty ? " " : scale.unitLabel).font(.caption).foregroundStyle(.secondary)
            .accessibilityLabel(scale.spokenUnit)
            .accessibilityHidden(scale.unitLabel.isEmpty)
    }

    private func failure(_ failed: FailedValue) -> some View {
        let problem = BuildProblem(failed.message)
        return VStack(alignment: .leading, spacing: 4) {
            // The value is in the field above, and may be in the reason too, rounded differently.
            Problem("This value does not build. \(model.shown(problem.sentence)) The part shown is the last one that did.",
                    symbol: "exclamationmark.triangle.fill")
                .font(.caption)
                .accessibilityLabel("This value does not build. \(model.spoken(problem.sentence)) The part shown is the last one that did.")
                .fixedSize(horizontal: false, vertical: true)
            ProblemDetails(problem: problem, words: model.shown)
            Button("Go Back to \(scale.text(parameter.value))") { model.set(parameter, to: parameter.value) }
                .controlSize(.small).accessibilityLabel("Go Back to \(scale.spoken(parameter.value))")
        }
    }

    private var isEarlier: Bool { model.state.previewing != nil }

    private var current: ParameterValue { isEarlier ? parameter.value : model.state.value(of: parameter) }

    private var text: String { if case .text(let text) = current { text } else { "" } }

    @discardableResult private func set(_ number: Double) -> Bool { model.set(parameter, to: .number(number)) }

    /// The slider's knob, in the units shown.
    private func position(in range: ClosedRange<Double>) -> Binding<Double> {
        Binding(
            get: { scale.shown(current.number ?? 0) },
            set: { if let number = scale.slid(to: $0, from: current.number ?? 0, in: range) { set(number) } })
    }

}

/// A number typed by hand. It takes effect on Return or when the field loses the focus, so
/// typing "12" does not build a 1 mm part on the way. Leaving it as it was changes nothing.
private struct NumberField: View {
    let label: String
    let scale: ParameterScale
    let stored: Double
    var width: CGFloat = 60
    let commit: (Double) -> Bool
    var body: some View {
        WordField(label: label, value: scale.number(stored), width: width) { text in
            // "1 1/2" and "25 mm" were typed; the field goes on in its own unit.
            scale.typed(text, over: stored).flatMap { commit($0) ? scale.number($0) : nil }
        }
    }
}

/// A word typed by hand, taking effect the same way. What is not taken goes back to what it was.
private struct WordField: View {
    let label: String
    let value: String
    var width: CGFloat = 110
    /// What the field says from now on, or `nil` if the design is not being changed.
    let commit: (String) -> String?
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(label, text: $draft)
            .labelsHidden().textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: width)
            .focused($focused)
            .onSubmit(finish)
            .onChange(of: focused) { if !focused { finish() } }
            .onChange(of: value, initial: true) { draft = value }
    }

    private func finish() {
        draft = commit(draft) ?? value
    }
}
