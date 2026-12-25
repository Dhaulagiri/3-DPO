/// An upright side of a part, by the way it faces. A design can say which one is its front
/// (docs/worker-protocol.md, "The front"); the names of the others follow from that.
public enum PartSide: String, Codable, CaseIterable, Sendable {
    // In turn: each is on the right of someone who faces the one before.
    case minusY = "-Y", plusX = "+X", plusY = "+Y", minusX = "-X"

    /// The front of a part whose design does not say.
    public static let usualFront = PartSide.minusY

    /// Quarter turns from the usual front, counter-clockwise seen from above.
    public var quarterTurns: Int { Self.allCases.firstIndex(of: self)! }

    /// The sides of a part with this front.
    public var right: PartSide { turned(1) }
    public var back: PartSide { turned(2) }
    public var left: PartSide { turned(3) }

    private func turned(_ quarters: Int) -> PartSide { Self.allCases[(quarterTurns + quarters) % 4] }
}
