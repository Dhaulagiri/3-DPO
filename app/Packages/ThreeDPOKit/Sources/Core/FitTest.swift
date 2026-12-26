import Foundation

// A small print that tries one fit of a design at several clearances before the whole design is
// printed. It is beside the design and never becomes part of it: no iteration, and its own print file.

/// A fit test piece made of the design as it is now, sliced and ready to be handed to Bambu Connect.
public struct FitTest: Hashable, Sendable {
    /// The parameter it tries, such as `LID_CLEARANCE`.
    public var parameter: String
    /// The clearance of each piece on the strip in millimetres, tightest first. The first has one
    /// raised dot, the next two, and so on.
    public var clearances: [Double]
    /// What to do with it once it is printed, in the words of whoever wrote it.
    public var how: String
    /// Bounding box in millimetres: x, y, z.
    public var size: [Double]
    /// Never the design's own: its file and its name both say what it is.
    public var printFile: PrintFile
    /// A small picture, and the same in dark.
    public var picture: Data?
    public var darkPicture: Data?

    public init(
        parameter: String, clearances: [Double], how: String, size: [Double], printFile: PrintFile, picture: Data? = nil, darkPicture: Data? = nil
    ) {
        self.parameter = parameter
        self.clearances = clearances
        self.how = how
        self.size = size
        self.printFile = printFile
        self.picture = picture
        self.darkPicture = darkPicture
    }

    /// The script beside `part.py` that says where the design's fit is, as the toolkit names it.
    public static let script = "fit_test.py"
    /// A test piece that prints for longer is hardly worth printing first.
    public static let longSeconds = 30.0 * 60

    /// What the test piece of a design is called, in Bambu Connect as well.
    public static func name(for design: String) -> String { "\(design) fit test piece" }

    /// The clearance to put in the middle of the next strip when every piece on one was too tight, so
    /// that it starts just past the loosest. The toolkit's strips have five pieces, 0.05 mm apart, or
    /// 0.1 mm from 0.5 mm up (`fittest.py`, `steps`).
    public static func middle(looserThan clearances: [Double]) -> Double? {
        clearances.last.map { rounded($0 + 0.15) }
    }

    /// The same when every piece was too loose. `nil` if no gap at all was among them: there is
    /// nothing tighter to try.
    public static func middle(tighterThan clearances: [Double]) -> Double? {
        guard let tightest = clearances.first, tightest > 0 else { return nil }
        let wide = rounded(tightest - 0.3)
        return wide >= 0.5 ? wide : max(rounded(tightest - 0.15), 0)
    }

    private static func rounded(_ value: Double) -> Double { (value * 1000).rounded() / 1000 }
}

extension Parameter {
    /// Whether it is the gap between two parts that go together: a length whose name ends in
    /// `CLEARANCE`, as the agent's instructions have it.
    public var isClearance: Bool {
        name.wholeMatch(of: /([A-Z0-9_]*_)?CLEARANCE/) != nil && (unit == nil || unit == "mm") && value.number != nil
    }
}

extension DesignState {
    /// The gaps in the design that a fit test piece can try. None in an imported model, which has no
    /// code to make a small one from.
    public var clearances: [Parameter] { isPlainMesh ? [] : parameters.filter(\.isClearance) }
}

/// A fit test piece as it was handed to Bambu Connect, and what the user then said of it. Whether it
/// was printed is not known.
public struct SentFitTest: Codable, Hashable, Sendable {
    public enum Answer: Codable, Hashable, Sendable {
        /// The piece at this place in `clearances` fits.
        case fits(Int)
        case allTooTight, allTooLoose
    }

    public var print: SentPrint
    public var parameter: String
    /// As in `FitTest`.
    public var clearances: [Double]
    public var answer: Answer?

    public init(print: SentPrint, parameter: String, clearances: [Double], answer: Answer? = nil) {
        self.print = print
        self.parameter = parameter
        self.clearances = clearances
        self.answer = answer
    }

    /// What an answer says about a clearance that was tried. `nil` if there is no such piece. When all
    /// are too tight, even the loosest is, and that says the most.
    public func result(of answer: Answer) -> FitResult? {
        switch answer {
        case .fits(let place): clearances.indices.contains(place) ? FitResult(.fits, clearance: clearances[place]) : nil
        case .allTooTight: clearances.last.map { FitResult(.tooTight, clearance: $0) }
        case .allTooLoose: clearances.first.map { FitResult(.tooLoose, clearance: $0) }
        }
    }

    /// The clearance to put in the middle of another strip after this answer, if one would help.
    public var nextMiddle: Double? {
        switch answer {
        case .allTooTight: FitTest.middle(looserThan: clearances)
        case .allTooLoose: FitTest.middle(tighterThan: clearances)
        case .fits, nil: nil
        }
    }
}
