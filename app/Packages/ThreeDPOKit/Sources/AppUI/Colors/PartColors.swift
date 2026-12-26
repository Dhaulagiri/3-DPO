import Core
import Foundation

/// The bodies of one name in a design in several colours, as its row in the Design tab has them.
struct Piece: Identifiable, Hashable {
    /// Its name in the code, by which its colour is chosen.
    var label: String
    /// What it is printed in: what the user chose, or else the design's.
    var colour: String?
    /// The colour the code gives it.
    var designColour: String?
    /// The filament the user chose for it, or `nil` for the design's usual one.
    var filament: String?

    var id: String { label }
    var name: String { Self.name(label) }
    var colourName: String { ColorName.of(colour) }

    /// "Left eye" for "left_eye".
    static func name(_ label: String) -> String {
        let words = label.replacing("_", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }
}

/// What the colours of a part cost: the slice's own figures, or the estimate before there is one.
struct ColorCostFigures: Equatable {
    var changes: Int
    var minutes: Double?
    var grams: Double
    var isEstimate: Bool

    var changesText: String { isEstimate ? "About \(changes)" : "\(changes)" }
    var timeText: String? {
        minutes.map { isEstimate ? "About \($0 >= 60 ? "\(Words.plain($0 / 60)) h" : Self.time($0))" : Self.time($0) }
    }
    var gramsText: String { isEstimate ? "About \(Self.grams(grams))" : String(format: "%.1f g", grams) }

    static func time(_ minutes: Double) -> String {
        let whole = Int(minutes.rounded())
        return whole >= 60 ? "\(whole / 60) h \(whole % 60) min" : "\(whole) min"
    }

    /// An estimate has no use for tenths of a gram, unless there is little else.
    static func grams(_ grams: Double) -> String { grams >= 10 ? "\(Int(grams.rounded())) g" : "\(Words.plain(grams)) g" }

    private enum Words {
        static func plain(_ number: Double) -> String { number.formatted(.number.precision(.fractionLength(0...1)).grouping(.never).locale(Locale(identifier: "en_US"))) }
    }
}

extension SliceSummary {
    /// Said when more filament is purged than ends up in the part: "68 g of the 87 g is purged at
    /// color changes."
    var purgeSentence: String? {
        guard let wasted = wastedGrams, wasted > grams / 2 else { return nil }
        // To the gram, unless that would make the two the same.
        let isRound = wasted >= 10 && Int(wasted.rounded()) < Int(grams.rounded())
        func text(_ grams: Double) -> String { isRound ? "\(Int(grams.rounded())) g" : String(format: "%.1f g", grams) }
        return "\(text(wasted)) of the \(text(grams)) is purged at color changes."
    }

    /// "3 colors · 6 color changes · 3.9 g purged", or `nil` for a print in one filament.
    var colourFigures: String? {
        guard filaments.count > 1, let changes = filamentChanges, let wasted = wastedGrams else { return nil }
        return "\(filaments.count) colors · \(changes) color \(changes == 1 ? "change" : "changes") · \(String(format: "%.1f g", wasted)) purged"
    }
}

extension WindowModel {
    /// One for each name among the bodies of the part on screen; none for a part in one filament.
    /// Those of an earlier iteration are as it was made.
    var pieces: [Piece] {
        var found: [Piece] = []
        func add(_ label: String, _ colour: String?, design: String?, _ filament: String?) {
            guard !found.contains(where: { $0.label == label }) else { return }
            found.append(Piece(label: label, colour: colour, designColour: design, filament: filament))
        }
        if state.previewing != nil {
            for body in state.mesh?.bodies ?? [] { add(body.label, body.colour, design: nil, nil) }
        } else {
            for body in state.bodies {
                // The control moves at once, and the part is built again after it.
                let choice = state.printer.map { $0.bodies[body.label] ?? BodyChoice() }
                add(body.label, choice.map { $0.colour ?? body.designColour } ?? body.colour, design: body.designColour, choice?.filament)
            }
        }
        return found
    }

    /// What each body on screen is drawn in, where that is not what its mesh was built with. `nil`
    /// leaves it to the mesh. A part in one piece is drawn in the colour chosen for it, if any.
    var bodyColours: [String?]? {
        if state.previewing == nil, state.mesh?.bodies.isEmpty == true, state.bodies.isEmpty, let colour = wholePartColour { return [colour] }
        guard state.previewing == nil, let bodies = state.mesh?.bodies, !bodies.isEmpty, !state.bodies.isEmpty else { return nil }
        let colours = Dictionary(pieces.map { ($0.label, $0.colour) }, uniquingKeysWith: { first, _ in first })
        return bodies.enumerated().map { index, body in
            // Two bodies can share a name and have colours of their own.
            guard state.printer?.bodies[body.label]?.colour == nil, state.bodies.count == bodies.count else { return colours[body.label] ?? body.colour }
            return state.bodies[index].designColour
        }
    }

    /// What a part in one piece is printed in, if that is one colour and not left to the filament:
    /// the colour chosen for it, or for a project printed with its designer's settings in one of
    /// its filaments, that filament's.
    var wholePartColour: String? {
        guard state.supportsAreTheDesigners else { return state.printer?.colour }
        return state.projectSlots.count == 1 ? state.projectSlots[0].colour : nil
    }

    /// Chooses what a piece is printed in. What is the design's own is left to the design.
    func set(_ piece: Piece, colour: String?) {
        guard colour != piece.colour || colour == nil else { return }
        choose(piece, BodyChoice(colour: colour == piece.designColour ? nil : colour, filament: piece.filament))
    }

    func set(_ piece: Piece, filament: String?) {
        choose(piece, BodyChoice(colour: state.printer?.bodies[piece.label]?.colour, filament: filament))
    }

    func choose(_ piece: Piece, _ choice: BodyChoice) {
        guard !state.parametersLocked, choice != state.printer?.bodies[piece.label] ?? BodyChoice() else { return }
        actions.setBody(piece.label, to: choice)
    }

    // MARK: the filaments of a project

    /// Chooses the colour of a filament of a project printed with its designer's settings. The
    /// designer's own colour is left to the designer.
    func set(_ slot: ProjectSlot, colour: String?) {
        guard colour != slot.colour || colour == nil else { return }
        choose(slot, BodyChoice(colour: colour == slot.designColour ? nil : colour, filament: slot.choice.filament))
    }

    func set(_ slot: ProjectSlot, filament: String?) {
        choose(slot, BodyChoice(colour: slot.choice.colour, filament: filament))
    }

    func choose(_ slot: ProjectSlot, _ choice: BodyChoice) {
        guard !state.parametersLocked, choice != slot.choice else { return }
        actions.setProjectSlot(slot.slot, to: choice)
    }

    // MARK: what the colours cost

    /// `nil` for a part in one filament, and for an earlier iteration that was not sliced.
    var colourCost: ColorCostFigures? {
        let slice = state.previewing != nil ? shownIteration?.metrics?.slice : state.sliceIsCurrent ? state.sliceSummary : nil
        if let slice {
            guard slice.filaments.count > 1, let changes = slice.filamentChanges, let wasted = slice.wastedGrams else { return nil }
            return ColorCostFigures(changes: changes, minutes: slice.changeSeconds.map { $0 / 60 }, grams: wasted, isEstimate: false)
        }
        guard state.previewing == nil, let cost = state.colourCost, cost.changes > 0 else { return nil }
        return ColorCostFigures(changes: cost.changes, minutes: cost.minutes, grams: cost.grams, isEstimate: true)
    }

    /// What a piece has to do with the changes of filament, in a few words.
    func share(of piece: Piece) -> String? {
        guard state.previewing == nil, let cost = state.colourCost, cost.changes > 0, let found = cost.bodies.first(where: { $0.label == piece.label }) else { return nil }
        let main = pieces.first { $0.label == cost.main }
        if piece.label == cost.main { return "The main color" }
        if let main, main.colour == piece.colour, main.filament == piece.filament { return "The same as \(main.name)" }
        if found.changes == cost.changes { return cost.changes == 1 ? "The one change" : "All \(cost.changes) changes" }
        if found.changes > 0 { return "About \(found.changes) of the \(cost.changes) changes" }
        return "No changes of its own: another piece in this color is in the same layers"
    }

    /// The pieces that only cost less together: "Horns, Spots and Eyes share layers. Together they take
    /// about 124 of the changes."
    var sharedCost: String? {
        guard state.previewing == nil, let shared = state.colourCost?.shared else { return nil }
        let names = shared.labels.map(Piece.name).formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
        return "\(names) share a color and layers. Together they take about \(shared.changes) of the changes."
    }

    /// Whether the toolkit's check found the colours to take many changes, and there is a part here to
    /// do something about.
    var coloursCostMuch: Bool {
        state.previewing == nil && state.buildError == nil && state.checks.contains { $0.name == ColourCost.check && $0.status == .warn }
    }

    /// Puts a request for a cheaper layout in the prompt, with what each piece costs, for the user to send.
    func askForCheaperColors() {
        guard let cost = state.colourCost else { return }
        startPrompt(with: Self.cheaperColorsRequest(cost))
    }

    static func cheaperColorsRequest(_ cost: ColourCost) -> String {
        var lines = [
            "Lay the colors out so that this takes fewer color changes, and keep it looking as much like this as you can.",
            "The estimate is \(cost.changes) changes: \(ColorCostFigures.time(cost.minutes)) more to print and \(ColorCostFigures.grams(cost.grams)) of filament purged.",
        ]
        let costly = cost.bodies.filter { $0.label != cost.main && $0.changes > 0 }.sorted { $0.changes > $1.changes }
        lines += costly.map { "- “\($0.label)” takes about \($0.changes) of them, in \($0.layers) layers." }
        if let shared = cost.shared {
            lines.append("- \(shared.labels.map { "“\($0)”" }.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))) share layers and take about \(shared.changes) together.")
        }
        return lines.joined(separator: "\n")
    }
}

extension ProjectSlot {
    /// "Filament 2", as the designer's slicer counts them.
    var name: String { "Filament \(slot)" }
    /// The designer's filament without the printer it was set up for: "Bambu PLA Basic".
    var designersFilament: String { filament.components(separatedBy: " @").first ?? filament }
    /// The same, for the controls and the words a piece has.
    var asPiece: Piece { Piece(label: name, colour: colour, designColour: designColour, filament: choice.filament) }
}
