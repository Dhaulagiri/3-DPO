import Foundation

// An object cut into pieces that print separately and go back together with loose pegs. The design's
// code stays the whole object: where it is cut is a choice kept beside it. The toolkit makes the cuts,
// and `src/threedpo/split.py` says how it chooses them, the pegs, and the way up of each piece.

/// One flat cut, right through the object.
public struct SplitCut: Codable, Hashable, Sendable {
    /// What it cuts across: a cut along x is between the left and the right.
    public var axis: SizeSide
    /// Where, in millimetres in the design's own coordinates.
    public var at: Double

    public init(_ axis: SizeSide, at: Double) {
        self.axis = axis
        self.at = at
    }
}

/// How tightly the pegs fit in their holes.
public enum PegFit: String, Codable, Hashable, Sendable, CaseIterable {
    case tight, normal, loose
}

/// That an object is split, and how: what the document keeps.
public struct SplitChoice: Codable, Hashable, Sendable {
    /// As the toolkit has them.
    public static let mostCuts = 12, mostPieces = 24
    /// Each piece can take a bed of its own, and the pegs one more.
    public static let mostBeds = 2 * mostPieces
    /// Two cuts are never closer than this, nor a cut to an end of the object, in millimetres.
    public static let least = 5.0

    /// In order along x, then y, then z.
    public var cuts: [SplitCut]
    public var pegs: PegFit

    public init(cuts: [SplitCut], pegs: PegFit = .normal) {
        self.cuts = cuts.sorted { ($0.axis.index, $0.at) < ($1.axis.index, $1.at) }
        self.pegs = pegs
    }

    /// Whether the app could have made this choice. Whether an object can be cut like this only the
    /// toolkit can say.
    public var isPossible: Bool {
        guard (1...Self.mostCuts).contains(cuts.count), Set(cuts).count == cuts.count, cuts.allSatisfy({ $0.at.isFinite && abs($0.at) <= 100_000 }) else { return false }
        // At least so many pieces come of them.
        return SizeSide.allCases.map { side in cuts.count { $0.axis == side } + 1 }.reduce(1, *) <= Self.mostPieces
    }
}

/// A change to where an object is cut, asked for in its window.
public enum SplitChange: Hashable, Sendable {
    /// Splits it where 3-DPO chooses: the fewest cuts that make every piece fit the printer. Of an
    /// object that is split already the cuts are chosen again.
    case chooseCuts
    /// Moves a cut, by its place in `SplitChoice.cuts`, to so many millimetres.
    case move(Int, to: Double)
    /// Cuts the longest piece along this side in two.
    case add(SizeSide)
    case remove(Int)
    case pegs(PegFit)
    /// Prints it in one piece again.
    case stop
}

/// The object cut as it was asked for: what the toolkit made, and where it all stands.
public struct SplitLayout: Equatable, Sendable {
    public struct Piece: Equatable, Sendable, Identifiable {
        /// From 1.
        public var number: Int
        /// Where it is in the object, going by its front: "left", "left, top".
        public var name: String
        /// As it stands on the bed, in millimetres.
        public var size: [Double]
        public var volume: Double
        /// It stands on a cut face, and not the way up it is in the object.
        public var turned: Bool
        /// From 1.
        public var bed: Int
        /// The middle of it on that bed.
        public var place: SIMD2<Float>
        public var checks: [Check]
        /// As it stands on the bed, with its middle over the origin.
        public var mesh: ViewportMesh
        /// The color of each of its bodies, or of the whole of it as the one entry.
        public var colours: [String?]

        public var id: Int { number }

        public init(
            number: Int, name: String, size: [Double], volume: Double = 0, turned: Bool = false, bed: Int = 1, place: SIMD2<Float> = .zero,
            checks: [Check] = [], mesh: ViewportMesh, colours: [String?] = [nil]
        ) {
            self.number = number
            self.name = name
            self.size = size
            self.volume = volume
            self.turned = turned
            self.bed = bed
            self.place = place
            self.checks = checks
            self.mesh = mesh
            self.colours = colours
        }
    }

    /// The pegs of one size.
    public struct Peg: Equatable, Sendable {
        /// In millimetres.
        public var across: Double
        public var bed: Int
        /// The middle of each on that bed.
        public var places: [SIMD2<Float>]
        public var mesh: ViewportMesh
        public var colours: [String?]

        public init(across: Double, bed: Int, places: [SIMD2<Float>], mesh: ViewportMesh, colours: [String?] = [nil]) {
            self.across = across
            self.bed = bed
            self.places = places
            self.mesh = mesh
            self.colours = colours
        }
    }

    /// Where two pieces meet.
    public struct Joint: Equatable, Sendable {
        /// The two pieces' numbers.
        public var pieces: [Int]
        /// How far across each of its pegs is, in millimetres. Empty where there is no room for one.
        public var pegs: [Double]

        public init(pieces: [Int], pegs: [Double]) {
            self.pieces = pieces
            self.pegs = pegs
        }
    }

    /// As they were made, in the order of `SplitChoice.cuts`.
    public var cuts: [SplitCut]
    /// The least and the greatest corner of the object, in the design's own coordinates.
    public var low, high: [Double]
    /// The gap on each side of a peg, in millimetres.
    public var clearance: Double
    public var pieces: [Piece]
    public var pegs: [Peg]
    public var joints: [Joint]
    /// How many beds it takes. Each is a print of its own.
    public var beds: Int
    /// Why it cannot be printed like this, in words for the user. `nil` if it can.
    public var problem: String?
    /// What to know before printing it or putting it together.
    public var notes: [String]
    /// A thin band around the object for each cut, in the design's own coordinates.
    public var bands: [ViewportMesh]

    public init(
        cuts: [SplitCut], low: [Double], high: [Double], clearance: Double = 0.15, pieces: [Piece], pegs: [Peg] = [], joints: [Joint] = [],
        beds: Int, problem: String? = nil, notes: [String] = [], bands: [ViewportMesh] = []
    ) {
        self.cuts = cuts
        self.low = low
        self.high = high
        self.clearance = clearance
        self.pieces = pieces
        self.pegs = pegs
        self.joints = joints
        self.beds = beds
        self.problem = problem
        self.notes = notes
        self.bands = bands
    }

    /// How far a cut is from the left, the front or the bottom of the object.
    public func distance(of cut: SplitCut) -> Double { cut.at - low[cut.axis.index] }

    public func pieces(onBed bed: Int) -> [Piece] { pieces.filter { $0.bed == bed } }

    public func pegCount(onBed bed: Int) -> Int { pegs.filter { $0.bed == bed }.map(\.places.count).reduce(0, +) }

    /// Everything that stands on one bed, as the 3D view draws it: one of the pieces, and the rest
    /// beside it. `nil` for a bed there is not.
    public func standing(onBed bed: Int) -> (mesh: ViewportMesh, colours: [String?], others: [StandingMesh])? {
        var all = pieces(onBed: bed).map { (mesh: $0.mesh, colours: $0.colours, places: [$0.place]) }
        all += pegs.filter { $0.bed == bed }.map { ($0.mesh, $0.colours, $0.places) }
        guard let first = all.first, let middle = first.places.first else { return nil }
        // A bed of pegs alone has more of the first beside it.
        all[0].places.removeFirst()
        let others = all.filter { !$0.places.isEmpty }.map { thing in StandingMesh(mesh: thing.mesh, offsets: thing.places.map { $0 - middle }, colours: thing.colours) }
        return (first.mesh, first.colours, others)
    }

    /// Where a cut along a side would go: the middle of the longest stretch between two cuts or a cut
    /// and an end. `nil` if there is no room for one, or it could make too many pieces.
    public func placeForCut(along side: SizeSide) -> SplitCut? {
        let edges = [low[side.index]] + cuts.filter { $0.axis == side }.map(\.at).sorted() + [high[side.index]]
        guard let (from, to) = zip(edges, edges.dropFirst()).max(by: { $0.1 - $0.0 < $1.1 - $1.0 }), to - from >= 2 * SplitChoice.least else { return nil }
        let cut = SplitCut(side, at: (((from + to) / 2) * 100).rounded() / 100)
        return SplitChoice(cuts: cuts + [cut]).isPossible ? cut : nil
    }
}

/// One of the beds a split object is printed on, once it has been sliced. Each is a print of its own.
public struct BedPrint: Hashable, Sendable, Identifiable {
    /// From 1.
    public var bed: Int
    public var file: PrintFile
    public var id: Int { bed }

    public init(bed: Int, file: PrintFile) {
        self.bed = bed
        self.file = file
    }
}

extension Check {
    /// What the toolkit calls the check that an object is no bigger than the printer can print.
    public static let fitsPrinter = "fits printer"
}

extension [Check] {
    /// Whether nothing is wrong with the object but that it is too big for the printer, which
    /// splitting it can help.
    public var failOnlyOnSize: Bool {
        let failed = filter { $0.status == .fail }
        return !failed.isEmpty && failed.allSatisfy { $0.name == Check.fitsPrinter }
    }
}

extension SliceSummary {
    /// Several prints taken together, such as the beds of a split object: the time and the filament
    /// of all of them. `nil` for none.
    public static func total(of prints: [SliceSummary]) -> SliceSummary? {
        guard var total = prints.first else { return nil }
        for print in prints.dropFirst() {
            total.seconds += print.seconds
            total.grams += print.grams
            total.metres += print.metres
            total.layers += print.layers
            if !print.warning.isEmpty, !total.warning.contains(print.warning) { total.warning += (total.warning.isEmpty ? "" : "\n") + print.warning }
            total.filamentChanges = sum(total.filamentChanges, print.filamentChanges)
            total.wastedGrams = sum(total.wastedGrams, print.wastedGrams)
            total.changeSeconds = sum(total.changeSeconds, print.changeSeconds)
            for used in print.filaments {
                // Each bed numbers its own slots.
                guard let index = total.filaments.firstIndex(where: { $0.name == used.name && $0.colour == used.colour }) else {
                    var added = used
                    added.slot = (total.filaments.map(\.slot).max() ?? 0) + 1
                    total.filaments.append(added)
                    continue
                }
                total.filaments[index].grams += used.grams
                total.filaments[index].metres += used.metres
                total.filaments[index].wastedGrams = sum(total.filaments[index].wastedGrams, used.wastedGrams)
            }
        }
        total.copies = 1
        total.others = nil
        total.beds = prints.count
        return total
    }

    private static func sum<Number: AdditiveArithmetic>(_ a: Number?, _ b: Number?) -> Number? { a.flatMap { a in b.map { a + $0 } } }
}
