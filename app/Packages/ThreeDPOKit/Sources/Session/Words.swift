import Core
import Foundation

/// The words the app puts on what an agent does and on what the user does outside the
/// conversation. A person reads these, so sizes go through `DisplayUnits`; what an agent reads
/// is in `AgentText` and stays in millimetres.
enum Words {
    // MARK: tools

    /// A tool call in plain words: while it runs, and once it has finished.
    static func tool(_ name: String, _ input: JSONValue) -> (running: String, done: String) {
        func text(_ key: String) -> String? { input[key]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } }
        let file = (text("file_path") ?? text("path")).map { ($0 as NSString).lastPathComponent } ?? "a file"
        switch name {
        case "Read": return ("Reading \(file)", "Read \(file)")
        case "Write": return ("Writing \(file)", "Wrote \(file)")
        case "Edit", "MultiEdit": return ("Editing \(file)", "Edited \(file)")
        case "Glob", "Grep":
            let pattern = text("pattern").map { " for “\($0)”" } ?? ""
            return ("Searching the files\(pattern)", "Searched the files\(pattern)")
        case "Bash":
            let command = text("command").map { ": \(shortened($0).prefix(90))" } ?? ""
            return ("Running a command\(command)", "Ran a command\(command)")
        case "TodoWrite": return ("Updating its to-do list", "Updated its to-do list")
        case "ToolSearch": return ("Looking up its tools", "Looked up its tools")
        case "WebSearch", "WebFetch": return ("Searching the web", "Searched the web")
        case "Task", "Agent": return ("Starting a helper agent", "Ran a helper agent")
        case AgentTools.qualifiedName(AgentTools.build): return ("Building the part and running the checks", "Built the part and ran the checks")
        case AgentTools.qualifiedName(AgentTools.slice): return ("Slicing for the printer", "Sliced for the printer")
        case AgentTools.qualifiedName(AgentTools.measure): return ("Measuring the model", "Measured the model")
        case AgentTools.qualifiedName(AgentTools.scale): return ("Scaling the model", "Scaled the model")
        case AgentTools.qualifiedName(AgentTools.addBase): return ("Adding a base", "Added a base")
        case AgentTools.qualifiedName(AgentTools.fitTo): return ("Making a peg for an opening", "Made a peg for an opening")
        case AgentTools.qualifiedName(AgentTools.trace):
            let picture = text("picture").map { ($0 as NSString).lastPathComponent } ?? "the picture"
            return ("Tracing \(picture)", "Traced \(picture)")
        case AgentTools.qualifiedName(AgentTools.help):
            let topic = text("name").map { "’s \($0)" } ?? ""
            return ("Looking up build123d\(topic)", "Looked up build123d\(topic)")
        default:
            let short = name.replacing("mcp__\(AgentTools.serverName)__", with: "")
            return ("Using \(short)", "Used \(short)")
        }
    }

    /// Why a tool failed, from what the agent was told: the first line that says anything.
    static func reason(_ detail: String) -> String? {
        detail.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
            .map { String(shortened($0).prefix(240)) }
    }

    /// The home folder as `~`. Conversations are stored in documents, which get shared.
    static func shortened(_ text: String) -> String {
        text.replacing(FileManager.default.homeDirectoryForCurrentUser.path, with: "~")
    }

    // MARK: imported models

    /// The agent changed a setting that is the user's, so the conversation says so.
    static func supports(_ supports: Supports, by agent: AgentKind) -> String {
        switch supports {
        case .off: "\(agent.displayName) turned supports off for this design."
        case .tree, .normal: "\(agent.displayName) turned on \(supports.rawValue) supports for this design."
        }
    }

    /// What the user has to know about a project's print settings before it is sliced, if anything.
    static func project(_ project: ProjectInfo) -> String? {
        var said: [String] = []
        if project.plates.count > 1 {
            said.append("This project has \(project.plates.count) plates, and plate 1 is open. To print another, choose it under Plate in the Design tab.")
        }
        if project.layerCommands > 0 {
            said.append("This project includes printer commands its designer added at certain layers, such as a pause, a change of filament or G-code of their own. 3-DPO has not checked what they do. Nothing is sliced until you choose, in the Design tab under Print Settings: the designer’s settings with these commands, or the shape alone with the app’s own settings.")
        }
        return said.isEmpty ? nil : said.joined(separator: " ")
    }

    /// A plate as the iteration it makes is called.
    static func plate(_ plate: Int, of plates: [ProjectPlate]) -> String {
        guard let name = plates.first(where: { $0.index == plate })?.name, !name.isEmpty else { return "Plate \(plate)" }
        return "Plate \(plate): \(name)"
    }

    /// What Undo is called after a change to an imported model.
    static func action(_ operation: MeshOperation) -> String {
        switch operation {
        case .measure: "Measure Model"
        case .scale: "Scale Model"
        case .addBase: "Add Base"
        case .fitTo: "Make Peg"
        }
    }

    // MARK: a design's name

    private static let lead: Set<String> = [
        "a", "an", "the", "some", "please", "make", "create", "design", "build", "model", "draw", "print", "i", "i'd",
        "i’d", "we", "need", "want", "would", "like", "me", "us", "can", "could", "you", "to", "have", "give", "my", "new",
    ]
    private static let joiners: Set<String> = [
        "for", "with", "that", "which", "to", "of", "and", "onto", "on", "at", "in", "from", "about", "holds", "holding",
        "using", "so", "where", "has", "having", "by", "whose", "is", "are", "into", "under", "over", "x", "×", "straight",
    ]

    /// A name for a design from the first thing asked for: "A small-parts tray, 100 x 60 x 25 mm,
    /// with three compartments." gives "Small-Parts Tray". `nil` when the prompt names nothing.
    static func title(from prompt: String) -> String? {
        var words = prompt.split(whereSeparator: \.isWhitespace).map(String.init)[...]
        while let first = words.first, lead.contains(first.lowercased().trimmingCharacters(in: .punctuationCharacters)) { words = words.dropFirst() }
        var kept: [String] = []
        for word in words.prefix(5) {
            let bare = word.trimmingCharacters(in: CharacterSet.punctuationCharacters.subtracting(CharacterSet(charactersIn: "-")))
            if bare.isEmpty || bare.contains(where: \.isNumber) || joiners.contains(bare.lowercased()) { break }
            kept.append(bare.split(separator: "-", omittingEmptySubsequences: false)
                .map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: "-"))
            if let last = word.last, ",.;:!?".contains(last) { break }
        }
        let title = kept.joined(separator: " ")
        return title.isEmpty ? nil : String(title.prefix(40))
    }

    // MARK: parameter changes

    /// One change as the user reads it, in their units, with the unit said so that the text is
    /// still true if they change the setting later: "WALL 0.063 → 0.079 in", "DIVIDERS 2 → 3".
    static func change(_ parameter: Parameter, to value: ParameterValue, in units: DisplayUnits, locale: Locale = .current) -> String {
        func shown(_ value: ParameterValue) -> String {
            switch value {
            case .number(let number): parameter.isLength ? units.lengthNumber(millimetres: number, locale: locale) : plain(number)
            case .flag(let flag): flag ? "on" : "off"
            case .text(let text): "“\(text)”"
            case .tuple(let numbers): "(" + numbers.map(plain).joined(separator: ", ") + ")"
            }
        }
        let unit: String = switch parameter.kind {
        case .length where parameter.isLength: " \(units.lengthSymbol)"
        case .angle: "°"
        default: parameter.unit == "%" ? "%" : ""
        }
        return "\(parameter.name) \(shown(parameter.value)) → \(shown(value))\(unit)"
    }

    /// "Change WALL", or "Change 2 Parameters": what Undo is called in the Edit menu.
    static func changeAction(_ names: [String]) -> String {
        names.count == 1 ? "Change \(names[0])" : "Change \(names.count) Parameters"
    }

    /// "Change Color of Lid": what Undo is called after another colour or filament for one body.
    static func colourAction(_ change: ColourChange) -> String {
        "Change \(change.isColour ? "Color" : "Filament") of \(change.label.prefix(1).uppercased() + change.label.dropFirst())"
    }

    static func plain(_ number: Double) -> String {
        number == number.rounded() && abs(number) < 1e15 ? String(Int(number)) : String(format: "%g", number)
    }
}

extension Parameter {
    /// A number in millimetres, which the user reads in their own units.
    var isLength: Bool { kind == .length && (unit == nil || unit == "mm") }
}

/// What the app writes for an agent to read: tool reports and the notes added to a prompt.
/// Everything here is in millimetres, as the code is.
enum AgentText {
    static func value(_ value: ParameterValue) -> String {
        switch value {
        case .number(let number): Words.plain(number)
        case .flag(let flag): flag ? "True" : "False"
        case .text(let text): "\"\(text)\""
        case .tuple(let numbers): "(" + numbers.map(Words.plain).joined(separator: ", ") + ")"
        }
    }

    /// The build tool's answer, laid out like the command line's.
    static func report(_ report: BuildReport, name: String, folder: WorkingFolder) -> String {
        let size = report.size.map(Words.plain).joined(separator: " x ")
        var lines = ["\(name): \(size) mm, \(Words.plain(report.volume.rounded())) mm3, \(report.triangles) triangles"]
        for check in report.checks {
            let mark = switch check.status {
            case .ok: "ok  "
            case .warn, .stale: "WARN"
            case .fail: "FAIL"
            }
            lines.append("  \(mark)  \(check.name): \(check.detail)")
        }
        for body in report.bodies {
            let filament = report.filaments.first { $0.slot == body.slot }?.name ?? "no filament"
            lines.append("  body:    \(body.label), \(body.colour ?? "no colour"), \(filament) (slot \(body.slot))\(share(of: body, report.colourCost))")
        }
        if let preview = report.preview {
            let path = preview.path.replacing(folder.url.path + "/", with: "./")
            lines.append("  preview: \(path) (open it with Read and compare it with the request)")
        }
        lines.append("The app now shows this part to the user.")
        return lines.joined(separator: "\n")
    }

    /// What a body's colour costs: ", 24 of the 26 changes of filament, in 23 layers from 13.32 to 18.05 mm up".
    private static func share(of body: DesignBody, _ cost: ColourCost?) -> String {
        guard let cost, cost.changes > 0, let piece = cost.bodies.first(where: { $0.label == body.label }) else { return "" }
        let place = "in \(piece.layers) layers from \(Words.plain(piece.low)) to \(Words.plain(piece.high)) mm up"
        if body.label == cost.main { return ", the main colour, \(place)" }
        return ", \(piece.changes) of the \(cost.changes) changes of filament, \(place)"
    }

    static func failure(_ failure: BuildFailure) -> String {
        "error: \(failure.message)" + (failure.trace.map { "\n\($0)" } ?? "")
    }

    static func sliced(_ summary: SliceSummary) -> String {
        var lines = [
            "sliced for \(summary.presets.machine), \(summary.presets.plate)",
            "  process:  \(summary.presets.process)",
            "  supports: \((summary.supports ?? .off).rawValue)",
            "  time:     \(summary.timeText)",
            "  filament: \(String(format: "%.1f g (%.2f m)", summary.grams, summary.metres)), \(summary.layers) layers",
        ]
        if summary.bodies?.isEmpty == false {
            func grams(_ value: Double?) -> String { String(format: "%.1f g", value ?? 0) }
            for used in summary.filaments {
                lines.append("    slot \(used.slot): \(used.name), \(used.colour ?? "no colour"), \(grams(used.grams)), \(grams(used.wastedGrams)) of it wasted")
            }
            let changes = summary.filamentChanges ?? 0
            let (counted, them) = changes == 1 ? ("1 change", "it") : ("\(changes) changes", "them")
            lines.append("  changes:  \(counted) of filament, \(grams(summary.wastedGrams)) wasted on \(them)")
        }
        if !summary.warning.isEmpty { lines.append("  WARN      \(summary.warning)") }
        lines.append("The app shows the print time and filament to the user.")
        return lines.joined(separator: "\n")
    }

    static func measured(_ measurement: MeshMeasurement) -> String {
        func size(_ numbers: [Double], _ joint: String) -> String { numbers.map(number).joined(separator: joint) }
        func number(_ value: Double) -> String { String(format: "%.2f", value) }
        var lines = [
            "size: \(size(measurement.size, " x ")) mm",
            "volume: \(number(measurement.volume)) mm3, \(measurement.triangles) triangles, \(measurement.bodies) separate bodies",
            "flat area on the bed: \(number(measurement.flatBottomArea)) mm2",
        ]
        if measurement.openings.isEmpty { lines.append("circular openings: none found") }
        for (index, opening) in measurement.openings.enumerated() {
            lines.append("opening \(index): \(number(opening.diameter)) mm across, along \(opening.axis), centre (\(size(opening.centre, ", "))) mm")
        }
        return lines.joined(separator: "\n")
    }

    /// The pins of a request, as they follow the person's own words. The numbers are the ones the
    /// person sees, so that "pin 2" in those words is the block that begins "Pin 2".
    ///
    /// - Parameters:
    ///   - picture: Where the agent finds a picture of the part with the pins on it.
    ///   - front: The side the design marks as its front, by which the engine names the sides too.
    static func pins(_ pins: [(pin: Pin, spot: SpotReference)], picture: String?, front: PartSide?) -> String {
        let what = pins.count == 1
            ? "The user put a numbered pin on the part in the 3D view, with a note."
            : "The user put \(pins.count) numbered pins on the part in the 3D view, each with a note."
        let front = front ?? .usualFront
        var parts = ["\(what) Positions and distances are in millimetres, in the design’s own coordinates: left is \(front.left.rawValue), right \(front.right.rawValue), front \(front.rawValue), back \(front.back.rawValue), bottom -Z and top +Z."]
        for (pin, spot) in pins {
            parts.append("Pin \(pin.number)\nNote: \(pin.line.isEmpty ? "(none)" : pin.line)\n\(spot.description)")
        }
        if let picture { parts.append("The picture \(picture) shows the part with the pins on it, from as many sides as it takes to see them all. Open it before you change anything.") }
        return parts.joined(separator: "\n\n")
    }

    static let coloursPrefix = "The user chose what the bodies are printed in with the app’s controls:"

    /// The user's choices for the bodies as they are now. They are in `printer.toml`, so the code does
    /// not say them.
    static func colours(_ bodies: [String: BodyChoice]) -> String {
        let chosen = bodies.sorted { $0.key < $1.key }.map { "“\($0.key)” in \([$0.value.colour, $0.value.filament].compactMap(\.self).joined(separator: ", "))" }
        return "\(coloursPrefix) \(chosen.isEmpty ? "each as the code says" : chosen.joined(separator: "; ")). printer.toml has this, and it goes before the code."
    }

    static let movedPrefix = "The user moved the design through its history:"

    /// Going back, undo and redo change the code under the agent.
    static func moved(to number: Int, path: String) -> String {
        "\(movedPrefix) \(path) now holds iteration \(number). Read it again before you change it."
    }

    /// What the user reads sizes in, said to an agent whose instructions were written before a change.
    static func units(_ units: DisplayUnits) -> String {
        let name = units == .imperial ? "inches" : "millimetres"
        return "The user now reads sizes in \(name): give sizes to the user in \(name), and take a size they give without a unit as \(name). The code and the tools stay in millimetres."
    }
}
