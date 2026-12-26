import Core
import SwiftUI
import Viewport

/// The part, drawn under the toolbar, the sidebar and the inspector, with what floats over it:
/// the empty state, the banner for an older iteration and the capsule for a selected face.
struct PartArea: View {
    @Environment(\.look) private var look
    @Bindable var model: WindowModel
    /// The width between the panes, and what the row at the bottom takes of the height.
    @State private var width: CGFloat = 0
    @State private var footerHeight: CGFloat = 0
    @State private var stripHeight: CGFloat = 0
    @State private var switchHeight: CGFloat = 0
    private var state: DesignState { model.state }

    var body: some View {
        GeometryReader { geometry in
            let bed = model.bedOnScreen
            ViewportView(
                mesh: bed?.mesh ?? state.mesh,
                shownWhole: state.meshShownWhole,
                copies: state.shownCopies,
                others: bed?.others ?? state.shownOthers + model.cutMarks,
                // Nil for a plain mesh, whose one face is the whole body.
                highlight: model.showsLayers || bed != nil ? nil : state.selection?.face,
                bodyColours: bed?.colours ?? model.bodyColours,
                hasSelection: state.selection != nil && !model.showsLayers && bed == nil,
                style: look.viewport,
                gridSpacing: state.units.gridSpacing,
                obscured: margins(geometry.safeAreaInsets),
                controller: model.viewport,
                layers: model.viewportLayers,
                summary: summary,
                marks: bed != nil ? [] : (state.size ?? []).map { state.units.lengthText(millimetres: $0) },
                pins: model.viewportPins,
                clipboard: model.clipboard,
                faceName: name,
                onPick: { model.pick($0) },
                menu: { GeometryMenu(model: model, pick: $0) })
                .ignoresSafeArea()
        }
        .modifier(FollowsBeds(model: model))
        .onChange(of: [state.size ?? [], [Double(state.pendingValues.count)]], initial: true) { model.partChanged() }
        .onChange(of: state.placement?.offsets.count) { model.copiesChanged() }
        .onChange(of: state.addedPlacement?.map(\.offsets.count)) { model.copiesChanged() }
        .onChange(of: model.print) { if model.print != nil { model.say(model.spokenLayer) } }
        .overlay { if !state.hasPart { NoPart(model: model).allowsHitTesting(state.buildError != nil || model.offersStarters) } }
        .overlay(alignment: .top) {
            VStack(spacing: 8) {
                if showsStrip {
                    FilamentStrip(model: model)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { stripHeight = $0 }
                }
                if let layout = state.shownSplit {
                    BedSwitch(model: model, beds: layout.beds)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { switchHeight = $0 }
                }
                if let id = state.previewing { PreviewBanner(model: model, iteration: id) }
                if let request = model.earlierRequest { EarlierPinsCard(model: model, request: request) }
                if let placing = model.pins.placing { PlacingBanner(model: model, placing: placing) }
            }
            .padding(12)
        }
        .overlay(alignment: .bottom) {
            PartFooter(model: model, width: width)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { footerHeight = $0 }
                .padding(look.space.floating)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .dropDestination(for: URL.self) { files, _ in model.drop(files) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Part")
    }

    /// The filaments colour the part, and the layers show what it was sliced in.
    private var showsStrip: Bool { state.hasPart && state.previewing == nil && !model.showsLayers }

    /// What the part is kept clear of when it is fitted to the view: the panes, what stands along
    /// the bottom, and room for the sizes beside the part.
    private func margins(_ panes: EdgeInsets) -> EdgeInsets {
        let marks = look.space.marks
        let strip = (showsStrip ? stripHeight + 8 : 0) + (state.shownSplit == nil ? 0 : switchHeight + 8)
        return EdgeInsets(top: panes.top + 8 + strip + (model.earlierRequest == nil ? 0 : EarlierPinsCard.height), leading: panes.leading + marks,
                          bottom: panes.bottom + look.space.floating + footerHeight + marks, trailing: panes.trailing + look.space.markWords)
    }

    /// What the picture shows, for someone who cannot see it.
    private var summary: String {
        guard state.hasPart else { return "No part yet" }
        if model.print != nil { return "The sliced print\(model.shownBed.map { " of \(model.title(ofBed: $0).lowercased())" } ?? ""). \(model.spokenLayer)" }
        if let bed = model.shownBed { return "\(model.title(ofBed: bed)): \(model.contents(ofBed: bed).lowercased())" }
        let faces = state.mesh.map { $0.isCAD ? "\($0.faces.count) faces" : "an imported model" }
        let colours = model.pieces.count > 1 ? model.pieces.map { "\($0.name) in \($0.colourName.lowercased())" }.joined(separator: ", ") : nil
        let copies = state.shownCopies.isEmpty ? nil : "\(state.shownCopies.count + 1) copies on the bed"
        let others = state.shownOthers.isEmpty ? nil : "with \(state.added.map(\.countText).formatted(.list(type: .and))) beside it on the bed"
        let cuts = state.shownSplit.map { "cut into \($0.pieces.count) pieces at \($0.cuts.count) \($0.cuts.count == 1 ? "place" : "places")" }
        return [state.size.map { state.units.spokenSizeText(millimetres: $0) }, faces, colours, copies, others, cuts, state.previewing == nil ? nil : "an earlier iteration", pins]
            .compactMap { $0 }.joined(separator: ", ")
    }

    private var pins: String? {
        let count = model.viewportPins.pins.count
        return count == 0 ? nil : count == 1 ? "1 pin" : "\(count) pins"
    }

    /// What VoiceOver calls a face. The selected one has the engine's fuller description.
    private func name(_ face: ViewportMesh.Face) -> String {
        if let selection = state.selection, selection.face == face.index { return model.spokenName(of: selection) }
        // While a control is being moved the words are still those of the last full build.
        let words = state.pendingValues.isEmpty && state.shownFaces.indices.contains(face.index) ? state.shownFaces[face.index].label : nil
        return face.spokenName(in: state.units, words: words.map(model.spoken)) + (model.pieceName(ofFace: face.index).map { ", on \($0)" } ?? "")
    }
}

extension ViewportMesh.Face {
    /// "Flat face facing plus Z, face 6, 9.3 square inches", with its number, as many are alike.
    /// - Parameter words: The engine's own for it, when they are known.
    func spokenName(in units: DisplayUnits, words: String? = nil) -> String {
        if type != "mesh", let words {
            return "\(words), face \(index + 1), \(units.spokenAreaText(squareMillimetres: area))"
        }

        let kind = switch type {
        case "mesh": "Imported model"
        case "plane": "Flat face"
        case "cylinder": "Cylindrical face"
        case "cone": "Conical face"
        case "sphere": "Spherical face"
        default: "Curved face"
        }
        return type == "mesh" ? kind : "\(kind) \(index + 1), \(units.spokenAreaText(squareMillimetres: area))"
    }
}

/// The menu for a right click on the part, or beside it.
struct GeometryMenu: View {
    let model: WindowModel
    let pick: FacePick?

    var body: some View {
        if let pick, model.canPick {
            Button(Command.askAboutThis.title) { model.ask(about: pick) }
            Button("Put Pin \(model.pins.list.nextNumber) Here") { model.placePin(at: pick) }.disabled(!model.canAddPin)
        }
        if pick == nil, model.isEnabled(.removePin) {
            button(.movePin)
            button(.removePin)
        }
        if model.isEnabled(.clearSelection) { button(.clearSelection) }
        if pick != nil && model.canPick || model.isEnabled(.clearSelection) || model.isEnabled(.removePin) { Divider() }
        ForEach([Command.zoomToFit, .viewTop, .viewFront, .viewRight, .viewIsometric], id: \.self) { button($0) }
        Divider()
        button(.sendToBambuConnect)
        Menu("Share") { ForEach(Command.sharing, id: \.self) { button($0) } }
    }

    private func button(_ command: Command) -> some View {
        Button(model.title(command)) { model.perform(command) }.disabled(!model.isEnabled(command))
    }
}

private struct PreviewBanner: View {
    let model: WindowModel
    let iteration: Iteration.ID
    var body: some View {
        HStack(spacing: 10) {
            Text("Viewing iteration \(model.state.number(of: iteration) ?? 0) of \(model.state.iterations.count)")
            Button("Restore") { model.perform(.restoreShown) }
                .disabled(!model.isEnabled(.restoreShown))
                .help("Make this iteration current again, as a new iteration")
            Button("Back to Current") { model.perform(.returnToCurrent) }
        }
        .floats()
    }
}
