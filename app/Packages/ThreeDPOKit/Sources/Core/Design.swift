import Foundation

// The value types a design is made of. Everything here is Codable, because the document package
// stores it, and Sendable, because it crosses from the engine and the agent to the main actor.

/// Which agent a session talks to.
public enum AgentKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case claude, codex
    public var id: String { rawValue }
    public var displayName: String { self == .claude ? "Claude" : "Codex" }
}

// MARK: iterations

public enum IterationKind: String, Codable, Sendable {
    case agent     // an agent turn changed the code
    case tweak     // the user changed a parameter with a control, or opened a ready-made design
    case restore   // the user went back to an earlier iteration
    case imported  // a model file was opened or dropped in
}

/// One step in a design's history. History is append-only: going back adds a `restore`
/// iteration and undo only marks one `undone`, so a record is never removed.
public struct Iteration: Codable, Equatable, Sendable, Identifiable {
    /// A UUID, not a counter, so two Macs editing copies of one document cannot both mint "7".
    public var id: UUID
    /// The iteration that was current when this one was made. `nil` for the first.
    public var parent: UUID?
    public var kind: IterationKind
    /// Which agent made it, when `kind` is `.agent`.
    public var agent: AgentKind?
    /// Stored to whole seconds, so a record survives a round trip through the file unchanged.
    public var date: Date
    /// The prompt for an agent turn, "WIDTH 20 → 24" for a tweak, the file name for an import.
    public var summary: String
    /// SHA-256 of the code, which is also its file name under `history/code/`.
    public var codeHash: String
    /// The editable parameters as they stood, so two iterations can be compared without a rebuild.
    public var parameters: [String: ParameterValue]
    /// What building and slicing this iteration measured. `nil` if the build failed outright.
    public var metrics: IterationMetrics?
    /// For a `restore`: the iteration whose code this one brought back.
    public var restoredFrom: UUID?
    /// Index into the conversation log of the turn that produced it, for agent turns.
    public var turn: Int?
    /// Kept iterations hold their full 3D data whatever their age.
    public var kept: Bool
    /// Set when the user undid this iteration and then made a different change. It stays in the
    /// history, marked.
    public var undone: Bool

    public init(
        id: UUID = UUID(), parent: UUID? = nil, kind: IterationKind, agent: AgentKind? = nil,
        date: Date = .now, summary: String, codeHash: String, parameters: [String: ParameterValue] = [:],
        metrics: IterationMetrics? = nil, restoredFrom: UUID? = nil, turn: Int? = nil,
        kept: Bool = false, undone: Bool = false
    ) {
        self.id = id
        self.parent = parent
        self.kind = kind
        self.agent = agent
        self.date = Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
        self.summary = summary
        self.codeHash = codeHash
        self.parameters = parameters
        self.metrics = metrics
        self.restoredFrom = restoredFrom
        self.turn = turn
        self.kept = kept
        self.undone = undone
    }

    /// `kept` is written as `pinned`, its name before pins were notes on the part.
    private enum CodingKeys: String, CodingKey {
        case id, parent, kind, agent, date, summary, codeHash, parameters, metrics, restoredFrom, turn, kept = "pinned", undone
    }

    public var checksFailed: Bool { metrics?.checks.contains { $0.status == .fail } ?? false }
}

/// The recorded outcome of building one iteration. Kept as source of record even though it could
/// be recomputed, because a later build123d may not reproduce the same numbers.
public struct IterationMetrics: Codable, Equatable, Sendable {
    /// Bounding box in millimetres: x, y, z.
    public var size: [Double]
    /// Cubic millimetres.
    public var volume: Double?
    public var triangles: Int
    public var checks: [Check]
    /// `nil` when the checks failed, so the part was not sliced.
    public var slice: SliceSummary?

    public init(size: [Double], volume: Double? = nil, triangles: Int = 0, checks: [Check] = [], slice: SliceSummary? = nil) {
        self.size = size
        self.volume = volume
        self.triangles = triangles
        self.checks = checks
        self.slice = slice
    }
}

// MARK: parameters

/// The value of a parameter. The extractor yields all four kinds of literal.
public enum ParameterValue: Hashable, Sendable {
    case number(Double)
    case flag(Bool)
    case text(String)
    case tuple([Double])

    public var number: Double? { if case .number(let value) = self { value } else { nil } }
    public var flag: Bool? { if case .flag(let value) = self { value } else { nil } }
}

/// Written as the bare JSON value: `12.5`, `true`, `"M4"`, `[40, 20]`. This is also how the
/// worker protocol carries parameter values and overrides.
extension ParameterValue: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) {
            self = .flag(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .text(value)
        } else {
            self = .tuple(try container.decode([Double].self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .number(let value): try container.encode(value)
        case .flag(let value): try container.encode(value)
        case .text(let value): try container.encode(value)
        case .tuple(let value): try container.encode(value)
        }
    }
}

/// What a parameter measures, which decides its control and its step.
public enum ParameterKind: String, Codable, Sendable {
    case length, angle, count, number, flag, text, vec
}

/// One editable value read from the parameters block at the top of a design's code.
public struct Parameter: Codable, Hashable, Sendable, Identifiable {
    public var id: String { name }
    /// The name in the code, such as `WALL_THICKNESS`.
    public var name: String
    public var value: ParameterValue
    public var kind: ParameterKind
    /// `mm`, `deg`, `%`, `count`, or `nil` when the code does not say.
    public var unit: String?
    /// The sensible range from the trailing comment (`# 1.2..4`), when there is one. A hint for
    /// the control's limits, not a rule: values outside it are still tried.
    public var range: ClosedRange<Double>?
    /// The trailing comment, shown as help.
    public var hint: String?
    /// The comment heading the run of parameters this one sits in.
    public var group: String?
    /// The 1-based line of the assignment in the code.
    public var line: Int

    public init(
        name: String, value: ParameterValue, kind: ParameterKind = .length, unit: String? = nil,
        range: ClosedRange<Double>? = nil, hint: String? = nil, group: String? = nil, line: Int = 0
    ) {
        self.name = name
        self.value = value
        self.kind = kind
        self.unit = unit
        self.range = range
        self.hint = hint
        self.group = group
        self.line = line
    }

    /// Whether the control should step in whole numbers.
    public var isWholeNumber: Bool { kind == .count }
}

// MARK: checks and print figures

public enum CheckStatus: String, Codable, Sendable {
    case ok, warn, fail
    /// A size or volume check that failed only because the code's expectation is written as
    /// fixed numbers and the user has since changed a parameter.
    case stale
}

/// One of the toolkit's checks on a built part.
public struct Check: Codable, Hashable, Sendable, Identifiable {
    public var id: String { name }
    public var name: String
    public var status: CheckStatus
    public var detail: String

    public init(name: String, status: CheckStatus, detail: String) {
        self.name = name
        self.status = status
        self.detail = detail
    }
}

/// What the slicer reported: the figures shown after every iteration.
public struct SliceSummary: Codable, Hashable, Sendable {
    /// Print time in seconds.
    public var seconds: Double
    /// Filament in grams, summed over every filament.
    public var grams: Double
    /// Filament in metres, summed over every filament.
    public var metres: Double
    public var layers: Int
    public var presets: SlicePresets
    /// The slicer's warning, such as floating regions that want supports. Empty when there is none.
    public var warning: String
    /// One entry per filament the print uses. A single-colour print has one.
    public var filaments: [FilamentUsage]
    /// What it was sliced with, by the user's choice or by the designer's of an imported project.
    /// `nil` in a design saved before slices said so.
    public var supports: Supports?
    /// How often the printer changes filament while it prints. `nil`, like the two below, in a
    /// design saved before slices said so.
    public var filamentChanges: Int?
    /// Grams flushed out at those changes or spent on the prime tower. They are part of `grams`.
    public var wastedGrams: Double?
    /// How much of `seconds` those changes take. `nil` in a design saved before slices said so.
    public var changeSeconds: Double?
    /// The bodies of a design in several colours, as they were sliced. Empty for one filament, and
    /// for an imported project.
    public var bodies: [DesignBody]?
    /// How many of the design the print makes. The figures are for all of them. `nil` in a design
    /// saved before there could be more than one.
    public var copies: Int?
    /// The other designs the print makes too. `nil` or empty when there are none.
    public var others: [PrintedOther]?
    /// The print quality it was sliced with. `nil` for a project sliced with its designer's settings, and
    /// in a design saved before there was a choice.
    public var quality: PrintQuality?
    /// How many beds it is for, when these are the figures of several prints together: those of an
    /// object split into pieces. `nil` for one print.
    public var beds: Int?

    public init(
        seconds: Double, grams: Double, metres: Double, layers: Int, presets: SlicePresets,
        warning: String = "", filaments: [FilamentUsage] = [], supports: Supports? = .off,
        filamentChanges: Int? = nil, wastedGrams: Double? = nil, changeSeconds: Double? = nil, bodies: [DesignBody]? = nil, copies: Int? = nil,
        quality: PrintQuality? = nil, others: [PrintedOther]? = nil
    ) {
        self.others = others
        self.seconds = seconds
        self.grams = grams
        self.metres = metres
        self.layers = layers
        self.presets = presets
        self.warning = warning
        self.filaments = filaments
        self.supports = supports
        self.filamentChanges = filamentChanges
        self.wastedGrams = wastedGrams
        self.changeSeconds = changeSeconds
        self.bodies = bodies
        self.copies = copies
        self.quality = quality
    }
}

/// One body of a design in several colours, and what it is printed in.
public struct DesignBody: Codable, Hashable, Sendable {
    /// Its name in the code, by which `printer.toml` can choose its colour. Two bodies can share one.
    public var label: String
    /// What it is printed in, `#RRGGBB`: the user's choice, or else the design's. `nil` if there is neither.
    public var colour: String?
    /// The colour the code gives it.
    public var designColour: String?
    /// The filament it is printed in, 1-based. Bodies in the same filament and colour share a slot.
    public var slot: Int

    public init(label: String, colour: String?, designColour: String?, slot: Int) {
        self.label = label
        self.colour = colour
        self.designColour = designColour
        self.slot = slot
    }

    private enum CodingKeys: String, CodingKey {
        case label, colour, designColour = "design_colour", slot
    }
}

/// What the colours of a design will cost to print, as the toolkit works it out from the layers each
/// body is in. An estimate, there as soon as the part is built: a slice has the real figures.
public struct ColourCost: Codable, Hashable, Sendable {
    /// The bodies of one label.
    public struct Piece: Codable, Hashable, Sendable {
        public var label: String
        /// How many layers it is in.
        public var layers: Int
        /// Where it begins and ends, in millimetres above the bed.
        public var low: Double
        public var high: Double
        /// The changes of filament that would not be needed if it were in the main colour. None, if
        /// another piece of its colour is in the same layers.
        public var changes: Int

        public init(label: String, layers: Int, low: Double, high: Double, changes: Int) {
            self.label = label
            self.layers = layers
            self.low = low
            self.high = high
            self.changes = changes
        }
    }

    /// Pieces of one filament that lie in the same layers, so that only all of them together cost less.
    public struct Shared: Codable, Hashable, Sendable {
        public var labels: [String]
        public var changes: Int

        public init(labels: [String], changes: Int) {
            self.labels = labels
            self.changes = changes
        }
    }

    /// How often the printer will change filament.
    public var changes: Int
    /// What the changes add to the print time.
    public var minutes: Double
    /// The filament they purge.
    public var grams: Double
    /// The label of the body in the main colour, the one in the most layers.
    public var main: String
    /// One for each label, in the design's order.
    public var bodies: [Piece]
    /// `nil` unless some pieces cost much more together than any one does.
    public var shared: Shared?

    public init(changes: Int, minutes: Double, grams: Double, main: String, bodies: [Piece], shared: Shared? = nil) {
        self.changes = changes
        self.minutes = minutes
        self.grams = grams
        self.main = main
        self.bodies = bodies
        self.shared = shared
    }

    /// The name of the toolkit's check that says whether this is much.
    public static let check = "colour changes"
}

/// The preset names a slice used, as Bambu Studio names them.
public struct SlicePresets: Codable, Hashable, Sendable {
    public var machine: String
    public var process: String
    public var plate: String

    public init(machine: String, process: String, plate: String) {
        self.machine = machine
        self.process = process
        self.plate = plate
    }
}

public struct FilamentUsage: Codable, Hashable, Sendable {
    /// The filament's 1-based slot in the project.
    public var slot: Int
    /// The filament preset's name.
    public var name: String
    public var grams: Double
    public var metres: Double
    /// `#RRGGBB`, when the project or the design gives the filament a colour.
    public var colour: String?
    /// How much of `grams` is flushed out at changes of filament or spent on the prime tower. `nil`
    /// in a design saved before slices said so.
    public var wastedGrams: Double?

    /// "Bambu PLA Basic" for "Bambu PLA Basic @BBL P2S".
    public var shortName: String { name.firstRange(of: " @").map { String(name[..<$0.lowerBound]) } ?? name }

    public init(slot: Int, name: String, grams: Double, metres: Double, colour: String? = nil, wastedGrams: Double? = nil) {
        self.slot = slot
        self.name = name
        self.grams = grams
        self.metres = metres
        self.colour = colour
        self.wastedGrams = wastedGrams
    }

    private enum CodingKeys: String, CodingKey {
        case slot, name, grams, metres, colour, wastedGrams = "wasted_grams"
    }
}

// MARK: pointing at geometry

/// What identifies a face across rebuilds: its type and a vector of its geometry (centre, normal
/// or axis, radius, area). Matched by nearest distance after each rebuild.
public struct FaceSignature: Codable, Hashable, Sendable {
    /// The build123d geometry type in lower case (`plane`, `cylinder`, …), or `point` for a
    /// selection on a plain mesh, where `vector` is the clicked point.
    public var type: String
    public var vector: [Double]

    public init(type: String, vector: [Double]) {
        self.type = type
        self.vector = vector
    }

    public var isPoint: Bool { type == "point" }
}

/// A face the user pointed at. It is kept as a description and a signature and never as an
/// index, because face indices change between rebuilds.
public struct FaceReference: Codable, Hashable, Sendable {
    /// A few words for a chip: "Cylindrical face, ⌀4.20 mm hole".
    public var label: String
    /// The geometric description sent to the agent with the prompt.
    public var description: String
    public var signature: FaceSignature
    /// The label of the body it is on, in a design in several colours.
    public var body: String?

    public init(label: String, description: String, signature: FaceSignature, body: String? = nil) {
        self.label = label
        self.description = description
        self.signature = signature
        self.body = body
    }
}

/// A click in the 3D view, in the terms of the mesh on screen. Valid only for that mesh.
public struct FacePick: Hashable, Sendable {
    /// Position in `part.faces()` of the build on screen. Always 0 for a plain mesh.
    public var face: Int
    /// The clicked point in millimetres, printer coordinates.
    public var point: [Double]?
    /// The outward surface normal at that point.
    public var normal: [Double]?

    public init(face: Int, point: [Double]? = nil, normal: [Double]? = nil) {
        self.face = face
        self.point = point
        self.normal = normal
    }
}

/// The current selection: the lasting reference, and where it is in the mesh on screen.
public struct Selection: Hashable, Sendable {
    public var reference: FaceReference
    /// The face's index in the mesh on screen, found again after every rebuild. `nil` when the
    /// face no longer exists, or for a point on a plain mesh.
    public var face: Int?

    public init(reference: FaceReference, face: Int?) {
        self.reference = reference
        self.face = face
    }
}

// MARK: where a model came from

/// Credit for an imported model, read from the file. A file carries no link to its page, so
/// `pageLink` is only ever what the user pasted.
public struct SourceAttribution: Codable, Hashable, Sendable {
    public var title: String?
    public var designer: String?
    /// The author of the print profile, who is not always the designer.
    public var profileAuthor: String?
    /// The licence exactly as the file names it, such as "Standard Digital File License".
    public var licence: String?
    public var pageLink: String?
    public var fileIDs: SourceFileIDs
    /// What the designer wrote about the model, as plain text.
    public var descriptionText: String?
    /// Plates and filaments, when the file was a project with print settings of its own.
    public var project: ProjectInfo?

    public init(
        title: String? = nil, designer: String? = nil, profileAuthor: String? = nil, licence: String? = nil,
        pageLink: String? = nil, fileIDs: SourceFileIDs = SourceFileIDs(), descriptionText: String? = nil,
        project: ProjectInfo? = nil
    ) {
        self.title = title
        self.designer = designer
        self.profileAuthor = profileAuthor
        self.licence = licence
        self.pageLink = pageLink
        self.fileIDs = fileIDs
        self.descriptionText = descriptionText
        self.project = project
    }

    /// The model's page as an address that may be opened, or `nil` if there is none.
    public var pageURL: URL? { pageLink.flatMap(Self.pageLink).flatMap(URL.init(string:)) }

    /// What is kept of a link the user pasted: a web page's address, or `nil` for anything else.
    ///
    /// The part after a `?` is dropped. A page does not need it, and in a download link it is a
    /// signature with the user's id in it, which is never stored. MakerWorld's file server has no
    /// pages, so an address on it is not taken at all.
    public static func pageLink(from pasted: String) -> String? {
        var text = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        if !text.contains("://") { text = "https://" + text }
        guard var link = URLComponents(string: text), ["http", "https"].contains(link.scheme?.lowercased()),
              let host = link.host?.lowercased(), host.contains("."), host != "bblmw.com", !host.hasSuffix(".bblmw.com") else { return nil }
        link.query = nil
        link.user = nil
        link.password = nil
        return link.string
    }
}

/// What a model's licence allows, as far as the app can tell from its name.
public struct LicenceTerms: Hashable, Sendable {
    public enum RemixSharing: String, Sendable {
        case allowed
        /// Allowed under the licence the model came with.
        case underTheSameLicence
        /// Only on MakerWorld itself, and nowhere else.
        case onlyOnMakerWorld
        case forbidden
        /// The file names no licence, or one the app does not know. Taken as "you may not".
        case unknown
    }

    /// Whether a changed version of the model may be shared.
    public var sharing: RemixSharing
    /// Whether the designer has to be named by whoever shares it. True as well when not known.
    public var requiresCredit: Bool
    /// Whether the model may be used to earn money. `nil` when not known.
    public var allowsCommercialUse: Bool?

    public init(sharing: RemixSharing, requiresCredit: Bool, allowsCommercialUse: Bool?) {
        self.sharing = sharing
        self.requiresCredit = requiresCredit
        self.allowsCommercialUse = allowsCommercialUse
    }

    public static let unknown = LicenceTerms(sharing: .unknown, requiresCredit: true, allowsCommercialUse: nil)

    /// Whether the user may pass a changed version on to others.
    public var allowsSharingRemix: Bool { sharing == .allowed || sharing == .underTheSameLicence }
}

/// Whose print settings an imported project is sliced with.
public enum ProjectSettings: String, Codable, Sendable {
    /// The project as its designer set it up, changing only the machine.
    case designers
    /// The shape alone, with the app's own settings.
    case apps
}

/// How an imported project that has not been changed is to be printed.
public struct ProjectPrint: Hashable, Sendable {
    /// Places where the designer added printer commands at a certain layer. The designer's
    /// settings bring them along, so the user is asked first.
    public var layerCommands: Int
    /// `nil` while the user has still to choose. Nothing is sliced until then.
    public var choice: ProjectSettings?

    public init(layerCommands: Int, choice: ProjectSettings?) {
        self.layerCommands = layerCommands
        self.choice = choice
    }
}

/// A filament slot of an imported project printed with its designer's settings, as the user can
/// change it: in another colour, or with another of their filaments. What is painted in the slot,
/// and every other setting, stays the designer's.
public struct ProjectSlot: Hashable, Sendable, Identifiable {
    /// Counted from 1, as the slicer counts filaments.
    public var slot: Int
    /// The designer's filament preset, as the project names it.
    public var filament: String
    /// The designer's colour, `#RRGGBB`, if the project gives one.
    public var designColour: String?
    public var choice: BodyChoice

    public init(slot: Int, filament: String, designColour: String? = nil, choice: BodyChoice = BodyChoice()) {
        self.slot = slot
        self.filament = filament
        self.designColour = designColour
        self.choice = choice
    }

    public var id: Int { slot }
    /// What it is printed in.
    public var colour: String? { choice.colour ?? designColour }
}

/// The plates of an imported project, and which of them the part is.
public struct PlateChoice: Hashable, Sendable {
    public var plates: [ProjectPlate]
    /// Counted from 1, as the slicer counts plates.
    public var current: Int

    public init(plates: [ProjectPlate], current: Int) {
        self.plates = plates
        self.current = current
    }
}

/// The ids a model file carries for its design and print profile. People's user ids are also in
/// such files and are deliberately not kept.
public struct SourceFileIDs: Codable, Hashable, Sendable {
    public var designModelID: String?
    public var designProfileID: String?

    public init(designModelID: String? = nil, designProfileID: String? = nil) {
        self.designModelID = designModelID
        self.designProfileID = designProfileID
    }
}
