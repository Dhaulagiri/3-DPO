import Foundation
import simd

/// A tessellated part as the 3D view draws it: triangles grouped by CAD face, plus the true
/// edges. This is the `.pkvm` file, version 1, laid out as in docs/worker-protocol.md:
///
///     0    4  magic "PKVM"
///     4    4  u32 version, 1
///     8    4  u32 H, byte length of the JSON header (padded with spaces to a multiple of 4)
///     12   H  JSON header, UTF-8
///     12+H …  positions, normals, indices, edgePoints; each offset in `buffers` counts from here
///
/// Little-endian throughout. Millimetres, Z up, as on the printer.
///
/// **Face ids.** Face *i* is the *i*-th element of `part.faces()` in build123d's own order, and
/// its triangles are the contiguous range `indices[triStart ..< triStart + triCount]`. Vertices
/// are never shared between faces. A plain mesh has no CAD faces: it is one face 0 covering
/// every triangle, and so one pick target.
///
/// **Bodies.** A design in several colours names its bodies in the header, and each face says which
/// one it is on. Nothing in the file says so for any other part.
///
/// **The front.** A design that says which side is its front has that side in the header.
public struct ViewportMesh: Sendable, Equatable {
    /// What a body is called, and the colour it is printed in, `#RRGGBB`, if it has one.
    public struct Body: Codable, Hashable, Sendable {
        public var label: String
        public var colour: String?

        public init(label: String, colour: String?) {
            self.label = label
            self.colour = colour
        }
    }

    public struct Face: Codable, Hashable, Sendable {
        public var index: Int
        /// First triangle of the face. Its first index is `indices[3 * triStart]`.
        public var triStart: Int
        public var triCount: Int
        /// The build123d geometry type in lower case: `plane`, `cylinder`, `cone`, `torus`,
        /// `bspline`…, or `mesh` for the single face of a plain mesh.
        public var type: String
        /// Square millimetres.
        public var area: Double
        /// Position in `bodies`.
        public var body: Int?

        public init(index: Int, triStart: Int, triCount: Int, type: String, area: Double, body: Int? = nil) {
            self.index = index
            self.triStart = triStart
            self.triCount = triCount
            self.type = type
            self.area = area
            self.body = body
        }
    }

    public struct Edge: Hashable, Sendable {
        public var index: Int
        /// The edge is the polyline `edgePoints[pointStart ..< pointStart + pointCount]`.
        public var pointStart: Int
        public var pointCount: Int
        /// The faces on either side.
        public var faces: [Int]
        /// The closing seam of a periodic face, such as a cylinder's. Not drawn.
        public var seam: Bool
        /// A tangent edge, such as the boundary of a fillet.
        public var smooth: Bool
        /// Worked out from the triangles of a plain mesh, not a true edge.
        public var derived: Bool

        public init(index: Int, pointStart: Int, pointCount: Int, faces: [Int] = [], seam: Bool = false, smooth: Bool = false, derived: Bool = false) {
            self.index = index
            self.pointStart = pointStart
            self.pointCount = pointCount
            self.faces = faces
            self.seam = seam
            self.smooth = smooth
            self.derived = derived
        }
    }

    public enum FormatError: Error, Equatable {
        case notAMesh
        case unsupportedVersion(Int)
        case truncated
        case inconsistent(String)
    }

    public static let magic = Data("PKVM".utf8)
    public static let version = 1
    public static let fileExtension = "pkvm"

    /// True for a build123d part, false for a plain mesh.
    public let isCAD: Bool
    public let faces: [Face]
    public let edges: [Edge]
    /// The bodies of a design in several colours. Otherwise empty.
    public let bodies: [Body]
    /// The side the design says is its front. `nil` if it does not say.
    public let front: PartSide?
    public let vertexCount: Int
    public let triangleCount: Int
    public let edgePointCount: Int
    public let boundsMin: SIMD3<Float>
    public let boundsMax: SIMD3<Float>
    /// The whole file. Storing a mesh in a document is writing these bytes.
    public let data: Data

    private let blobStart: Int
    private let buffers: [String: Buffer]

    // MARK: reading

    /// The file may come from a design's own code or from someone else's document, so nothing it
    /// says is trusted: whatever reads the arrays afterwards relies on what is checked here.
    public init(data: Data) throws {
        let data = data.startIndex == 0 ? data : Data(data)
        guard data.count >= 12, data.prefix(4) == Self.magic else { throw FormatError.notAMesh }
        let version = Int(data.uint32(at: 4))
        guard version == Self.version else { throw FormatError.unsupportedVersion(version) }
        let headerLength = Int(data.uint32(at: 8))
        guard data.count >= 12 + headerLength else { throw FormatError.truncated }
        let header: Header
        do {
            header = try JSONDecoder().decode(Header.self, from: data.subdata(in: 12..<12 + headerLength))
        } catch {
            throw FormatError.inconsistent("header: \(error)")
        }
        let blobStart = 12 + headerLength
        let wanted = [
            ("positions", header.vertexCount), ("normals", header.vertexCount),
            ("indices", header.triangleCount), ("edgePoints", header.edgePointCount),
        ]
        // Twelve bytes each: three floats, or three indices.
        for (name, count) in wanted {
            guard let buffer = header.buffers[name] else { throw FormatError.inconsistent("no \(name) buffer") }
            guard buffer.byteLength % 12 == 0, buffer.byteLength / 12 == count else {
                throw FormatError.inconsistent("\(name) has \(buffer.byteLength) bytes, expected 12 for each of \(count)")
            }
            guard Self.fits(buffer.offset, buffer.byteLength, within: data.count - blobStart) else { throw FormatError.truncated }
        }
        for face in header.faces {
            guard face.index >= 0, Int32(exactly: face.index) != nil else { throw FormatError.inconsistent("no face can be number \(face.index)") }
            guard Self.fits(face.triStart, face.triCount, within: header.triangleCount) else {
                throw FormatError.inconsistent("face \(face.index) runs past the triangles")
            }
        }
        for face in header.faces {
            guard let body = face.body else { continue }
            guard header.bodies?.indices.contains(body) == true else { throw FormatError.inconsistent("face \(face.index) is on no body") }
        }
        for edge in header.edges where !Self.fits(edge.pointStart, edge.pointCount, within: header.edgePointCount) {
            throw FormatError.inconsistent("edge \(edge.index) runs past the edge points")
        }
        guard header.bounds.count == 2, header.bounds.allSatisfy({ $0.count == 3 }) else {
            throw FormatError.inconsistent("bounds")
        }
        self.data = data
        self.blobStart = blobStart
        self.buffers = header.buffers
        isCAD = header.cad
        faces = header.faces
        bodies = header.bodies ?? []
        front = header.front
        edges = header.edges.map {
            Edge(index: $0.index, pointStart: $0.pointStart, pointCount: $0.pointCount, faces: $0.faces ?? [],
                 seam: $0.seam ?? false, smooth: $0.smooth ?? false, derived: $0.derived ?? false)
        }
        vertexCount = header.vertexCount
        triangleCount = header.triangleCount
        edgePointCount = header.edgePointCount
        boundsMin = SIMD3(header.bounds[0].map(Float.init))
        boundsMax = SIMD3(header.bounds[1].map(Float.init))
        let highest = withBytes(of: .indices) { bytes in
            stride(from: 0, to: bytes.count, by: 4).reduce(into: UInt32(0)) { highest, at in
                highest = max(highest, UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: UInt32.self)))
            }
        }
        guard triangleCount == 0 || Int(highest) < vertexCount else {
            throw FormatError.inconsistent("a triangle uses vertex \(highest) of \(vertexCount)")
        }
    }

    /// Whether `start ..< start + count` lies in `0 ..< limit`, for numbers too large to add as well.
    private static func fits(_ start: Int, _ count: Int, within limit: Int) -> Bool {
        start >= 0 && count >= 0 && start <= limit && count <= limit - start
    }

    /// Reads a copy. The file is not mapped, because the worker can still write to it, and what a
    /// mapping shows after that is up to the system.
    public init(contentsOf url: URL) throws {
        try self.init(data: try Data(contentsOf: url))
    }

    // MARK: the arrays

    /// Three floats per vertex.
    public var positions: [SIMD3<Float>] { vectors("positions") }
    /// Three floats per vertex, unit length, pointing out of the solid.
    public var normals: [SIMD3<Float>] { vectors("normals") }
    /// Three per triangle, wound counter-clockwise seen from outside.
    public var indices: [UInt32] { array("indices") }
    public var edgePoints: [SIMD3<Float>] { vectors("edgePoints") }

    /// The CAD face of every triangle: the value the 3D view writes into its ID buffer.
    public var faceOfTriangle: [Int32] {
        var result = [Int32](repeating: -1, count: triangleCount)
        for face in faces {
            for triangle in face.triStart..<face.triStart + face.triCount { result[triangle] = Int32(face.index) }
        }
        return result
    }

    /// The raw bytes of one buffer, for copying straight to the GPU.
    public func withBytes<R>(of buffer: BufferName, _ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R {
        let range = byteRange(buffer.rawValue)
        return try data.withUnsafeBytes { try body(UnsafeRawBufferPointer(rebasing: $0[range])) }
    }

    public enum BufferName: String, Sendable {
        case positions, normals, indices, edgePoints
    }

    private func byteRange(_ name: String) -> Range<Int> {
        let buffer = buffers[name]!
        return blobStart + buffer.offset..<blobStart + buffer.offset + buffer.byteLength
    }

    private func array<T: BitwiseCopyable>(_ name: String) -> [T] {
        let range = byteRange(name)
        let count = range.count / MemoryLayout<T>.stride
        return [T](unsafeUninitializedCapacity: count) { target, initialized in
            data.copyBytes(to: UnsafeMutableRawBufferPointer(target), from: range)
            initialized = count
        }
    }

    private func vectors(_ name: String) -> [SIMD3<Float>] {
        let floats: [Float] = array(name)
        return stride(from: 0, to: floats.count, by: 3).map { SIMD3(floats[$0], floats[$0 + 1], floats[$0 + 2]) }
    }

    // MARK: writing

    /// Builds a mesh from arrays, producing the same bytes the Python writer would.
    public init(
        positions: [SIMD3<Float>], normals: [SIMD3<Float>], indices: [UInt32], faces: [Face],
        edgePoints: [SIMD3<Float>] = [], edges: [Edge] = [], bodies: [Body] = [], front: PartSide? = nil, isCAD: Bool
    ) throws {
        guard positions.count == normals.count else { throw FormatError.inconsistent("one normal per vertex") }
        guard indices.count % 3 == 0 else { throw FormatError.inconsistent("three indices per triangle") }
        func bytes(_ vectors: [SIMD3<Float>]) -> Data {
            var floats: [Float] = []
            floats.reserveCapacity(vectors.count * 3)
            for vector in vectors { floats.append(contentsOf: [vector.x, vector.y, vector.z]) }
            return floats.withUnsafeBytes { Data($0) }
        }
        let blobs = [
            ("positions", bytes(positions)), ("normals", bytes(normals)),
            ("indices", indices.withUnsafeBytes { Data($0) }), ("edgePoints", bytes(edgePoints)),
        ]
        var buffers: [String: Buffer] = [:]
        var offset = 0
        for (name, blob) in blobs {
            buffers[name] = Buffer(offset: offset, byteLength: blob.count)
            offset += blob.count
        }
        let low = positions.reduce(positions.first ?? .zero) { simd_min($0, $1) }
        let high = positions.reduce(positions.first ?? .zero) { simd_max($0, $1) }
        let header = Header(
            cad: isCAD, faces: faces,
            edges: edges.map {
                Header.Edge(index: $0.index, pointStart: $0.pointStart, pointCount: $0.pointCount, faces: $0.faces,
                            seam: $0.seam, smooth: $0.smooth, derived: $0.derived ? true : nil)
            },
            vertexCount: positions.count, triangleCount: indices.count / 3, edgePointCount: edgePoints.count,
            buffers: buffers,
            bounds: [[low.x, low.y, low.z].map(Double.init), [high.x, high.y, high.z].map(Double.init)],
            units: "mm", bodies: bodies.isEmpty ? nil : bodies, front: front)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var headerData = try encoder.encode(header)
        headerData.append(contentsOf: [UInt8](repeating: 0x20, count: (4 - headerData.count % 4) % 4))
        var file = Self.magic
        file.append(uint32: UInt32(Self.version))
        file.append(uint32: UInt32(headerData.count))
        file.append(headerData)
        for (_, blob) in blobs { file.append(blob) }
        try self.init(data: file)
    }

    public static func == (a: ViewportMesh, b: ViewportMesh) -> Bool { a.data == b.data }

    // MARK: the header

    private struct Buffer: Codable, Sendable {
        var offset: Int
        var byteLength: Int
    }

    private struct Header: Codable {
        struct Edge: Codable {
            var index: Int
            var pointStart: Int
            var pointCount: Int
            var faces: [Int]?
            var seam: Bool?
            var smooth: Bool?
            var derived: Bool?
        }

        var cad: Bool
        var faces: [Face]
        var edges: [Edge]
        var vertexCount: Int
        var triangleCount: Int
        var edgePointCount: Int
        var buffers: [String: Buffer]
        var bounds: [[Double]]
        var units: String?
        var bodies: [Body]?
        var front: PartSide?
    }
}

private extension Data {
    func uint32(at offset: Int) -> UInt32 {
        withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }

    mutating func append(uint32 value: UInt32) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
