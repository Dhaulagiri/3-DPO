import Foundation

/// Another saved design that is printed on the same bed as this one, in the same print file. The
/// document keeps what it needs to be printed, so the print still works where the other document is
/// not at hand. It is not edited here: its code, its conversation and its history stay in its own
/// document.
///
/// One print has one printer, plate, print quality and choice of supports, which are those of the
/// design whose document this is. What stays the added design's own is what it is printed in, by
/// body, and how many of it there are.
public struct AddedDesign: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    /// What it is called, which is its document's name when it was added.
    public var name: String
    /// How many of it are printed.
    public var count: Int
    /// Width, depth and height of one, in millimetres.
    public var size: [Double]
    /// What it is printed in, by its own slots. Filaments it shares with what else is on the bed
    /// are loaded once.
    public var filaments: [ProjectFilament]
    /// Its bodies, if it is in several colours, in the order of its mesh's own.
    public var bodies: [DesignBody]
    /// The credit and license of a model it was imported from, which go where it goes.
    public var source: SourceAttribution?
    /// The design it was taken from, by which its document is found again. `nil` if that document
    /// had never been saved with one.
    public var origin: UUID?
    /// Stands for the code and the colors it was taken with, to tell whether the original has
    /// changed since.
    public var madeFrom: String

    public init(
        id: UUID = UUID(), name: String, count: Int = 1, size: [Double], filaments: [ProjectFilament], bodies: [DesignBody] = [],
        source: SourceAttribution? = nil, origin: UUID? = nil, madeFrom: String = ""
    ) {
        self.id = id
        self.name = name
        self.count = count
        self.size = size
        self.filaments = filaments
        self.bodies = bodies
        self.source = source
        self.origin = origin
        self.madeFrom = madeFrom
    }

    /// The color a body is shown in, or the whole of it if it has no bodies: `#RRGGBB`, or `nil`
    /// for a filament without one.
    public func colour(ofBody body: Int?) -> String? {
        if let body, bodies.indices.contains(body) { return bodies[body].colour }
        return filaments.first?.colour
    }

    /// Whether its count and its size are ones that a design added in the app can have.
    public var isPrintable: Bool {
        (1...CopyPlacement.most).contains(count) && size.count == 3 && size.allSatisfy { $0.isFinite && $0 >= 0 }
    }

    /// "Lid", or "3 of Lid".
    public var countText: String { count == 1 ? name : "\(count) of \(name)" }

    /// File names of what the document keeps of one, under `PackageLayout.added(_:)`. They are what
    /// the toolkit reads when it slices, as `docs/worker-protocol.md` has it under "Pieces on one bed".
    public enum Kept {
        /// Its name and what it is printed in, as the toolkit reads it.
        public static let piece = "piece.json"
        /// The whole of a design in one filament.
        public static let stl = "part.stl"
        /// What the 3D view draws.
        public static let mesh = "view.pkvm"
        /// One body of a design in several colors, counted from 1.
        public static func body(_ number: Int) -> String { "body-\(number).stl" }
        /// Where the toolkit looks for that body, under the folder it is given.
        public static func bodyPath(_ number: Int) -> String { "bodies/\(number).stl" }
    }
}

/// What is asked about one added design when everything is laid out on the bed.
public struct PlacedWith: Hashable, Sendable {
    public var name: String
    public var size: [Double]
    public var copies: Int
    public var filaments: [ProjectFilament]

    public init(name: String, size: [Double], copies: Int, filaments: [ProjectFilament]) {
        self.name = name
        self.size = size
        self.copies = copies
        self.filaments = filaments
    }

    public init(_ added: AddedDesign) {
        self.init(name: added.name, size: added.size, copies: added.count, filaments: added.filaments)
    }
}

/// Where everything in a print with added designs stands on the bed.
public struct BedPlacement: Hashable, Sendable {
    /// The design itself and its copies.
    public var own: CopyPlacement
    /// Each added design, in the order asked. An offset is how far the middle of one of them stands
    /// from the middle of the design itself, in millimetres along x and y.
    public var others: [CopyPlacement]
    /// Why this cannot be printed as it is, in words for the user: something does not fit, or the
    /// filaments cannot be loaded together. `nil` if it can.
    public var problem: String?

    public init(own: CopyPlacement, others: [CopyPlacement], problem: String? = nil) {
        self.own = own
        self.others = others
        self.problem = problem
    }
}

/// An added design to slice with the design: the folder the app wrote what it keeps of it to.
public struct SlicedWith: Hashable, Sendable {
    public var folder: URL
    public var copies: Int

    public init(folder: URL, copies: Int) {
        self.folder = folder
        self.copies = copies
    }
}

/// An added design as a print file has it.
public struct PrintedOther: Codable, Hashable, Sendable {
    public var name: String
    public var copies: Int
    /// Which copy of the design it was, so that figures for an earlier one are not taken for this
    /// one's. The slicer does not say; the app notes it.
    public var id: AddedDesign.ID?

    public init(name: String, copies: Int, id: AddedDesign.ID? = nil) {
        self.name = name
        self.copies = copies
        self.id = id
    }
}

extension SourceAttribution {
    /// Who made the model and under what license, without what the file said about printing it:
    /// what goes with a design when it is printed with another.
    public var credit: SourceAttribution {
        SourceAttribution(title: title, designer: designer, profileAuthor: profileAuthor, licence: licence, pageLink: pageLink, fileIDs: fileIDs)
    }
}

/// One added design as the 3D view draws it: its mesh, where each of it stands, and its colors.
public struct StandingMesh: Equatable, Sendable {
    public var mesh: ViewportMesh
    /// How far the middle of each stands from the middle of the design itself, along x and y.
    public var offsets: [SIMD2<Float>]
    /// The color of each of its bodies, or of the whole of it as the one entry: `#RRGGBB`, `nil`
    /// where the filament has none.
    public var colours: [String?]
    /// It is drawn where its mesh has it, in the design's own coordinates, and marks something on the
    /// design: it does not stand on the bed and is not printed. `offsets` say nothing then.
    public var isMark: Bool

    /// Something drawn on the design itself.
    public static func mark(_ mesh: ViewportMesh, colour: String) -> StandingMesh {
        StandingMesh(mesh: mesh, offsets: [], colours: [colour], isMark: true)
    }

    public init(mesh: ViewportMesh, offsets: [SIMD2<Float>], colours: [String?], isMark: Bool = false) {
        self.isMark = isMark
        self.mesh = mesh
        self.offsets = offsets
        self.colours = colours
    }
}
