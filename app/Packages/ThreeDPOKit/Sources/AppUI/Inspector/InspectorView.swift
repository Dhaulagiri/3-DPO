import Core
import SwiftUI

/// The trailing inspector: the conversation, or the design's figures, parameters and checks.
struct InspectorView: View {
    @Bindable var model: WindowModel
    @Environment(\.look) private var look

    var body: some View {
        VStack(spacing: 0) {
            Picker("Inspector", selection: $model.layout.segment) {
                ForEach(InspectorSegment.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            .padding(.horizontal, 12).padding(.vertical, 8)
            Divider()
            switch model.layout.segment {
            case .conversation:
                TranscriptView(model: model)
                PromptField(model: model).padding(10)
            case .design:
                DesignForm(model: model)
            }
        }
        .background { Rectangle().fill(look.colours.panel).ignoresSafeArea() }
    }
}

private struct DesignForm: View {
    let model: WindowModel
    private var state: DesignState { model.state }

    var body: some View {
        Form {
            if let selection = state.selection { SelectionSection(model: model, selection: selection) }
            PrintSection(model: model)
            ColorsSection(model: model)
            ParameterSections(model: model)
            ChecksSection(model: model)
            FacesSection(model: model)
            if let source = model.source { SourcePlace(source: source, model: model) }
            FilesSection(model: model)
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}

private struct SelectionSection: View {
    @Environment(\.look) private var look
    let model: WindowModel
    let selection: Selection
    var body: some View {
        Section("Selection") {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.name(of: selection, withPiece: false)).accessibilityLabel(model.spokenName(of: selection))
                if let size = model.size(of: selection) {
                    Text(model.state.units.areaText(squareMillimetres: size)).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                        .spoken(model.state.units.spokenAreaText(squareMillimetres: size))
                } else {
                    Text(model.shown(selection.reference.description)).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        .spoken(model.spoken(selection.reference.description))
                }
            }
            if let piece = model.piece(of: selection) {
                LabeledContent("Piece") { HStack(spacing: 6) { Swatch(hex: piece.colour); Text("\(piece.name), \(piece.colourName.lowercased())") } }
                    .accessibilityElement(children: .combine)
            }
            if selection.reference.signature.isPoint {
                Text("An imported model has no faces to color, so this point is not marked on the part.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let parameters {
                Label { Text(parameters) } icon: { Image(systemName: ParameterRow.selectionSymbol).foregroundStyle(look.colours.own) }.font(.callout)
            }
            HStack {
                Button(Command.askAboutThis.title) { model.perform(.askAboutThis) }
                Button("Clear") { model.perform(.clearSelection) }.accessibilityLabel(Command.clearSelection.title)
            }
        }
    }

    /// Which controls below change this face: "Length and Height change this face."
    private var parameters: String? {
        let names = model.state.parameters.filter { model.state.selectionParameters.contains($0.name) }.map(\.label)
        return names.isEmpty ? nil : "\(names.formatted(.list(type: .and))) \(names.count == 1 ? "changes" : "change") this face."
    }
}

private struct PrintSection: View {
    let model: WindowModel
    private var state: DesignState { model.state }
    /// The figures of the part on screen, which may be an earlier iteration's.
    private var slice: SliceSummary? { state.previewing == nil ? state.sliceSummary : model.shownIteration?.metrics?.slice }

    /// A warning, an overhang with nothing under it, or what came of sending the file.
    private var problem: String? {
        let found = [
            slice.map { model.warning(of: $0).isEmpty ? "" : $0.warning },
            state.supportsAreTheDesigners ? nil : model.unsupportedOverhang,
            model.qualityProblem,
            state.copiesThatFit.map { "\($0) of \(state.copies) fit" },
            model.printFileToSend.flatMap { file in model.handOff.flatMap { $0.file == file ? "\($0.outcome)" : nil } },
        ].compactMap(\.self).filter { !$0.isEmpty }
        return found.isEmpty ? nil : found.joined(separator: "\n")
    }

    var body: some View {
        FoldingSection(model: model, id: "print", title: "Print", summary: slice.map { "\($0.timeText) · \($0.gramsText)" }, problem: problem) {
            if let slice {
                PrintFigures(slice: slice, units: state.units)
                LabeledContent("Layers", value: "\(slice.layers)")
                LabeledContent("Process", value: slice.presets.processName)
                PrintSummaryPlace(summary: slice, units: state.units)
                if !state.sliceIsCurrent, state.previewing == nil {
                    Label("These figures are from before the last change.", systemImage: "clock.arrow.circlepath")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !model.warning(of: slice).isEmpty {
                    Label(state.units.text(fromSlicer: slice.warning), systemImage: "exclamationmark.triangle").font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                        .spoken("Warning: \(model.spoken(state.units.text(fromSlicer: slice.warning)))")
                }
            } else if state.previewing != nil {
                Text("This iteration was not sliced.").font(.callout).foregroundStyle(.secondary)
            } else if state.activity.phase == .slicing {
                ProgressView(state.activity.text).controlSize(.small)
            } else {
                Text(state.checksFailed ? "Not sliced. Fix the failing checks first." : "Print time and filament appear after every change.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if state.hasPart { CopiesRow(model: model) }
            QualityRow(model: model)
            SupportsRow(model: model)
            // The file is the current part's, so it is not offered beside another one.
            if let file = model.printFileToSend { PrintHandoffPlace(model: model, file: file) }
            FitTestPlace(model: model)
            PrintNotePlace(model: model)
        }
    }
}

/// The figures people print by, together.
private struct PrintFigures: View {
    let slice: SliceSummary
    let units: DisplayUnits

    /// "For all 4 copies, with supports".
    private var extras: String? {
        let words = [slice.copiesText.map { "for all \($0)" }, slice.hasSupports ? "with supports" : nil].compactMap(\.self).joined(separator: ", ")
        return words.isEmpty ? nil : words.prefix(1).uppercased() + words.dropFirst()
    }

    var body: some View {
        FigureCells(figures: [("Print time", slice.timeText), ("Weight", slice.gramsText), ("Filament", units.filamentLengthText(metres: slice.metres))])
        if let extras { Text(extras).font(.callout).foregroundStyle(.secondary) }
    }
}

/// How many of the design are printed at once. The design itself stays one object.
private struct CopiesRow: View {
    let model: WindowModel
    private var state: DesignState { model.state }

    var body: some View {
        LabeledContent("Copies") {
            HStack(spacing: 4) {
                WordField(label: "Copies", value: "\(state.copies)", width: 60) { text in
                    guard let count = Int(text.trimmingCharacters(in: .whitespaces)) else { return nil }
                    model.setCopies(count)
                    return "\(state.copies)"
                }
                Stepper("Copies", value: Binding { state.copies } set: { model.setCopies($0) }, in: 1...CopyPlacement.most)
                    .labelsHidden()
                    .accessibilityValue("\(state.copies)")
                    .accessibilityIdentifier("stepper-copies")
            }
        }
        .help("Prints this many of the design at once, side by side on the bed. With the 3D view selected, Copy and then Paste adds one more.")
        .disabled(state.parametersLocked)
        if let fits = state.copiesThatFit {
            VStack(alignment: .leading, spacing: 4) {
                Label("Only \(fits) of \(state.copies) copies fit on the bed, so nothing is sliced.", systemImage: "exclamationmark.triangle").font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    .spoken("Warning: Only \(fits) of \(state.copies) copies fit on the bed, so nothing is sliced.")
                Button(fits == 1 ? "Print 1 Copy" : "Print \(fits) Copies") { model.setCopies(fits) }.disabled(state.parametersLocked)
            }
        }
        if state.copies > 1, state.projectPrint != nil {
            Text("More than one copy is sliced with 3-DPO’s own settings, not the designer’s.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Draft, Standard, Fine or Strong, with what the chosen one comes to on the design's printer.
private struct QualityRow: View {
    let model: WindowModel
    private var state: DesignState { model.state }

    var body: some View {
        if state.supportsAreTheDesigners {
            LabeledContent("Print Quality", value: "As its designer set it")
            note("This project is sliced with its designer’s settings. To choose a print quality, choose 3-DPO’s own settings under Print Settings.")
        } else if let quality = state.printer?.quality {
            Picker("Print Quality", selection: Binding { quality } set: { model.setQuality($0) }) {
                ForEach(model.offeredQualities, id: \.self) { Text($0.title).tag($0) }
            }
            .help("Draft is quicker, with thicker layers. Fine has thinner layers and takes longer. Strong has more walls and infill, and uses more filament. Standard is the process chosen in Settings.")
            .disabled(state.parametersLocked)
            if let problem = model.qualityProblem {
                Label("\(problem) Choose another.", systemImage: "exclamationmark.triangle").font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    .spoken("Warning: \(problem) Choose another.")
            } else if let offer = state.offer(of: quality), offer.problem.isEmpty {
                note(offer.details).spoken(offer.spokenDetails)
            }
            ForEach(model.missingQualities.filter { $0.quality != quality }, id: \.quality) { note($0.problem) }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// The design's choice of supports, beside what it costs. The printer, the filament and the process
/// are chosen in Settings, where this is too.
private struct SupportsRow: View {
    let model: WindowModel
    private var state: DesignState { model.state }

    var body: some View {
        if state.supportsAreTheDesigners {
            LabeledContent("Supports", value: "As its designer set them")
        } else if let printer = state.printer {
            SupportsPicker(supports: printer.supports) { model.actions.setSupports($0) }
                .disabled(state.parametersLocked)
            // The checks are further down than most windows show.
            if let overhang = model.unsupportedOverhang {
                VStack(alignment: .leading, spacing: 4) {
                    Label("\(overhang) overhangs with nothing to hold it up.", systemImage: "exclamationmark.triangle").font(.caption)
                        .spoken("Warning: \(model.unsupportedOverhang(in: model.spoken) ?? overhang) overhangs with nothing to hold it up.")
                    TreeSupportsButton(model: model)
                }
            }
        }
    }
}

private struct TreeSupportsButton: View {
    let model: WindowModel
    var body: some View {
        Button("Turn On Tree Supports") { model.actions.setSupports(.tree) }.disabled(model.state.parametersLocked)
    }
}

/// None, Tree or Normal.
struct SupportsPicker: View {
    let supports: Supports
    let choose: (Supports) -> Void

    var body: some View {
        Picker("Supports", selection: Binding { supports } set: { if $0 != supports { choose($0) } }) {
            Text("None").tag(Supports.off)
            Text("Tree").tag(Supports.tree)
            Text("Normal").tag(Supports.normal)
        }
        .help("Supports hold up overhangs while the part prints, and are broken off afterwards. They take more time and filament.")
    }
}

private struct ChecksSection: View {
    let model: WindowModel
    private var state: DesignState { model.state }
    /// The checks of the part on screen, which may be an earlier iteration's.
    private var checks: [Check] { state.previewing == nil ? state.checks : model.shownIteration?.metrics?.checks ?? [] }

    private var didNotBuild: Bool { state.previewing == nil ? state.buildError != nil : checks.isEmpty }

    private var summary: String? {
        if didNotBuild { return "Did not build" }
        let failed = checks.count { $0.status == .fail }, warned = checks.count { $0.status != .ok && $0.status != .fail }
        if failed > 0 { return "\(failed) failed" }
        if warned > 0 { return "\(warned) \(warned == 1 ? "warning" : "warnings")" }
        return checks.isEmpty ? nil : "All \(checks.count) passed"
    }

    /// A check that went stale is only waiting to be run again, so it opens nothing.
    private var problem: String? {
        if state.previewing == nil, let error = state.buildError { return error }
        let wrong = checks.filter { $0.status == .fail || $0.status == .warn }.map { "\($0.name) \($0.status)" }
        return wrong.isEmpty ? nil : wrong.joined(separator: ", ")
    }

    var body: some View {
        FoldingSection(model: model, id: "checks", title: "Checks", summary: summary, problem: problem, startsOpen: false) {
            if state.previewing != nil {
                if checks.isEmpty { Text("This iteration did not build.").font(.callout).foregroundStyle(.secondary) }
            } else if let error = state.buildError {
                let problem = BuildProblem(error)
                Problem(model.shown(problem.sentence), symbol: "xmark.octagon.fill").font(.callout).textSelection(.enabled)
                    .spoken("Problem: \(model.spoken(problem.sentence))")
                ProblemDetails(problem: problem, words: model.shown)
            } else if state.checks.isEmpty {
                Text("Checks run after every build.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(checks) { check in
                Label {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(model.title(of: check))
                        Text(model.shown(check.detail) + (check.status == .stale ? " (written for the earlier values)" : ""))
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                } icon: {
                    CheckSymbol(status: check.status)
                }
                // Combining the row's parts would leave the symbol out, and with it whether it passed.
                .spoken("\(model.title(of: check)): \(CheckSymbol(status: check.status).words). \(model.spoken(check.detail))"
                    + (check.status == .stale ? ", written for the earlier values" : ""))
                if check.name == ColourCost.check, model.coloursCostMuch { CheaperColorsButton(model: model) }
                if check.name == "overhangs", model.unsupportedOverhang != nil { TreeSupportsButton(model: model) }
            }
        }
    }
}

/// The mark for one check, or for the worst of an iteration's checks.
struct CheckSymbol: View {
    @Environment(\.look) private var look
    let status: CheckStatus?

    init(status: CheckStatus) { self.status = status }

    init(iteration: Iteration) {
        guard let checks = iteration.metrics?.checks else { status = nil; return }
        status = iteration.checksFailed ? .fail : checks.contains { $0.status != .ok } ? .warn : .ok
    }

    /// What the mark says, for whoever does not see it.
    var words: String {
        switch status {
        case .ok: "passed"
        case .warn, .stale: "passed with a warning"
        case .fail: "failed"
        case nil: "did not build"
        }
    }

    var body: some View {
        Group {
            switch status {
            case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(look.colours.passed)
            case .warn, .stale: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(look.colours.caution)
            case .fail, nil: Image(systemName: "xmark.octagon.fill").foregroundStyle(look.colours.failed)
            }
        }
        .accessibilityLabel(words)
    }
}
