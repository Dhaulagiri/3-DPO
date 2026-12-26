import Core
import Viewport

// An object that is cut into pieces, as one window shows it: whole with its cuts, or one bed of its
// pieces as they are printed. Each bed is a print of its own, with a button of its own.

extension WindowModel {
    /// The bed in the 3D view, from 1. `nil` for the whole object. It goes back to the whole object
    /// while the pieces are being made again.
    var shownBed: Int? { bedAsked.flatMap { bed in (state.shownSplit?.beds).flatMap { (1...max($0, 1)).contains(bed) ? bed : nil } } }

    /// What the 3D view draws of that bed.
    var bedOnScreen: (mesh: ViewportMesh, colours: [String?], others: [StandingMesh])? {
        shownBed.flatMap { state.shownSplit?.standing(onBed: $0) }
    }

    /// Shows one bed, or the whole object. The layers stay on from one bed to the next.
    func show(bed: Int?) {
        guard bed != shownBed || bedAsked != bed else { return }
        stopPlacing()
        let showedLayers = showsLayers
        bedAsked = bed
        layers.isOn = false
        if showedLayers, bed != nil, printFileToSend != nil { showLayers(true) }
        Task { viewport.fit() }
    }

    /// The cuts, drawn round the object.
    var cutMarks: [StandingMesh] {
        shownBed == nil ? (state.shownSplit?.bands ?? []).map { StandingMesh.mark($0, colour: "#D96A00") } : []
    }

    func print(ofBed bed: Int) -> PrintFile? {
        state.previewing == nil ? state.bedPrints.first { $0.bed == bed }?.file : nil
    }

    /// Opens Bambu Connect with one bed's print file, when the user asks for that bed.
    func sendToBambuConnect(bed: Int) {
        if let file = print(ofBed: bed) { send(file) }
    }

    /// There are several print files and none of them is on screen, so which to send is asked first.
    var asksWhichBed: Bool { state.previewing == nil && state.split != nil && printFileToSend == nil && !state.bedPrints.isEmpty }

    // MARK: in words

    /// "Bed 2 of 3".
    func title(ofBed bed: Int) -> String { state.splitLayout.map { $0.beds > 1 ? "Bed \(bed) of \($0.beds)" : "The bed" } ?? "Bed \(bed)" }

    /// "Send Bed 2 to Bambu Connect".
    func sendTitle(ofBed bed: Int) -> String {
        (state.splitLayout?.beds ?? 1) > 1 ? "Send Bed \(bed) to Bambu Connect" : Command.sendToBambuConnect.title
    }

    /// "Piece 1 (left), piece 2 (right) and 4 pegs".
    func contents(ofBed bed: Int) -> String {
        guard let layout = state.splitLayout else { return "" }
        let pegs = layout.pegCount(onBed: bed)
        let words = layout.pieces(onBed: bed).map { "piece \($0.number) (\($0.name))" } + (pegs == 0 ? [] : [pegs == 1 ? "1 peg" : "\(pegs) pegs"])
        let all = words.formatted(.list(type: .and))
        return all.prefix(1).uppercased() + all.dropFirst()
    }

    /// What a cut crosses, and the side its place is measured from: "Across the width", "left".
    func words(for side: SizeSide) -> (title: String, from: String) {
        ("Across the \(side.name.lowercased())", side == .z ? "bottom" : word(for: side == .x ? .minusX : .minusY))
    }

    private func word(for side: PartSide) -> String {
        switch side {
        case front: "front"
        case front.back: "back"
        case front.left: "left"
        default: "right"
        }
    }

    /// How far a cut is from that side, in millimetres, also when there are no pieces to say it.
    func distance(of cut: SplitCut) -> Double? { startOfCuts(along: cut.axis).map { cut.at - $0 } }

    private func startOfCuts(along side: SizeSide) -> Double? {
        state.splitLayout?.low[side.index] ?? state.mesh.map { Double($0.boundsMin[side.index]) }
    }

    /// Moves a cut to so far from the side it is measured from. Says whether that is another place.
    func moveCut(_ index: Int, to distance: Double) {
        guard state.canSplit, let cuts = state.split?.cuts, cuts.indices.contains(index), let start = startOfCuts(along: cuts[index].axis) else { return }
        let place = ((start + distance) * 10_000).rounded() / 10_000
        if abs(place - cuts[index].at) > 0.0005 { actions.changeSplit(.move(index, to: place)) }
    }
}
