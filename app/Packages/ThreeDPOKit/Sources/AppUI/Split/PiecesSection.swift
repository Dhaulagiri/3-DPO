import Core
import SwiftUI

/// Where the object is cut into pieces, and what comes of it. It is there while the object is split,
/// and when it is too big to be printed in one piece.
struct PiecesSection: View {
    let model: WindowModel
    private var state: DesignState { model.state }

    private var isShown: Bool { state.previewing == nil && state.hasPart && (state.split != nil || state.isOnlyTooBig || state.splitProblem != nil || state.isSplitting) }

    private var summary: String? {
        guard let layout = state.splitLayout else { return nil }
        return "\(layout.pieces.count) pieces" + (layout.beds > 1 ? " on \(layout.beds) beds" : "")
    }

    private var problem: String? { state.splitProblem ?? (state.isOnlyTooBig ? "too big" : nil) }

    var body: some View {
        if isShown {
            FoldingSection(model: model, id: "pieces", title: "Pieces", summary: summary, problem: problem) {
                if state.split == nil { offer } else { SplitRows(model: model) }
            }
        }
    }

    @ViewBuilder private var offer: some View {
        Text(state.isOnlyTooBig
            ? "This object is too big to print in one piece. 3-DPO can cut it into pieces that each fit the printer, with loose pegs that line them up when you put them together."
            : "3-DPO can cut the object into pieces that print separately, with loose pegs that line them up when you put them together.")
            .font(.callout).fixedSize(horizontal: false, vertical: true)
        if let problem = state.splitProblem { Warning(model.shown(problem), spoken: model.spoken(problem)) }
        if state.isSplitting {
            ProgressView("Choosing where to cut…").controlSize(.small)
        } else {
            Button(Command.splitIntoPieces.title) { model.perform(.splitIntoPieces) }.disabled(!model.isEnabled(.splitIntoPieces))
        }
    }
}

private struct SplitRows: View {
    let model: WindowModel
    private var state: DesignState { model.state }

    var body: some View {
        if let problem = state.splitProblem {
            Warning(model.shown(problem), spoken: model.spoken(problem))
            Text("Nothing is cut anywhere else until you say so. Move the cuts, or choose new ones.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        ForEach(Array((state.split?.cuts ?? []).enumerated()), id: \.offset) { CutRow(model: model, index: $0.offset, cut: $0.element) }
        HStack {
            Menu("Add a Cut") {
                ForEach(SizeSide.allCases, id: \.self) { side in
                    Button(model.words(for: side).title) { model.actions.changeSplit(.add(side)) }.disabled(state.splitLayout?.placeForCut(along: side) == nil)
                }
            }
            .fixedSize()
            .help("Cuts the longest piece in two. Then move the cut where you want it.")
            Button("Choose New Cuts") { model.actions.changeSplit(.chooseCuts) }
                .help("Has 3-DPO choose the fewest cuts that make every piece fit the printer")
        }
        .disabled(!state.canSplit)
        Picker("Peg fit", selection: Binding { state.split?.pegs ?? .normal } set: { if $0 != state.split?.pegs { model.actions.changeSplit(.pegs($0)) } }) {
            Text("Tight").tag(PegFit.tight)
            Text("Normal").tag(PegFit.normal)
            Text("Loose").tag(PegFit.loose)
        }
        .help("How easily the pegs go into their holes. If they are hard to push in, choose Loose and print again.")
        .disabled(!state.canSplit)
        if let layout = state.splitLayout {
            ForEach(layout.pieces) { PieceRow(model: model, piece: $0, beds: layout.beds) }
            pegs(layout)
            ForEach(layout.notes, id: \.self) { note in
                Text(model.shown(note)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).spoken(model.spoken(note))
            }
        } else if state.isSplitting {
            ProgressView("Cutting into pieces…").controlSize(.small)
        }
        Button("Print in One Piece") { model.actions.changeSplit(.stop) }
            .disabled(!state.canSplit)
            .help("Takes the cuts away. The design itself was never cut.")
    }

    @ViewBuilder private func pegs(_ layout: SplitLayout) -> some View {
        let count = layout.pegs.map(\.places.count).reduce(0, +)
        LabeledContent("Pegs", value: count == 0 ? "None" : "\(count)")
        if count > 0 {
            Text("They print beside the pieces, and go into holes on both sides of each cut with \(state.units.lengthText(millimetres: layout.clearance)) to spare all round.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .spoken("They print beside the pieces, and go into holes on both sides of each cut with \(state.units.spokenLengthText(millimetres: layout.clearance)) to spare all round.")
        }
    }
}

/// One cut: what it crosses, how far it is from the left, the front or the bottom, and the way to take it away.
private struct CutRow: View {
    let model: WindowModel
    let index: Int
    let cut: SplitCut
    private var state: DesignState { model.state }
    private var words: (title: String, from: String) { model.words(for: cut.axis) }
    private var name: String { "Cut \(index + 1), distance from the \(words.from)" }

    var body: some View {
        LabeledContent {
            HStack(spacing: 4) {
                WordField(label: name, value: value, width: 64, commit: move)
                Text(state.units.lengthSymbol).font(.caption).foregroundStyle(.secondary).frame(width: 20, alignment: .leading).accessibilityHidden(true)
                Button { model.actions.changeSplit(.remove(index)) } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
                    // The last one goes with Print in One Piece.
                    .disabled((state.split?.cuts.count ?? 0) < 2)
                    .help("Takes this cut away")
                    .accessibilityLabel("Remove Cut \(index + 1)")
            }
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text("Cut \(index + 1)")
                Text("\(words.title), from the \(words.from)").font(.caption).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
        .disabled(!state.canSplit)
    }

    private var value: String { model.distance(of: cut).map { state.units.editableNumber(millimetres: $0) } ?? "" }

    private func move(_ text: String) -> String? {
        guard let shown = model.distance(of: cut), let typed = LengthField.millimetres(typed: text, in: state.units, shown: shown) else { return nil }
        model.moveCut(index, to: typed)
        // What the design has now, whether or not the cut could go there.
        return state.split.flatMap { $0.cuts.indices.contains(index) ? model.distance(of: $0.cuts[index]) : nil }.map { state.units.editableNumber(millimetres: $0) }
    }
}

private struct PieceRow: View {
    let model: WindowModel
    let piece: SplitLayout.Piece
    let beds: Int
    private var units: DisplayUnits { model.state.units }
    private var wrong: [Check] { piece.checks.filter { $0.status == .fail || $0.status == .warn } }

    var body: some View {
        LabeledContent {
            VStack(alignment: .trailing, spacing: 1) {
                Text(units.sizeText(millimetres: piece.size)).monospacedDigit().spoken(units.spokenSizeText(millimetres: piece.size))
                if beds > 1 { Text("Bed \(piece.bed)").font(.caption).foregroundStyle(.secondary) }
            }
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text("Piece \(piece.number)")
                Text(piece.name + (piece.turned ? ", printed on its cut side" : "")).font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        ForEach(wrong) { check in
            Warning("Piece \(piece.number): \(model.shown(check.detail))", spoken: "Piece \(piece.number): \(model.spoken(check.detail))")
        }
    }
}

/// The beds a split object is printed on, each with its own time, filament and button.
struct BedRows: View {
    let model: WindowModel
    private var state: DesignState { model.state }

    var body: some View {
        if let layout = state.splitLayout, layout.problem == nil {
            if layout.beds > 1 {
                Text("These are \(layout.beds) separate prints. Send one, and send the next when it is done and the bed is clear.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(1...max(layout.beds, 1), id: \.self) { BedRow(model: model, bed: $0) }
            if !state.bedPrints.isEmpty {
                if model.setup.canHandOff {
                    Text(HandoffWords.expectation(model.setup)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    ConnectMissing(setup: model.setup)
                }
            }
        }
        if state.split != nil {
            Text("Copies and other designs on the same bed are not available while the object is in pieces." + (state.copies > 1 || !state.added.isEmpty ? " What you chose is kept for when it is printed in one piece again." : "")
                + (state.source == nil ? "" : " It is sliced with 3-DPO’s own settings, not the designer’s."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct BedRow: View {
    @Environment(\.look) private var look
    let model: WindowModel
    let bed: Int
    private var file: PrintFile? { model.print(ofBed: bed) }
    private var outcome: AppSetup.Outcome? { model.handOff.flatMap { $0.file == file ? $0.outcome : nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(model.title(ofBed: bed)).fontWeight(.medium).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Text(file.map { "\($0.summary.timeText) · \($0.summary.gramsText)" } ?? "Not sliced yet").monospacedDigit().foregroundStyle(file == nil ? .secondary : .primary)
            }
            Text(model.contents(ofBed: bed)).font(.caption).foregroundStyle(.secondary)
            HStack {
                if file != nil, model.setup.canHandOff {
                    Button(model.sendTitle(ofBed: bed)) { model.sendToBambuConnect(bed: bed) }
                        .buttonStyle(.borderedProminent).tint(look.colours.ownFill)
                        .accessibilityHint(HandoffWords.expectation(model.setup))
                }
                Button("Show") { model.show(bed: bed) }.disabled(model.shownBed == bed)
                    .help("Shows how the pieces stand on this bed").accessibilityLabel("Show \(model.title(ofBed: bed))")
            }
            if let file, let outcome { OutcomeLine(outcome: outcome, name: file.name) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Whole object or one of its beds, over the part while it is split.
struct BedSwitch: View {
    @Environment(\.look) private var look
    let model: WindowModel
    let beds: Int
    /// More cells than this are a menu.
    static let mostCells = 5

    var body: some View {
        HStack(spacing: 0) {
            if beds <= Self.mostCells {
                cell("Whole", bed: nil)
                ForEach(1...max(beds, 1), id: \.self) { bed in
                    TitleBlock.rule(look)
                    cell(beds == 1 ? "On Bed" : "Bed \(bed)", bed: bed)
                }
            } else {
                Picker("Shown", selection: Binding { model.shownBed } set: { model.show(bed: $0) }) {
                    Text("Whole Object").tag(Int?.none)
                    ForEach(1...beds, id: \.self) { Text("Bed \($0) of \(beds)").tag(Int?.some($0)) }
                }
                .labelsHidden().fixedSize().padding(4)
            }
        }
        .fixedSize()
        .onPaper()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Whole object or one bed")
    }

    private func cell(_ title: String, bed: Int?) -> some View {
        let isChosen = model.shownBed == bed
        return Button { model.show(bed: bed) } label: { Text(title).fontWeight(isChosen ? .semibold : .regular) }
            .buttonStyle(PaperButton(isChosen: isChosen, width: 64))
            .help(bed == nil ? "Show the whole object and where it is cut" : "Show how the pieces stand on the bed")
            .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

/// Fits what is shown to the view when that is another bed, or the whole object again.
struct FollowsBeds: ViewModifier {
    let model: WindowModel

    func body(content: Content) -> some View {
        content
            .onChange(of: model.shownBed) { model.copiesChanged() }
            // Split again, it is the whole object that is shown first.
            .onChange(of: model.state.split == nil) { if model.state.split == nil { model.bedAsked = nil } }
    }
}

/// Something wrong, in the size of a note.
private struct Warning: View {
    let text: String
    let spoken: String

    init(_ text: String, spoken: String) {
        self.text = text
        self.spoken = spoken
    }

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle").font(.caption).fixedSize(horizontal: false, vertical: true).spoken("Warning: \(spoken)")
    }
}
