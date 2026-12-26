import Foundation

/// How a design is printed: quicker, finer or stronger. A `printer.toml` that does not say is standard,
/// which is the process it names, as it is. What the others are sliced with is the toolkit's to say
/// (`quality.py`).
public enum PrintQuality: String, Codable, Hashable, Sendable, CaseIterable {
    case draft, standard, fine, strong

    public var title: String { rawValue.capitalized }
}

/// What a print quality comes to on the design's printer.
public struct QualityOffer: Codable, Hashable, Sendable {
    public var quality: PrintQuality
    /// The height of a layer in millimetres.
    public var layer: Double
    public var walls: Int
    /// Percent.
    public var infill: Int
    /// Why the printer does not have it, and then the numbers say nothing. Empty if it does.
    public var problem: String

    public init(_ quality: PrintQuality, layer: Double = 0, walls: Int = 0, infill: Int = 0, problem: String = "") {
        self.quality = quality
        self.layer = layer
        self.walls = walls
        self.infill = infill
        self.problem = problem
    }

    private enum CodingKeys: String, CodingKey {
        case quality = "name", layer, walls, infill, problem
    }

    /// "0.12 mm layers, 2 walls, 15% infill". A layer's height is in millimetres whatever units the user
    /// reads, as it is on the printer and in Bambu Studio.
    public var details: String { "\(height) mm layers, \(rest)" }
    /// The same to be read aloud.
    public var spokenDetails: String { "\(height) millimeter layers, \(rest)" }

    private var height: String { layer.formatted(.number.precision(.fractionLength(2))) }
    private var rest: String { "\(walls) walls, \(infill)% infill" }
}
