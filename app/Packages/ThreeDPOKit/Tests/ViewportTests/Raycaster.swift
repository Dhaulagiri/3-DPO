import Core
import simd
@testable import Viewport

/// A CPU ray caster over a bounding-volume tree, from the 3D view's prototype. It shares nothing
/// with the renderer, which makes it the independent answer the picking test compares with.
final class Raycaster {
    private struct Node { var box: Box; var start: Int; var count: Int; var right: Int }
    private var nodes: [Node] = []
    private var order: [Int]
    private var corner: [SIMD3<Float>] = [], edge1: [SIMD3<Float>] = [], edge2: [SIMD3<Float>] = []

    init(_ mesh: ViewportMesh) {
        order = Array(0..<mesh.triangleCount)
        var centres: [SIMD3<Float>] = []
        mesh.forEachTriangle(in: 0..<mesh.triangleCount) { _, a, b, c in
            corner.append(a); edge1.append(b - a); edge2.append(c - a); centres.append((a + b + c) / 3)
        }
        if !order.isEmpty { build(0..<order.count, centres) }
    }

    private func build(_ range: Range<Int>, _ centres: [SIMD3<Float>]) {
        let empty = Box(low: SIMD3(repeating: .infinity), high: SIMD3(repeating: -.infinity))
        var box = empty, spread = empty
        for i in range {
            let t = order[i], a = corner[t], b = a + edge1[t], c = a + edge2[t]
            box = Box(low: simd_min(box.low, simd_min(a, simd_min(b, c))), high: simd_max(box.high, simd_max(a, simd_max(b, c))))
            spread = Box(low: simd_min(spread.low, centres[t]), high: simd_max(spread.high, centres[t]))
        }
        let index = nodes.count
        nodes.append(Node(box: box, start: range.lowerBound, count: range.count, right: -1))
        guard range.count > 4 else { return }
        let extent = spread.high - spread.low
        let axis = extent.x > extent.y ? (extent.x > extent.z ? 0 : 2) : (extent.y > extent.z ? 1 : 2)
        order[range].sort { centres[$0][axis] < centres[$1][axis] }
        let middle = (range.lowerBound + range.upperBound) / 2
        nodes[index].count = 0
        build(range.lowerBound..<middle, centres)
        nodes[index].right = nodes.count
        build(middle..<range.upperBound, centres)
    }

    /// The nearest triangle along a ray, no further than `limit`.
    func hit(from origin: SIMD3<Float>, _ direction: SIMD3<Float>, limit: Float = .infinity) -> (triangle: Int, distance: Float)? {
        guard !nodes.isEmpty else { return nil }
        let inverse = 1 / direction
        var best: (Int, Float)?
        var nearest = limit
        var stack = [0]
        while let n = stack.popLast() {
            let node = nodes[n]
            let a = (node.box.low - origin) * inverse, b = (node.box.high - origin) * inverse
            let enter = simd_reduce_max(simd_min(a, b)), leave = simd_reduce_min(simd_max(a, b))
            if leave < max(enter, 0) || enter > nearest { continue }
            if node.count == 0 { stack.append(n + 1); stack.append(node.right); continue }
            for i in node.start..<node.start + node.count {
                let t = order[i]
                let p = simd_cross(direction, edge2[t]), determinant = simd_dot(edge1[t], p)
                if abs(determinant) < 1e-12 { continue }
                let s = origin - corner[t], u = simd_dot(s, p) / determinant
                if u < 0 || u > 1 { continue }
                let q = simd_cross(s, edge1[t]), v = simd_dot(direction, q) / determinant
                if v < 0 || u + v > 1 { continue }
                let distance = simd_dot(edge2[t], q) / determinant
                if distance > 1e-6, distance < nearest { nearest = distance; best = (t, distance) }
            }
        }
        return best
    }
}
