import Foundation

// Pins: notes at spots on the part, sent to the agent together as one request. A pin is a point on
// a face and not the whole face, which is what `Selection` is. It belongs to the part it was put
// on: once the part has been built again the user puts new ones.

/// A numbered spot on the part, and what the user wants there. `PinList` makes and numbers them.
public struct Pin: Hashable, Sendable, Identifiable {
    /// The longest a note can be, in characters.
    public static let longestNote = 300

    /// From 1. It is what the pin shows, and what the user and the agent call it.
    public let number: Int
    /// As typed, cut at `longestNote`.
    public fileprivate(set) var note: String
    /// The face it is on, in the mesh on screen when it was placed. Always 0 for a plain mesh.
    public fileprivate(set) var face: Int
    /// Where, in millimetres, in the design's own coordinates.
    public fileprivate(set) var point: [Double]
    /// The way the surface of the mesh faces there.
    public fileprivate(set) var normal: [Double]?

    public var id: Int { number }
    public var pick: FacePick { FacePick(face: face, point: point, normal: normal) }

    /// The note in one line, as it is sent and stored. Empty if there is none.
    public var line: String { note.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
}

/// The pins of one request, numbered 1, 2, 3 in the order they were placed. A pin keeps its number
/// for as long as it is there, and the number of one that was taken away is not given to another: the
/// user may have written "pin 3" somewhere. This is the one place that keeps to the limits: it never
/// holds more than `most` pins or a note that is too long.
public struct PinList: Hashable, Sendable, RandomAccessCollection {
    /// The most pins a request can have.
    public static let most = 12

    private var pins: [Pin] = []
    /// The highest number given so far. An empty list starts again from 1.
    private var last = 0

    public init() {}

    public var startIndex: Int { pins.startIndex }
    public var endIndex: Int { pins.endIndex }
    public subscript(index: Int) -> Pin { pins[index] }

    public var isFull: Bool { pins.count >= Self.most }

    /// The number the next pin gets.
    public var nextNumber: Int { last + 1 }

    /// The pin with this number, if it is there.
    public func pin(_ number: Int) -> Pin? { index(of: number).map { pins[$0] } }

    /// The pins that these words name by number, "pin 2" or "pins 2 and 3", and that were taken away.
    public func removed(namedIn words: String) -> [Int] {
        var named: Set<Int> = []
        for match in words.matches(of: /(?i)\bpins?\s+(\d{1,3}(?:(?:\s*,\s*(?:and\s+|or\s+)?|\s*&\s*|\s+and\s+|\s+or\s+)\d{1,3})*)\b/) {
            named.formUnion(match.1.matches(of: /\d+/).compactMap { Int($0.output) })
        }
        return named.filter { $0 >= 1 && $0 <= last && pin($0) == nil }.sorted()
    }

    /// Puts a pin where the user clicked and returns its number. `nil` if there are `most`
    /// already, or if the click does not say where on the face it was.
    @discardableResult
    public mutating func add(_ pick: FacePick, note: String = "") -> Int? {
        guard !isFull, let point = pick.point, point.count == 3 else { return nil }
        last += 1
        pins.append(Pin(number: last, note: Self.cut(note), face: pick.face, point: point, normal: pick.normal))
        return last
    }

    /// Moves a pin to another spot. It keeps its number and its note.
    public mutating func move(_ number: Int, to pick: FacePick) {
        guard let index = index(of: number), let point = pick.point, point.count == 3 else { return }
        (pins[index].face, pins[index].point, pins[index].normal) = (pick.face, point, pick.normal)
    }

    public mutating func setNote(_ note: String, of number: Int) {
        guard let index = index(of: number) else { return }
        pins[index].note = Self.cut(note)
    }

    /// Takes a pin away. The others keep their numbers.
    public mutating func remove(_ number: Int) {
        guard let index = index(of: number) else { return }
        pins.remove(at: index)
        if pins.isEmpty { last = 0 }
    }

    private func index(of number: Int) -> Int? { pins.firstIndex { $0.number == number } }

    private static func cut(_ note: String) -> String { String(note.prefix(Pin.longestNote)) }
}

/// What the engine says about a spot: enough to tell the agent, and to show the pin again later.
public struct SpotReference: Hashable, Sendable {
    /// The face it is on, in a few words: "Flat face facing +Z".
    public var label: String
    /// What the agent is told about the spot, as lines that begin "- ". In millimetres.
    public var description: String
    /// The point of the face itself that is nearest to the click.
    public var point: [Double]
    public var normal: [Double]?
    /// Identifies the face, or the point on a plain mesh.
    public var signature: FaceSignature

    public init(label: String, description: String, point: [Double], normal: [Double]? = nil, signature: FaceSignature) {
        self.label = label
        self.description = description
        self.point = point
        self.normal = normal
        self.signature = signature
    }
}

/// The pins of a request that was sent, kept with it in the conversation so that they can be shown
/// again on the part they were put on.
public struct PinnedRequest: Codable, Hashable, Sendable {
    /// The iteration the pins are on. `nil` if there was none yet.
    public var iteration: UUID?
    public var pins: [SentPin]

    public init(iteration: UUID?, pins: [SentPin]) {
        self.iteration = iteration
        self.pins = pins
    }
}

/// One pin as it was sent.
public struct SentPin: Codable, Hashable, Sendable, Identifiable {
    public var number: Int
    /// Empty if the user wrote none.
    public var note: String
    /// In millimetres, in the design's own coordinates.
    public var point: [Double]
    public var normal: [Double]?
    /// The face it is on, in a few words, and what identifies that face. `nil` if the request was
    /// never sent, because the engine did not find the spot.
    public var label: String?
    public var signature: FaceSignature?

    public var id: Int { number }

    public init(number: Int, note: String, point: [Double], normal: [Double]? = nil, label: String? = nil, signature: FaceSignature? = nil) {
        self.number = number
        self.note = note
        self.point = point
        self.normal = normal
        self.label = label
        self.signature = signature
    }

    /// A pin as it was placed, before the engine has been asked about it.
    public init(_ pin: Pin) {
        self.init(number: pin.number, note: pin.line, point: pin.point, normal: pin.normal)
    }

    /// The same once the engine has said what is there.
    public init(_ pin: Pin, at spot: SpotReference) {
        self.init(number: pin.number, note: pin.line, point: spot.point, normal: spot.normal, label: spot.label, signature: spot.signature)
    }
}
