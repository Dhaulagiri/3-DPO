import Core
import Metal
import simd

extension ViewportMesh {
    var box: Box { Box(low: boundsMin, high: boundsMax) }

    func face(_ index: Int) -> Face? {
        if faces.indices.contains(index), faces[index].index == index { return faces[index] }
        return faces.first { $0.index == index }
    }

    func face(ofTriangle triangle: Int) -> Int? {
        faces.first { $0.triStart <= triangle && triangle < $0.triStart + $0.triCount }?.index
    }

    /// The triangles in runs of one body each, in order. One run for a part in one filament.
    var bodyRuns: [(triangles: Range<Int>, body: Int?)] {
        guard !bodies.isEmpty else { return [(0..<triangleCount, nil)] }
        var runs: [(triangles: Range<Int>, body: Int?)] = []
        for face in faces.sorted(by: { $0.triStart < $1.triStart }) where face.triCount > 0 {
            let end = face.triStart + face.triCount
            if let last = runs.last, last.body == face.body, last.triangles.upperBound == face.triStart {
                runs[runs.count - 1].triangles = last.triangles.lowerBound..<end
            } else {
                runs.append((face.triStart..<end, face.body))
            }
        }
        return runs
    }

    /// Faces a user can point at. A face that produced no triangles cannot be seen.
    var pickableFaces: [Face] { faces.filter { $0.triCount > 0 } }

    /// Calls `body` with the corners of each of the triangles, without copying the arrays.
    func forEachTriangle(in range: Range<Int>, _ body: (Int, SIMD3<Float>, SIMD3<Float>, SIMD3<Float>) -> Void) {
        withBytes(of: .indices) { indices in
            withBytes(of: .positions) { positions in
                func corner(_ slot: Int) -> SIMD3<Float> {
                    let at = Int(indices.loadUnaligned(fromByteOffset: slot * 4, as: UInt32.self)) * 12
                    return SIMD3(positions.loadUnaligned(fromByteOffset: at, as: Float.self),
                                 positions.loadUnaligned(fromByteOffset: at + 4, as: Float.self),
                                 positions.loadUnaligned(fromByteOffset: at + 8, as: Float.self))
                }
                for t in range { body(t, corner(3 * t), corner(3 * t + 1), corner(3 * t + 2)) }
            }
        }
    }

    func box(of face: Face) -> Box {
        var box = Box(low: SIMD3(repeating: .infinity), high: SIMD3(repeating: -.infinity))
        forEachTriangle(in: face.triStart..<face.triStart + face.triCount) { _, a, b, c in
            box.low = simd_min(box.low, simd_min(a, simd_min(b, c)))
            box.high = simd_max(box.high, simd_max(a, simd_max(b, c)))
        }
        return box
    }

    /// The pick for a face chosen without a click: the middle of its largest triangle,
    /// or no point if it has none.
    func representativePick(of face: Face) -> FacePick {
        var largest: Float = 0
        var point = SIMD3<Float>.zero, normal = SIMD3<Float>(0, 0, 1)
        forEachTriangle(in: face.triStart..<face.triStart + face.triCount) { _, a, b, c in
            let cross = simd_cross(b - a, c - a), size = simd_length(cross)
            if size > largest { largest = size; point = (a + b + c) / 3; normal = cross / size }
        }
        return largest > 0 ? FacePick(face: face.index, point: point, normal: normal) : FacePick(face: face.index)
    }

    /// The pick for a triangle found in the ID buffer: where the ray from the eye meets its plane.
    func pick(triangle: Int, eye: SIMD3<Float>, direction: SIMD3<Float>) -> FacePick? {
        guard let face = face(ofTriangle: triangle) else { return nil }
        var result: FacePick?
        forEachTriangle(in: triangle..<triangle + 1) { _, a, b, c in
            let cross = simd_cross(b - a, c - a), size = simd_length(cross)
            let normal = size > 0 ? cross / size : -direction
            let slope = simd_dot(normal, direction)
            // A triangle seen exactly edge-on has no crossing to speak of; its middle will do.
            let point = abs(slope) > 1e-5 ? eye + direction * (simd_dot(normal, a - eye) / slope) : (a + b + c) / 3
            result = FacePick(face: face, point: point, normal: normal)
        }
        return result
    }

    /// True edges as separate segments, two points each. Seams are left out, as CAD tools do, and
    /// so are the edges derived for a plain mesh, which only speckle an organic surface.
    var edgeSegments: [SIMD3<Float>] { edgeSegments { _ in true } }

    /// Those round one face.
    func edgeSegments(ofFace face: Int) -> [SIMD3<Float>] { edgeSegments { $0.faces.contains(face) } }

    private func edgeSegments(where isWanted: (Edge) -> Bool) -> [SIMD3<Float>] {
        guard isCAD else { return [] }
        let points = edgePoints
        var segments: [SIMD3<Float>] = []
        for edge in edges where !edge.seam && !edge.derived && edge.pointCount > 1 && isWanted(edge) {
            let kept = Self.thinned(points[edge.pointStart..<edge.pointStart + edge.pointCount])
            for (a, b) in zip(kept, kept.dropFirst()) { segments += [a, b] }
        }
        return segments
    }

    /// Leaves out the points of a polyline that lie within `tolerance` millimetres of the line
    /// without them. A fine tessellation splits curves far beyond what shows at any zoom, and every
    /// segment costs drawing time.
    static func thinned(_ points: ArraySlice<SIMD3<Float>>, tolerance: Float = 0.002) -> [SIMD3<Float>] {
        guard let first = points.first, let last = points.last, points.count > 2 else { return Array(points) }
        var kept = [first], anchor = points.startIndex
        for end in points.indices.dropFirst(2) {
            let a = points[anchor], along = points[end] - a, square = simd_length_squared(along)
            let strays = points[anchor + 1..<end].contains { point in
                let at = square > 0 ? min(max(simd_dot(point - a, along) / square, 0), 1) : 0
                return simd_distance(point, a + along * at) > tolerance
            }
            if strays { anchor = end - 1; kept.append(points[anchor]) }
        }
        return kept + [last]
    }
}

extension FacePick {
    init(face: Int, point: SIMD3<Float>, normal: SIMD3<Float>) {
        self.init(face: face, point: [point.x, point.y, point.z].map(Double.init),
                  normal: [normal.x, normal.y, normal.z].map(Double.init))
    }
}

/// One mesh on the GPU, with the grid of the bed it stands on.
struct MeshGeometry {
    let mesh: ViewportMesh
    let positions, normals, indices: MTLBuffer
    let edges: Lines
    let bodyRuns: [(triangles: Range<Int>, body: Int?)]
    /// How far each part that is drawn stands from where the mesh has it: the part itself, which is
    /// first, and its copies. They are all drawn from the same buffers.
    private(set) var places: [SIMD3<Float>] = [.zero]
    /// The other designs that stand on the bed beside the part. They are drawn, and are in the way
    /// of a click on what is behind them, but are never what is clicked.
    private(set) var others: [Beside] = []
    /// Everything that is printed: the part with its copies, and the other designs.
    private(set) var parts: Box
    /// All that is shown whole: the parts, and in the view of the layers what is printed round them.
    private(set) var whole: Box
    /// The lines of the sliced print, while its layers are shown.
    private(set) var layers: LayerGeometry?
    /// All that and the grid together, for the clipping planes.
    private(set) var scene: Box
    private(set) var grid: Lines
    /// Finer lines between the grid's, as graph paper has.
    private(set) var fineGrid: Lines
    let light = SoftLight()
    private let selected = SelectedFace()

    /// The lines round the selected face, kept until another one is selected.
    private final class SelectedFace {
        var face: Int?
        var lines: Lines?
    }

    func lines(round face: Int, device: MTLDevice) -> Lines {
        if selected.face == face, let lines = selected.lines { return lines }
        let lines = Lines(mesh.edgeSegments(ofFace: face), device: device)
        (selected.face, selected.lines) = (face, lines)
        return lines
    }

    /// Another object on the bed: its own buffers, drawn once for each place it stands at.
    struct Beside {
        let mesh: ViewportMesh
        let positions, normals, indices: MTLBuffer
        let edges: Lines
        let bodyRuns: [(triangles: Range<Int>, body: Int?)]
        /// How far each of it stands from where its mesh has it.
        var places: [SIMD3<Float>]
        /// The colour of each of its bodies, or of the whole of it as the one entry.
        var colours: [String?]
        /// It marks something on the part and is no object of its own.
        var isMark: Bool
    }

    struct Lines {
        var buffer: MTLBuffer?
        var count = 0

        init(_ points: [SIMD3<Float>], device: MTLDevice) {
            guard !points.isEmpty else { return }
            let floats = points.flatMap { [$0.x, $0.y, $0.z] }
            buffer = device.makeBuffer(bytes: floats, length: floats.count * 4)
            count = points.count / 2
        }
    }

    private static func buffer(_ name: ViewportMesh.BufferName, of mesh: ViewportMesh, device: MTLDevice) throws -> MTLBuffer {
        let buffer = mesh.withBytes(of: name) { bytes in
            // Metal refuses an empty buffer, and an empty mesh is not worth a special case.
            bytes.isEmpty ? device.makeBuffer(length: 4) : device.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count)
        }
        guard let buffer else { throw ViewportError.outOfMemory }
        return buffer
    }

    /// - Parameter before: What was shown until now. The other designs it had on the GPU are kept,
    ///   and not loaded again each time the part beside them is built anew, as it is all the while
    ///   one of its controls is moved.
    init(
        _ mesh: ViewportMesh, copies: [SIMD2<Float>] = [], others: [StandingMesh] = [], layers: LayerGeometry? = nil, gridSpacing: Double = 10,
        after before: MeshGeometry? = nil, device: MTLDevice
    ) throws {
        self.mesh = mesh
        self.others = before?.others ?? []
        bodyRuns = mesh.bodyRuns
        positions = try Self.buffer(.positions, of: mesh, device: device)
        normals = try Self.buffer(.normals, of: mesh, device: device)
        indices = try Self.buffer(.indices, of: mesh, device: device)
        edges = Lines(mesh.edgeSegments, device: device)
        (parts, whole, scene) = (mesh.box, mesh.box, mesh.box)
        (grid, fineGrid) = (Lines([], device: device), Lines([], device: device))
        try stand(copies: copies, others: others, layers: layers, gridSpacing: gridSpacing, device: device)
    }

    /// Puts the copies and the other designs where they stand now, with the grid under all of them.
    /// The part is not copied, and another design is loaded once however often it moves.
    mutating func stand(copies: [SIMD2<Float>], others standing: [StandingMesh], layers: LayerGeometry? = nil, gridSpacing: Double, device: MTLDevice) throws {
        places = [.zero] + copies.map { SIMD3($0, 0) }
        parts = places.reduce(mesh.box) { Box(low: simd_min($0.low, mesh.boundsMin + $1), high: simd_max($0.high, mesh.boundsMax + $1)) }
        let before = others
        others = try standing.map { other in
            // Its middle is so far from the part's middle, and it stands on the same bed.
            let centre = mesh.box.centre - other.mesh.box.centre
            let lift = mesh.boundsMin.z - other.mesh.boundsMin.z
            let places = other.isMark ? [.zero] : other.offsets.map { SIMD3(centre.x + $0.x, centre.y + $0.y, lift) }
            if var known = before.first(where: { $0.mesh == other.mesh }) {
                (known.places, known.colours, known.isMark) = (places, other.colours, other.isMark)
                return known
            }
            return Beside(
                mesh: other.mesh, positions: try Self.buffer(.positions, of: other.mesh, device: device),
                normals: try Self.buffer(.normals, of: other.mesh, device: device), indices: try Self.buffer(.indices, of: other.mesh, device: device),
                edges: Lines(other.mesh.edgeSegments, device: device), bodyRuns: other.mesh.bodyRuns, places: places, colours: other.colours, isMark: other.isMark)
        }
        // The sliced print is of all of them, so its middle is the middle of them all.
        for other in others where !other.isMark {
            for place in other.places {
                parts = Box(low: simd_min(parts.low, other.mesh.boundsMin + place), high: simd_max(parts.high, other.mesh.boundsMax + place))
            }
        }
        self.layers = layers
        let printed = layers?.box(under: parts) ?? parts
        whole = Box(low: simd_min(parts.low, printed.low), high: simd_max(parts.high, printed.high))
        let bed = Self.bedGrid(under: whole, spacing: Float(gridSpacing))
        grid = Lines(bed.points, device: device)
        // Quarters of an inch, halves of a centimetre.
        let step = Float(gridSpacing), parts: Float = gridSpacing > 20 ? 4 : 2
        let finer = Self.bedGrid(under: Box(low: bed.box.low + 2 * step / parts, high: bed.box.high - 2 * step / parts), spacing: step / parts)
        fineGrid = Lines(finer.points.map { SIMD3($0.x, $0.y, mesh.boundsMin.z) }, device: device)
        scene = Box(low: simd_min(whole.low, bed.box.low), high: simd_max(whole.high, bed.box.high))
    }

    /// A grid of squares `step` millimetres wide at the part's lowest point, two squares larger
    /// than its footprint.
    static func bedGrid(under box: Box, spacing step: Float) -> (points: [SIMD3<Float>], box: Box) {
        let low = (floor(box.low / step) - 2) * step, high = (ceil(box.high / step) + 2) * step
        let z = box.low.z
        var points: [SIMD3<Float>] = []
        for x in stride(from: low.x, through: high.x + 0.01, by: step) { points += [SIMD3(x, low.y, z), SIMD3(x, high.y, z)] }
        for y in stride(from: low.y, through: high.y + 0.01, by: step) { points += [SIMD3(low.x, y, z), SIMD3(high.x, y, z)] }
        return (points, Box(low: SIMD3(low.x, low.y, z), high: SIMD3(high.x, high.y, z)))
    }
}
