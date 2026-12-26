import Core
import Foundation
import Viewport

/// The view of the sliced print's layers, as one window has it. Which layers there are is in
/// `DesignState.layers`; they are those of the print file and go when it does.
struct WindowLayers {
    /// The person asked for the layers and not for the object.
    var isOn = false
    /// The last layer shown, counting from 0. `nil` is all of them.
    var shown: Int?
    /// What is left out of the picture.
    var hidden: Set<PrintLayers.Kind> = []
}

extension WindowModel {
    /// Whether the 3D view is showing the print and not the object. That ends by itself when the
    /// design changes, because the print file is withdrawn then, and its layers with it.
    var showsLayers: Bool { layers.isOn && printFileToSend != nil && state.layers != nil && (state.split == nil || state.layersBed == shownBed) }

    /// Of an object on several beds those of one bed are shown at a time.
    var canShowLayers: Bool { printFileToSend != nil || asksWhichBed }

    /// The layers on screen, once they have been read.
    var print: PrintLayers? { showsLayers ? state.layers?.layers : nil }

    /// The last layer that is shown of them, counting from 0.
    var shownLayer: Int { print.map { min(layers.shown ?? .max, $0.layers.count - 1) } ?? 0 }

    func showLayers(_ isOn: Bool) {
        guard isOn != showsLayers else { return }
        guard isOn else { return layers.isOn = false }
        guard canShowLayers else { return }
        stopPlacing()
        if state.split != nil { return showLayersOfBed() }
        // Another print is shown whole at first, and the same one where it was left.
        if state.layers?.layers == nil {
            layers.shown = nil
            actions.readLayers()
        }
        layers.isOn = true
    }

    /// The bed on screen, or the first that has been sliced where the whole object is.
    private func showLayersOfBed() {
        guard let bed = shownBed ?? state.bedPrints.first?.bed, print(ofBed: bed) != nil else { return }
        if bed != shownBed {
            bedAsked = bed
            Task { viewport.fit() }
        }
        if state.layersBed != bed || state.layers?.layers == nil {
            layers.shown = nil
            actions.readLayers(ofBed: bed)
        }
        layers.isOn = true
    }

    /// Shows the print up to a layer, counting from 0.
    func show(layer: Int) {
        guard let print else { return }
        layers.shown = min(max(layer, 0), print.layers.count - 1)
    }

    /// So many layers on or back, with the keyboard, and says which it is then.
    func stepLayer(by step: Int) {
        guard print != nil else { return }
        show(layer: shownLayer + step)
        say(spokenLayer)
    }

    func toggle(_ kind: PrintLayers.Kind) { layers.hidden.formSymmetricDifference([kind]) }

    /// What the 3D view draws in place of the part.
    var viewportLayers: ViewportLayers? {
        guard let print else { return nil }
        return ViewportLayers(print: print, layer: shownLayer, hidden: layers.hidden, colours: filamentColours) { [weak self] in self?.stepLayer(by: $0) }
    }

    // MARK: in words

    /// "Layer 45 of 300".
    var layerTitle: String { print.map { "Layer \(shownLayer + 1) of \($0.layers.count)" } ?? "" }

    /// How high the print is once the layer is done: "0.354 in".
    var layerHeight: String { print.map { state.units.lengthText(millimetres: $0.height(through: shownLayer)) } ?? "" }

    /// What is different from this layer on, or `nil`: "Changes to black", "Supports end here".
    var layerChanges: String? {
        guard let print else { return nil }
        let index = shownLayer, layer = print.layers[index]
        var words: [String] = []
        if !layer.changes.isEmpty { words.append("Changes to " + layer.changes.map(filamentName).joined(separator: ", then ")) }
        if layer.pause { words.append("The printer pauses here until you continue") }
        if layer.supports {
            if index > 0, !print.layers[..<index].contains(where: \.supports) { words.append("Supports start here") }
            if index < print.layers.count - 1, !print.layers[(index + 1)...].contains(where: \.supports) { words.append("Supports end here") }
        }
        return words.isEmpty ? nil : words.joined(separator: " · ")
    }

    /// All of that to be read aloud.
    var spokenLayer: String {
        guard let print else { return "" }
        return ["\(layerTitle), \(state.units.spokenLengthText(millimetres: print.height(through: shownLayer))) high", layerChanges?.replacing(" · ", with: ", ")]
            .compactMap { $0 }.joined(separator: ". ")
    }

    /// What has been left out of a print that is too large to be drawn whole.
    var layerNote: String? {
        guard let print, print.isSimplified else { return nil }
        func every(_ count: Int) -> String {
            let style = NumberFormatter()
            style.numberStyle = .ordinal
            style.locale = Locale(identifier: "en_US")
            return count == 2 ? "every other layer" : "every \(style.string(from: count as NSNumber) ?? "\(count)th") layer"
        }
        return print.layersEvery > 1
            ? "This print is too large to draw in full, so only \(every(print.layersEvery)) is shown, drawn thicker."
            : "This print is too large to draw in full, so infill and inner walls are shown in \(every(print.insideEvery)) only."
    }

    // MARK: its filaments

    /// The colours the print was sliced in, by slot. Where the slice does not say, a part in one
    /// piece is in the colour chosen for it, if any.
    var filamentColours: [Int: String] {
        let used = (state.split == nil ? state.sliceSummary : printFileToSend?.summary)?.filaments ?? []
        let colours = Dictionary(used.compactMap { filament in filament.colour.map { (filament.slot, $0) } }, uniquingKeysWith: { first, _ in first })
        guard colours.isEmpty, let whole = wholePartColour else { return colours }
        return Dictionary(uniqueKeysWithValues: (print?.filaments ?? []).map { ($0, whole) })
    }

    /// "black", or "filament 2" where its colour is not known.
    func filamentName(_ slot: Int) -> String {
        filamentColours[slot].map { ColorName.of($0).lowercased() } ?? "filament \(slot)"
    }
}
