import Core
import SwiftUI

/// The filaments in the user's printer, along the top of the part: a swatch for each AMS slot, which
/// colours the selected piece when it is pressed. Where the printer cannot be read it offers
/// Bambu's standard colours, and says why in one line.
struct FilamentStrip: View {
    @Environment(\.look) private var look
    let model: WindowModel

    var body: some View {
        let loaded = model.loadedFilaments
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                cells(loaded, named: true)
                cells(loaded, named: false)
            }
            ForEach(model.filamentNotes(loaded), id: \.self) { note in
                Text(note).font(look.type.detail).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .onPaper()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(loaded.isFromPrinter ? "Filaments in the printer" : "Bambu’s standard colors")
    }

    private func cells(_ loaded: LoadedFilaments, named: Bool) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(loaded.filaments.enumerated()), id: \.offset) { index, filament in
                if index > 0 { TitleBlock.rule(look) }
                FilamentCell(model: model, filament: filament, isNamed: named)
            }
        }
        .fixedSize()
        .onPaper()
    }
}

private struct FilamentCell: View {
    @Environment(\.look) private var look
    let model: WindowModel
    let filament: LoadedFilament
    let isNamed: Bool

    var body: some View {
        let target = model.colourTarget
        let isChosen = target.map { $0.colour?.uppercased() == filament.colour?.uppercased() } ?? false
        Button { model.give(filament) } label: {
            HStack(spacing: 6) {
                if filament.isEmpty {
                    Circle().strokeBorder(look.colours.captionBorder, style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                        .frame(width: 18, height: 18)
                } else {
                    Swatch(hex: filament.colour, size: 18)
                        .overlay { if isChosen { Circle().strokeBorder(look.colours.own, lineWidth: 2).padding(-3) } }
                }
                if isNamed { Text(filament.label).font(look.type.detail).lineLimit(1) }
            }
            .padding(.horizontal, 8).frame(minHeight: 32)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(filament.isEmpty || target == nil)
        .help(help(target))
        .accessibilityLabel(words)
        .accessibilityValue(isChosen ? "Chosen" : "")
        .accessibilityHint(target.map { "Prints \($0.name) in this color" } ?? "")
    }

    /// "PLA · slot 3, blue", "Empty · slot 2", or a standard colour's name.
    private var words: String {
        filament.isEmpty || filament.place == .standard ? filament.label : "\(filament.label), \(ColorName.of(filament.colour).lowercased())"
    }

    private func help(_ target: ColourTarget?) -> String {
        if filament.isEmpty { return "Nothing is loaded in this slot" }
        guard let target else { return model.noColourTargetReason }
        return "Print \(target.name) in \(words)"
    }
}

/// What a swatch colours when it is pressed.
struct ColourTarget: Equatable {
    var piece: Piece
    var name: String { piece.name }
    var colour: String? { piece.colour }
}

extension WindowModel {
    /// The filaments in the printer, or Bambu's standard colours.
    var loadedFilaments: LoadedFilaments { setup.bambu?.filaments ?? .standard(BambuAccountModel.signedOutReason) }

    /// The piece the selected face is on, unless the part on screen is an earlier one or the
    /// design is busy.
    var colourTarget: ColourTarget? {
        guard state.previewing == nil, !state.parametersLocked, let selection = state.selection, let piece = piece(of: selection) else { return nil }
        return ColourTarget(piece: piece)
    }

    /// Why pressing a swatch would do nothing now.
    var noColourTargetReason: String {
        if state.previewing != nil { return "Go back to the current iteration to change its colors" }
        if state.parametersLocked { return "The colors can be changed when the agent has finished" }
        if pieces.count < 2 { return "This part is one piece in one filament. Ask for pieces in other colors to color them" }
        return "Click a piece of the part first, then a color"
    }

    /// Prints the selected piece in this filament's colour, and in a filament of its material where
    /// the design's usual one is not.
    func give(_ filament: LoadedFilament) {
        guard let target = colourTarget, let colour = filament.colour, !filament.isEmpty else { return }
        let piece = target.piece
        let preset = preset(for: filament) ?? piece.filament
        guard colour != piece.colour || preset != piece.filament else { return }
        choose(piece, BodyChoice(colour: colour == piece.designColour ? nil : colour, filament: preset))
        say("\(piece.name) is \(ColorName.of(colour).lowercased()) now")
    }

    /// A preset of the filament's material, where the design's usual filament is of another: "Generic
    /// PETG" for a spool of PETG in a design for PLA. `nil` keeps the usual one.
    func preset(for filament: LoadedFilament) -> String? {
        guard let material = filament.material, let printer = state.printer, !printer.filament.localizedCaseInsensitiveContains(material) else { return nil }
        let names = setup.filaments(for: printer)
        return names.first { $0 == "Bambu \(material) Basic" } ?? names.first { $0 == "Generic \(material)" } ?? names.first { $0.hasPrefix("Generic \(material)") }
    }

    /// The line under the strip: why it shows standard colours, and which pieces are in a colour the
    /// printer does not have loaded.
    func filamentNotes(_ loaded: LoadedFilaments) -> [String] {
        guard loaded.isFromPrinter else {
            if case .standard(let reason) = loaded.source { return [reason] }
            return []
        }
        guard state.previewing == nil else { return [] }
        let missing = pieces.filter { $0.colour != nil && !loaded.isLoaded($0.colour) }
        guard !missing.isEmpty else { return [] }
        let names = missing.map { "\($0.name) (\($0.colourName.lowercased()))" }.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
        return ["\(names) \(missing.count == 1 ? "is in a color" : "are in colors") not loaded in your printer. Load \(missing.count == 1 ? "it" : "them") before you print."]
    }
}
