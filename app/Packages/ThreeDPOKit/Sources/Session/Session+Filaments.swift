import Core
import DesignDocument
import Foundation

// What the agent is told of the filaments in the user's printer, and the colour it may give a part
// in one piece. The filaments come from the user's Bambu account, through the app.
extension Session {
    /// Before each prompt: what the printer has loaded now. Nothing when the printer could not be
    /// read, as Bambu's standard colours say nothing about it.
    func tellAgentFilaments() {
        record.notesForAgent.removeAll { $0.hasPrefix(AgentText.filamentsPrefix) }
        guard let loaded = environment.filaments(), loaded.isFromPrinter else { return }
        tellAgent(AgentText.filaments(loaded))
    }

    /// The build tool's colour for a part in one piece, as the user would choose it with a swatch.
    /// Runs inside a job, before the build. Returns what the agent is to be told if it could not be
    /// done.
    func setPartColourForAgent(_ given: String) -> String? {
        let colour = given.uppercased()
        guard colour.wholeMatch(of: /#[0-9A-F]{6}/) != nil else { return "colour is written #RRGGBB. Nothing was changed." }
        guard var settings = printer else { return "The design’s printer settings are not complete. The user has to choose a printer in Settings first." }
        guard settings.colour != colour else { return nil }
        settings.colour = colour
        withdrawPrintFile()
        state.sliceIsCurrent = false
        package.setPrinterSettings(settings.written(into: printerSettings()))
        state.printer = settings
        do {
            try folder.write(printerSettings: printerSettings())
        } catch {
            return "The colour could not be written to the design’s working folder: \(error.localizedDescription)"
        }
        return nil
    }
}

extension AgentText {
    static let filamentsPrefix = "The filaments loaded in the user's printer now, from their Bambu account:"

    /// "slot 1: PLA #FFF144; slot 2: empty; …", and what to do with them.
    static func filaments(_ loaded: LoadedFilaments) -> String {
        let spools = loaded.filaments.map { filament in
            let place = switch filament.place {
            case .slot(let slot): "slot \(slot)"
            case .outside: "the outside spool"
            case .standard: "a standard colour"
            }
            guard let material = filament.material else { return "\(place): empty" }
            return "\(place): \(material) \(filament.colour ?? "of no reported colour")"
        }
        return "\(filamentsPrefix) \(spools.joined(separator: "; ")). When the user names a colour, use the loaded filament nearest to it, with its #RRGGBB exactly, so that the part prints in what is loaded. Another colour is allowed, but then tell the user it has to be loaded before printing."
    }
}
