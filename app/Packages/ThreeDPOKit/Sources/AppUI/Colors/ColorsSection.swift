import Core
import SwiftUI

/// What each piece of a part in several colours is printed in, and what the colours cost. A part in
/// one colour has no such section. An imported project printed with its designer's settings has
/// one with each of its filaments, in one or several.
struct ColorsSection: View {
    let model: WindowModel

    var body: some View {
        let pieces = model.pieces, slots = model.state.projectSlots
        if model.state.supportsAreTheDesigners, model.state.previewing == nil, !slots.isEmpty {
            FoldingSection(model: model, id: "colors", title: "Colors", summary: slots.count == 1 ? "1 filament" : "\(slots.count) filaments") {
                Text("The filaments the designer chose. Changing one keeps the designer’s painted areas, supports and settings.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let cost = model.colourCost { ColorCostRows(model: model, cost: cost) }
                ForEach(slots) { SlotRow(model: model, slot: $0) }
            }
            .onAppear { model.setup.readCatalogue() }
        } else if pieces.count > 1 {
            FoldingSection(model: model, id: "colors", title: "Colors", summary: "\(pieces.count) pieces") {
                if let cost = model.colourCost { ColorCostRows(model: model, cost: cost) }
                ForEach(pieces) { PieceRow(model: model, piece: $0) }
            }
            .onAppear { model.setup.readCatalogue() }
        }
    }
}

/// The changes of filament, and the time and the filament they take.
private struct ColorCostRows: View {
    let model: WindowModel
    let cost: ColorCostFigures

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            FigureCells(figures: [("Color changes", cost.changesText), cost.timeText.map { ("Added time", $0) }, ("Purged", cost.gramsText)].compactMap(\.self))
            Text(cost.isEstimate
                ? "An estimate from the part’s layers. Slicing gives the real figures."
                : "From the slice. The nozzle is purged each time the color changes.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let shared = model.sharedCost {
                Text(shared).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        if model.coloursCostMuch { CheaperColorsButton(model: model) }
    }
}

/// An offer, beside what the colours cost and beside the check that found it much.
struct CheaperColorsButton: View {
    let model: WindowModel
    var body: some View {
        Button("Ask for a Cheaper Color Layout") { model.askForCheaperColors() }
            .disabled(model.state.isTurnRunning)
            .help("Puts a request in the prompt, for you to send")
    }
}

private struct PieceRow: View {
    let model: WindowModel
    let piece: Piece
    private var isEarlier: Bool { model.state.previewing != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Swatch(hex: piece.colour)
                Text(piece.name).accessibilityLabel(isEarlier ? "\(piece.name): \(piece.colourName)" : piece.name)
                Spacer(minLength: 8)
                if isEarlier { Text(piece.colourName).foregroundStyle(.secondary).accessibilityHidden(true) }
            }
            if !isEarlier { ColorMenu(piece: piece) { model.set(piece, colour: $0) } }
            if !isEarlier, let printer = model.state.printer {
                FilamentMenu(piece: piece, usual: printer.filament, filaments: model.setup.filaments(for: printer)) { model.set(piece, filament: $0) }
            }
            if let share = model.share(of: piece) {
                Text(share).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 22)
                    .accessibilityLabel("\(piece.name): \(share)")
            }
        }
        .padding(.vertical, 1)
        .disabled(model.state.parametersLocked && !isEarlier)
    }
}

/// A filament of a project printed with its designer's settings, in the colour and the filament the
/// user chose for it, or the designer's.
private struct SlotRow: View {
    let model: WindowModel
    let slot: ProjectSlot

    var body: some View {
        let piece = slot.asPiece
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Swatch(hex: slot.colour)
                Text(piece.name)
                Spacer(minLength: 8)
            }
            ColorMenu(piece: piece) { model.set(slot, colour: $0) }
            if let printer = model.state.printer {
                FilamentMenu(piece: piece, usual: slot.designersFilament, usualWords: "as designed", filaments: model.setup.filaments(for: printer)) {
                    model.set(slot, filament: $0)
                }
            }
        }
        .padding(.vertical, 1)
        .disabled(model.state.parametersLocked)
    }
}

/// The colours filament comes in, by name, and a well for any other.
private struct ColorMenu: View {
    let piece: Piece
    let choose: (String?) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text("Color").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
            Spacer(minLength: 8)
            Picker("Color of \(piece.name)", selection: Binding { piece.colour ?? "" } set: { if $0 != piece.colour { choose($0) } }) {
                if let design = piece.designColour { item(design, "\(ColorName.of(design)), as designed") }
                ForEach(ColorName.usual.filter { $0.hex != piece.designColour }, id: \.hex) { item($0.hex, $0.name) }
                if let colour = piece.colour, colour != piece.designColour, !ColorName.usual.contains(where: { $0.hex == colour }) {
                    item(colour, "\(ColorName.of(colour)), \(colour)")
                }
                if piece.colour == nil { Text("No color").tag("") }
            }
            .labelsHidden().controlSize(.small).fixedSize()
            ColorPicker("Other color for \(piece.name)", selection: Binding { Color(hex: piece.colour) ?? .white } set: { choose($0.hex) }, supportsOpacity: false)
                .labelsHidden()
                .accessibilityLabel("Other color for \(piece.name)")
                .accessibilityValue(piece.colourName)
                .help("Choose any other color")
        }
        .padding(.leading, 22)
    }

    private func item(_ hex: String, _ name: String) -> some View {
        Label { Text(name) } icon: { Swatch.picture(hex) }.tag(hex)
    }
}

/// Which filament a piece is printed in. Most are in the design's usual one.
private struct FilamentMenu: View {
    let piece: Piece
    let usual: String
    var usualWords = "the usual one"
    let filaments: [String]
    let choose: (String?) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text("Filament").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
            Spacer(minLength: 8)
            Picker("Filament of \(piece.name)", selection: Binding { piece.filament ?? "" } set: { choose($0.isEmpty ? nil : $0) }) {
                Text("\(usual), \(usualWords)").tag("")
                ForEach(names, id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden().controlSize(.small)
            .frame(maxWidth: 210, alignment: .trailing)
        }
        .padding(.leading, 22)
    }

    /// With the one chosen, which the list may lack: Bambu Studio's presets are read later, or are for
    /// another printer.
    private var names: [String] {
        let others = filaments.filter { $0 != usual }
        return piece.filament.map { others.contains($0) ? others : [$0] + others } ?? others
    }
}

/// Figures that are read together, side by side.
struct FigureCells: View {
    @Environment(\.look) private var look
    let figures: [(name: String, value: String)]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(figures.indices, id: \.self) { index in
                if index > 0 { Rectangle().fill(look.colours.cardBorder).frame(width: 1).padding(.horizontal, 10) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(figures[index].name).font(look.type.detail).foregroundStyle(.secondary)
                    Text(figures[index].value).font(look.type.figure).monospacedDigit().textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(figures[index].name): \(figures[index].value)")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
