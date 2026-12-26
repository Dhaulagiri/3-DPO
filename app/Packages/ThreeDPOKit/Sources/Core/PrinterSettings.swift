import Foundation

/// What holds up the overhangs of a print while it is made. A `printer.toml` that does not say
/// has none.
public enum Supports: String, Codable, Hashable, Sendable, CaseIterable {
    case off = "none"
    case tree, normal
}

/// What the user chose for one body of a design in several colours, or for one filament slot of an
/// imported project. What is `nil` is left to the design and to the default filament, or to the
/// project's designer.
public struct BodyChoice: Codable, Hashable, Sendable {
    /// `#RRGGBB`.
    public var colour: String?
    /// The filament preset, as the default filament is written.
    public var filament: String?

    public init(colour: String? = nil, filament: String? = nil) {
        self.colour = colour
        self.filament = filament
    }
}

/// What a design is sliced for: the choices in its `printer.toml`. The names are Bambu
/// Studio's; the filament and the process may be written without the "@BBL P2S" that ends the
/// preset's own name, and the toolkit finds the preset (`presets.py`, `resolve`).
public struct PrinterSettings: Hashable, Sendable {
    public var model: String
    public var nozzle: String
    public var plate: String
    public var process: String
    public var filament: String
    public var supports: Supports
    /// Any but standard is sliced with a process of its own, in place of `process`.
    public var quality: PrintQuality
    /// How many filaments the printer can change between: four with one AMS, none without.
    public var amsSlots: Int
    /// By the body's label. Choices for labels the design does not have do nothing.
    public var bodies: [String: BodyChoice]
    /// `#RRGGBB`: what a design in one filament is printed in. `nil` leaves it to the filament.
    public var colour: String?

    public init(
        model: String, nozzle: String, plate: String, process: String, filament: String, supports: Supports = .off,
        quality: PrintQuality = .standard, amsSlots: Int = usualSlots, bodies: [String: BodyChoice] = [:], colour: String? = nil
    ) {
        self.model = model
        self.nozzle = nozzle
        self.plate = plate
        self.process = process
        self.filament = filament
        self.supports = supports
        self.quality = quality
        self.amsSlots = amsSlots
        self.bodies = bodies
        self.colour = colour
    }

    /// The slots of one AMS, which is what a `printer.toml` that does not say has.
    public static let usualSlots = 4

    /// The machine preset's name, as the toolkit makes it.
    public var machine: String { "\(model) \(nozzle) nozzle" }

    private static let places: [(table: String, key: String, field: WritableKeyPath<PrinterSettings, String> & Sendable)] = [
        ("printer", "model", \.model), ("printer", "nozzle", \.nozzle), ("printer", "plate", \.plate),
        ("defaults", "process", \.process), ("defaults", "filament", \.filament),
    ]

    private static let supportsKey = "supports"
    private static let qualityKey = "quality"
    private static let slotsKey = "ams_slots"
    private static let bodiesTable = "bodies"
    private static let colourKey = "colour"

    /// Reads the text of a `printer.toml`. `nil` when one of the five names is not there, or the
    /// supports, the quality or the slots are of a kind the toolkit would refuse.
    public init?(toml: String) {
        self.init(model: "", nozzle: "", plate: "", process: "", filament: "")
        var missing = Set(Self.places.map(\.key))
        var supports: Supports? = .off
        var quality: PrintQuality? = .standard
        var slots: Int? = Self.usualSlots
        var bodies: [String: BodyChoice] = [:]
        var colour: String?
        Self.eachLine(of: toml) { table, key, value, _ in
            if table == "defaults", key == Self.supportsKey { supports = value.flatMap(Supports.init) }
            if table == "defaults", key == Self.qualityKey { quality = value.flatMap(PrintQuality.init) }
            if table == "defaults", key == Self.colourKey { colour = value?.uppercased() }
            if table == "printer", key == Self.slotsKey { slots = value.flatMap(Int.init) }
            if table == Self.bodiesTable, let choice = value.flatMap(Self.choice) { bodies[key] = choice }
            guard let place = Self.places.first(where: { $0.table == table && $0.key == key }), let value else { return nil }
            self[keyPath: place.field] = value
            missing.remove(key)
            return nil
        }
        // The toolkit refuses a colour written another way.
        guard missing.isEmpty, let supports, let quality, let slots, slots >= 0, colour?.wholeMatch(of: /#[0-9A-F]{6}/) != nil || colour == nil else { return nil }
        self.colour = colour
        self.supports = supports
        self.quality = quality
        self.amsSlots = slots
        self.bodies = bodies
    }

    /// The same file with these settings in it. Everything else, comments included, stays as it
    /// was; a setting or a table that is not there is added, but for what leaving it out already
    /// means, such as supports that are off. A body without a choice any more loses its line.
    public func written(into toml: String) -> String {
        var left = Self.places.map { (table: $0.table, key: $0.key, value: Self.quoted(self[keyPath: $0.field])) }
        left.append(("defaults", Self.supportsKey, Self.quoted(supports.rawValue)))
        left.append(("defaults", Self.qualityKey, Self.quoted(quality.rawValue)))
        left.append(("printer", Self.slotsKey, String(amsSlots)))
        if let colour { left.append(("defaults", Self.colourKey, Self.quoted(colour))) }
        left += bodies.sorted { $0.key < $1.key }.compactMap { label, choice in Self.written(choice).map { (Self.bodiesTable, label, $0) } }

        var dropped: Set<Int> = []
        let before = Self.eachLine(of: toml) { table, key, value, line in
            if table == "defaults", key == Self.colourKey, colour == nil { dropped.insert(line) }
            guard table == Self.bodiesTable, value.flatMap(Self.choice) != nil else { return nil }
            if !left.contains(where: { $0.table == table && $0.key == key }) { dropped.insert(line) }
            return nil
        }
        let kept = before.enumerated().filter { !dropped.contains($0.offset) }.map(\.element).joined(separator: "\n")

        var lastLine: [String: Int] = [:]
        var lines = Self.eachLine(of: kept) { table, key, _, line in
            lastLine[table] = line
            guard let index = left.firstIndex(where: { $0.table == table && $0.key == key }) else { return nil }
            return "\(Self.key(key)) = \(left.remove(at: index).value)"
        }
        if supports == .off { left.removeAll { $0.key == Self.supportsKey && $0.table == "defaults" } }
        if quality == .standard { left.removeAll { $0.key == Self.qualityKey && $0.table == "defaults" } }
        if amsSlots == Self.usualSlots { left.removeAll { $0.key == Self.slotsKey && $0.table == "printer" } }
        for table in ["defaults", "printer", Self.bodiesTable] {
            let added = left.filter { $0.table == table }.map { "\(Self.key($0.key)) = \($0.value)" }
            guard !added.isEmpty else { continue }
            if let line = lastLine[table] {
                lines.insert(contentsOf: added, at: line + 1)
                for (other, at) in lastLine where at > line { lastLine[other] = at + added.count }
            } else {
                while lines.last?.isEmpty == true { lines.removeLast() }
                lines += (lines.isEmpty ? [] : [""]) + ["[\(table)]"] + added + [""]
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Goes through the lines that set something, and returns every line with the ones that
    /// `replace` gave a new text for replaced. A comment after a replaced value is kept.
    @discardableResult
    private static func eachLine(of toml: String, _ replace: (_ table: String, _ key: String, _ value: String?, _ line: Int) -> String?) -> [String] {
        var table = ""
        var lines = toml.components(separatedBy: "\n")
        for (index, line) in lines.enumerated() {
            if let match = line.wholeMatch(of: /\s*\[\s*([\w.-]+)\s*\]\s*(?:#.*)?/) {
                table = String(match.1)
                _ = replace(table, "", nil, index)
            } else if let match = line.wholeMatch(
                of: /\s*([\w-]+|"(?:[^"\\]|\\.)*"|'[^']*')\s*=\s*("(?:[^"\\]|\\.)*"|'[^']*'|\{(?:[^"'{}]|"(?:[^"\\]|\\.)*"|'[^']*')*\}|[^\s#"'{]+)\s*(#.*)?/) {
                if let new = replace(table, plain(match.1), plain(match.2), index) {
                    lines[index] = new + (match.3.map { "  \($0)" } ?? "")
                }
            }
        }
        return lines
    }

    /// A key or a value without its quotation marks. An inline table stays as it is written.
    private static func plain(_ written: Substring) -> String {
        switch written.first {
        case "\"": unquoted(String(written))
        case "'": String(written.dropFirst().dropLast())
        default: String(written)
        }
    }

    private static func key(_ name: String) -> String {
        name.wholeMatch(of: /[A-Za-z0-9_-]+/) == nil ? quoted(name) : name
    }

    /// The inline table of one body: `{ colour = "#1A1A1A", filament = "Bambu PLA Matte" }`. `nil` for
    /// what the toolkit would refuse.
    private static func choice(_ table: String) -> BodyChoice? {
        guard table.hasPrefix("{"), table.hasSuffix("}") else { return nil }
        var rest = table.dropFirst().dropLast(), choice = BodyChoice()
        while let match = rest.prefixMatch(of: /\s*([\w-]+)\s*=\s*("(?:[^"\\]|\\.)*"|'[^']*')\s*(?:,|$)/) {
            switch match.1 {
            case "colour": choice.colour = plain(match.2).uppercased()
            case "filament": choice.filament = plain(match.2)
            default: return nil
            }
            rest = rest[match.range.upperBound...]
        }
        guard rest.allSatisfy(\.isWhitespace), choice.colour?.wholeMatch(of: /#[0-9A-F]{6}/) != nil || choice.colour == nil else { return nil }
        return choice
    }

    /// `nil` for a choice of nothing.
    private static func written(_ choice: BodyChoice) -> String? {
        let parts = [("colour", choice.colour), ("filament", choice.filament)].compactMap { key, value in value.map { "\(key) = \(quoted($0))" } }
        return parts.isEmpty ? nil : "{ \(parts.joined(separator: ", ")) }"
    }

    // A TOML basic string and a JSON string are written the same way, for anything in a preset's name.
    private static func quoted(_ text: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return (try? encoder.encode(text)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
    }

    private static func unquoted(_ text: String) -> String {
        (try? JSONDecoder().decode(String.self, from: Data(text.utf8))) ?? String(text.dropFirst().dropLast())
    }

    /// Whether a slice was made with these settings, so that its figures are figures for them. Of a
    /// design in several colours that goes for the colour and the filament of every body.
    ///
    /// - Parameter asDesigned: It is a slice of an imported project as its designer set it up, who
    ///   chose the process, the filaments and the supports. Only the machine is the user's.
    public func made(_ summary: SliceSummary, asDesigned: Bool = false) -> Bool {
        guard summary.presets.machine == machine, summary.presets.plate == plate else { return false }
        if asDesigned { return true }
        // Either may be the short name: the toolkit reports a filament by it.
        func names(_ preset: String, _ wanted: String) -> Bool {
            preset == wanted || preset.hasPrefix("\(wanted) @") || wanted.hasPrefix("\(preset) @")
        }
        // Slices from before there was a choice say nothing of quality or supports: they were standard, without.
        guard (summary.quality ?? .standard) == quality, quality != .standard || names(summary.presets.process, process), (summary.supports ?? .off) == supports else { return false }
        guard let sliced = summary.bodies, !sliced.isEmpty else {
            return summary.filaments.count != 1 || names(summary.filaments[0].name, filament) && (colour == nil || summary.filaments[0].colour == colour)
        }
        return sliced.allSatisfy { body in
            let choice = bodies[body.label] ?? BodyChoice()
            // A body too thin to slice uses none of its filament, which is then not among them.
            let used = summary.filaments.first { $0.slot == body.slot }
            return body.colour == choice.colour ?? body.designColour && used.map { names($0.name, choice.filament ?? filament) } ?? true
        }
    }
}

/// The printers Bambu Studio has presets for, and what each can be sliced with.
public struct PrinterCatalogue: Hashable, Sendable {
    public struct Model: Hashable, Sendable {
        public var name: String
        /// Nozzle diameters in millimetres, as the presets write them: "0.4".
        public var nozzles: [String]
        public var plates: [String]
        public var defaultPlate: String?

        public init(name: String, nozzles: [String], plates: [String], defaultPlate: String? = nil) {
            self.name = name
            self.nozzles = nozzles
            self.plates = plates
            self.defaultPlate = defaultPlate
        }
    }

    /// What goes with one printer and nozzle.
    public struct Presets: Hashable, Sendable {
        public var processes: [String]
        public var filaments: [String]
        public var defaultProcess: String?
        public var defaultFilament: String?

        /// The presets' full names. They are kept as `short` makes them.
        public init(processes: [String], filaments: [String], defaultProcess: String? = nil, defaultFilament: String? = nil) {
            self.processes = Self.short(processes)
            self.filaments = Self.short(filaments)
            self.defaultProcess = defaultProcess.map { Self.name($0, in: self.processes) }
            self.defaultFilament = defaultFilament.map { Self.name($0, in: self.filaments) }
        }

        /// "Bambu PLA Basic @BBL P2S" as "Bambu PLA Basic", unless two presets would share it.
        private static func short(_ names: [String]) -> [String] {
            let all = Dictionary(grouping: names, by: base)
            return names.map { all[base($0)]!.count == 1 ? base($0) : $0 }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }

        private static func base(_ name: String) -> String { name.firstRange(of: " @").map { String(name[..<$0.lowerBound]) } ?? name }
        private static func name(_ full: String, in names: [String]) -> String { names.contains(full) ? full : base(full) }
    }

    public var models: [Model]
    /// By the machine preset's name, "Bambu Lab P2S 0.4 nozzle".
    public var presets: [String: Presets]

    public init(models: [Model], presets: [String: Presets]) {
        self.models = models
        self.presets = presets
    }

    public func model(_ name: String) -> Model? { models.first { $0.name == name } }

    /// The settings with whatever does not go with their printer replaced by that printer's own
    /// default. A printer the catalogue does not know is left as it is.
    public func fitted(_ settings: PrinterSettings) -> PrinterSettings {
        guard let model = model(settings.model) else { return settings }
        var fitted = settings
        if !model.nozzles.contains(fitted.nozzle) { fitted.nozzle = model.nozzles.contains("0.4") ? "0.4" : model.nozzles.first ?? fitted.nozzle }
        if !model.plates.contains(fitted.plate) { fitted.plate = model.defaultPlate ?? model.plates.first ?? fitted.plate }
        guard let presets = presets[fitted.machine] else { return fitted }
        if !presets.processes.contains(fitted.process) { fitted.process = presets.defaultProcess ?? presets.processes.first ?? fitted.process }
        if !presets.filaments.contains(fitted.filament) { fitted.filament = presets.defaultFilament ?? presets.filaments.first ?? fitted.filament }
        return fitted
    }
}

/// Whether an agent's program has a login to use, as far as can be told without starting it.
public enum AgentSignIn: Hashable, Sendable {
    case signedIn, notSignedIn
    /// Only the program itself can say.
    case unknown
}
