import Foundation
import simd

/// What a sliced file prints, layer by layer: every line of filament in the order it is printed.
/// This is the `.pklr` file, version 1, laid out as in docs/worker-protocol.md:
///
///     0    4  magic "PKLR"
///     4    4  u32 version, 1
///     8    4  u32 H, byte length of the JSON header (padded with spaces to a multiple of 4)
///     12   H  JSON header, UTF-8
///     12+H …  16 bytes for each line
///
/// Little-endian throughout. Millimetres, with the corner of the bed at zero and Z up.
public struct PrintLayers: Sendable, Equatable {
    public struct Layer: Codable, Hashable, Sendable {
        /// How high its top is above the bed.
        public var z: Double
        /// Its lines are `start ..< start + count`.
        public var start: Int
        public var count: Int
        /// The 1-based slots of the filaments that are changed to while it prints, in order.
        public var changes: [Int]
        /// The printer stops here and waits for the person.
        public var pause: Bool
        /// Some of it is a support.
        public var supports: Bool

        public init(z: Double, start: Int = 0, count: Int = 0, changes: [Int] = [], pause: Bool = false, supports: Bool = false) {
            self.z = z
            self.start = start
            self.count = count
            self.changes = changes
            self.pause = pause
            self.supports = supports
        }
    }

    /// What a line is part of. The numbers are the file's.
    public enum Kind: UInt8, CaseIterable, Sendable {
        /// An outside wall, the rest of the outside, and what is inside: inner walls and infill.
        case wall, surface, inside
        case support, tower, brim
    }

    /// One line of filament.
    public struct Line: Hashable, Sendable {
        public var from, to: SIMD2<Float>
        public var layer: Int
        public var width, height: Float
        public var kind: Kind
        public var filament: Int

        public init(from: SIMD2<Float>, to: SIMD2<Float>, layer: Int, width: Float = 0.42, height: Float = 0.2, kind: Kind = .wall, filament: Int = 1) {
            self.from = from
            self.to = to
            self.layer = layer
            self.width = width
            self.height = height
            self.kind = kind
            self.filament = filament
        }
    }

    /// A rectangle on the bed.
    public struct Area: Hashable, Sendable {
        public var low, high: SIMD2<Float>
        public var centre: SIMD2<Float> { (low + high) / 2 }

        public init(low: SIMD2<Float>, high: SIMD2<Float>) {
            self.low = low
            self.high = high
        }
    }

    public enum FormatError: Error, Equatable {
        case notLayers
        case unsupportedVersion(Int)
        case truncated
        case inconsistent(String)
    }

    public static let magic = Data("PKLR".utf8)
    public static let version = 1
    public static let fileExtension = "pklr"
    public static let bytesPerLine = 16
    /// The most lines and layers the toolkit sends. More is not shown.
    public static let mostLines = 2_000_000
    public static let mostLayers = 20_000
    /// Farther from the corner of the bed than any printer reaches.
    private static let furthest = 2000.0

    public let layers: [Layer]
    public let lineCount: Int
    /// A line's ends are written as whole numbers of `unit` from here.
    public let origin: SIMD2<Float>
    public let unit: Float
    /// Everything that is printed, supports and prime tower included.
    public let bounds: Area
    /// The object and its copies alone, as their outside walls go.
    public let object: Area
    /// The slots of the filaments that are printed, in order.
    public let filaments: [Int]
    public let kinds: Set<Kind>
    /// The inner walls and infill are here only for every so many layers: 1 unless there was too much to draw.
    public let insideEvery: Int
    /// And the same for everything.
    public let layersEvery: Int
    /// The whole file.
    public let data: Data
    private let linesStart: Int
    /// Two of them are the same only if they were read together: comparing millions of lines
    /// each time the window is brought up to date would be slow.
    private let id = UUID()

    // MARK: reading

    /// The file comes from the toolkit, which read it out of someone else's. What is drawn from it
    /// relies on what is checked here.
    public init(data: Data) throws {
        let data = data.startIndex == 0 ? data : Data(data)
        func number(at offset: Int) -> Int {
            Int(data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) })
        }
        guard data.count >= 12, data.prefix(4) == Self.magic else { throw FormatError.notLayers }
        guard number(at: 4) == Self.version else { throw FormatError.unsupportedVersion(number(at: 4)) }
        let start = 12 + number(at: 8)
        guard data.count >= start else { throw FormatError.truncated }
        let header: Header
        do {
            header = try JSONDecoder().decode(Header.self, from: data.subdata(in: 12..<start))
        } catch {
            throw FormatError.inconsistent("header: \(error)")
        }
        guard (1...Self.mostLines).contains(header.lineCount), (1...Self.mostLayers).contains(header.layers.count) else {
            throw FormatError.inconsistent("\(header.lineCount) lines in \(header.layers.count) layers")
        }
        guard data.count - start == header.lineCount * Self.bytesPerLine else { throw FormatError.truncated }
        func isOnBed(_ value: Double) -> Bool { abs(value) <= Self.furthest }
        func point(_ values: [Double]) throws -> SIMD2<Float> {
            guard values.count == 2, values.allSatisfy(isOnBed) else { throw FormatError.inconsistent("a place off the bed") }
            return SIMD2(Float(values[0]), Float(values[1]))
        }
        func area(_ values: [[Double]]) throws -> Area {
            guard values.count == 2 else { throw FormatError.inconsistent("an area") }
            let area = Area(low: try point(values[0]), high: try point(values[1]))
            guard area.low.x <= area.high.x, area.low.y <= area.high.y else { throw FormatError.inconsistent("an area") }
            return area
        }
        guard header.unit > 0, header.unit * 65535 <= Self.furthest, header.insideEvery >= 1, header.layersEvery >= 1 else {
            throw FormatError.inconsistent("a scale")
        }
        let slots = 1...64
        guard header.filaments.allSatisfy(slots.contains) else { throw FormatError.inconsistent("a filament") }
        var next = 0
        for (index, layer) in header.layers.enumerated() {
            guard layer.start == next, layer.count >= 0, layer.count <= header.lineCount - next else {
                throw FormatError.inconsistent("layer \(index) runs past the lines")
            }
            guard layer.z >= 0, isOnBed(layer.z), layer.changes.allSatisfy(slots.contains) else { throw FormatError.inconsistent("layer \(index)") }
            next += layer.count
        }
        guard next == header.lineCount else { throw FormatError.inconsistent("lines in no layer") }
        try data.withUnsafeBytes { bytes in
            for (index, layer) in header.layers.enumerated() {
                for line in layer.start..<layer.start + layer.count {
                    let at = start + line * Self.bytesPerLine
                    guard Int(UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: at + 8, as: UInt16.self))) == index,
                          bytes[at + 14] < Kind.allCases.count, slots.contains(Int(bytes[at + 15])) else {
                        throw FormatError.inconsistent("line \(line)")
                    }
                }
            }
        }
        self.data = data
        linesStart = start
        layers = header.layers
        lineCount = header.lineCount
        origin = try point(header.origin)
        unit = Float(header.unit)
        bounds = try area(header.bounds)
        object = try area(header.object)
        filaments = header.filaments
        kinds = Set(header.kinds.compactMap(Kind.init))
        insideEvery = header.insideEvery
        layersEvery = header.layersEvery
    }

    /// Reads a copy, not a mapping, as `ViewportMesh` does.
    public init(contentsOf url: URL) throws { try self.init(data: try Data(contentsOf: url)) }

    /// The bytes of the lines, for copying straight to the GPU.
    public func withLineBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R {
        try data.withUnsafeBytes { try body(UnsafeRawBufferPointer(rebasing: $0[linesStart...])) }
    }

    // MARK: reading a layer

    /// The height of the print once a layer is done, counting from 0.
    public func height(through layer: Int) -> Double { layers[layer].z }
    public func thickness(of layer: Int) -> Double { layers[layer].z - (layer > 0 ? layers[layer - 1].z : 0) }

    /// How many lines are printed once a layer is done.
    public func lines(through layer: Int) -> Int { layers[layer].start + layers[layer].count }

    /// True for one that has had some or all of it left out, because there was too much to draw.
    public var isSimplified: Bool { insideEvery > 1 || layersEvery > 1 }

    public static func == (a: PrintLayers, b: PrintLayers) -> Bool { a.id == b.id }

    // MARK: writing

    /// Builds one from its lines, which are in the order of their layers, as the toolkit's writer
    /// does. For tests and stand-ins.
    public init(layers: [Layer], lines: [Line], insideEvery: Int = 1, layersEvery: Int = 1) throws {
        guard !lines.isEmpty, zip(lines, lines.dropFirst()).allSatisfy({ $0.layer <= $1.layer }),
              lines.allSatisfy({ layers.indices.contains($0.layer) }) else { throw FormatError.inconsistent("lines out of order") }
        func area(_ lines: [Line], reach: Float) -> Area {
            lines.reduce(Area(low: SIMD2(repeating: .infinity), high: SIMD2(repeating: -.infinity))) {
                let half = $1.width * reach
                return Area(low: simd_min($0.low, simd_min($1.from, $1.to) - half), high: simd_max($0.high, simd_max($1.from, $1.to) + half))
            }
        }
        let bounds = area(lines, reach: 0), walls = lines.filter { $0.kind == .wall }
        let object = area(walls.isEmpty ? lines : walls, reach: 0.5)
        let unit = max((bounds.high - bounds.low).max(), 1) / 65535
        var (written, bytes) = (layers, Data(capacity: lines.count * Self.bytesPerLine))
        for index in written.indices { (written[index].start, written[index].count) = (0, 0) }
        func append(_ value: Float) { withUnsafeBytes(of: UInt16(min(max(value.rounded(), 0), 65535)).littleEndian) { bytes.append(contentsOf: $0) } }
        for line in lines {
            written[line.layer].count += 1
            if line.kind == .support { written[line.layer].supports = true }
            for end in [line.from, line.to] {
                let at = (end - bounds.low) / unit
                append(at.x)
                append(at.y)
            }
            for value in [Float(line.layer), line.width * 1000, line.height * 1000] { append(value) }
            bytes.append(contentsOf: [line.kind.rawValue, UInt8(line.filament)])
        }
        for index in written.indices.dropFirst() { written[index].start = written[index - 1].start + written[index - 1].count }
        func pair(_ point: SIMD2<Float>) -> [Double] { [Double(point.x), Double(point.y)] }
        let header = Header(
            layers: written, origin: pair(bounds.low), unit: Double(unit), lineCount: lines.count, bounds: [pair(bounds.low), pair(bounds.high)],
            object: [pair(object.low), pair(object.high)], filaments: Set(lines.map(\.filament)).sorted(),
            kinds: Set(lines.map(\.kind.rawValue)).sorted(), insideEvery: insideEvery, layersEvery: layersEvery)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var text = try encoder.encode(header)
        text.append(contentsOf: [UInt8](repeating: 0x20, count: (4 - text.count % 4) % 4))
        var file = Self.magic
        for number in [UInt32(Self.version), UInt32(text.count)] { withUnsafeBytes(of: number.littleEndian) { file.append(contentsOf: $0) } }
        try self.init(data: file + text + bytes)
    }

    // MARK: the header

    private struct Header: Codable {
        var layers: [Layer]
        var origin: [Double]
        var unit: Double
        var lineCount: Int
        var bounds: [[Double]]
        var object: [[Double]]
        var filaments: [Int]
        var kinds: [UInt8]
        var insideEvery: Int
        var layersEvery: Int
    }
}

/// The layers of the current print file, which are read only when they are asked for.
public enum LayersReading: Equatable, Sendable {
    case reading
    case ready(PrintLayers)
    /// Why they cannot be shown, in words for the person.
    case failed(String)

    public var layers: PrintLayers? { if case .ready(let layers) = self { layers } else { nil } }
}
