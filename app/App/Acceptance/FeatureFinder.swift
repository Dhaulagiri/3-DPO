import Core
import Foundation
import simd

/// A feature of a tray that an acceptance run asks to have changed, and how to find it again.
struct TrayFeature {
    enum Kind: String { case divider, floor }

    var kind: Kind
    /// The face to click, by its place in the part as it is built now.
    var face: Int
    /// 0, 1 or 2: the direction the feature's thickness is measured in.
    var axis: Int
    /// A point on the face. A line through it along `axis` goes through the feature.
    var point: SIMD3<Float>
    /// Millimetres.
    var thickness: Float

    var request: String {
        switch kind {
        case .divider: "Make this divider 1 mm thicker. Keep the outer size of the tray as it is."
        case .floor: "Raise the floor of this compartment by 1 mm, so that the floor is thicker. Keep the outer size of the tray as it is."
        }
    }

    /// The best thing to ask about in a tray whose shape is not known beforehand: the largest
    /// divider, or the largest compartment's floor if there is none that can be told for sure.
    ///
    /// A divider is a flat upright face with material behind it and, a few millimetres further
    /// back, another that faces the other way, both well inside the outline. An outer wall has one
    /// side on the outline.
    static func best(in mesh: ViewportMesh) -> TrayFeature? {
        let flat = flatFaces(of: mesh)
        var best: (feature: TrayFeature, area: Float)?
        for front in flat where front.axis != 2 && front.facesUp {
            for back in flat where back.axis == front.axis && !back.facesUp {
                let axis = front.axis, thickness = front.level - back.level
                guard (0.3...8).contains(thickness), back.level - mesh.boundsMin[axis] > 4, mesh.boundsMax[axis] - front.level > 4 else { continue }
                let small = front.area < back.area ? front : back, large = front.area < back.area ? back : front
                // The point asked about has to have the other side behind it.
                let covered = (0..<3).allSatisfy { $0 == axis || (large.low[$0]...large.high[$0]).contains(small.point[$0]) }
                guard covered, small.area > best?.area ?? 0 else { continue }
                best = (TrayFeature(kind: .divider, face: small.index, axis: axis, point: small.point, thickness: thickness), small.area)
            }
        }
        if let best { return best.feature }
        let floors = flat.filter { $0.axis == 2 && $0.facesUp && (0.3...8).contains($0.level - mesh.boundsMin.z) && $0.level < mesh.boundsMax.z - 4 }
        return floors.max { $0.area < $1.area }.map {
            TrayFeature(kind: .floor, face: $0.index, axis: 2, point: $0.point, thickness: $0.level - mesh.boundsMin.z)
        }
    }

    /// A flat face that looks along one of the axes.
    private struct Flat {
        var index: Int
        var axis: Int
        /// Whether it looks towards the larger numbers.
        var facesUp: Bool
        /// Where it is along the axis.
        var level: Float
        var area: Float
        var low: SIMD3<Float>
        var high: SIMD3<Float>
        /// The middle of its largest triangle, which is on the face whatever its outline.
        var point: SIMD3<Float>
    }

    private static func flatFaces(of mesh: ViewportMesh) -> [Flat] {
        let positions = mesh.positions, indices = mesh.indices
        return mesh.faces.compactMap { face in
            guard face.type == "plane", face.triCount > 0 else { return nil }
            var low = SIMD3<Float>(repeating: .infinity), high = -low
            var largest: Float = 0, point = SIMD3<Float>.zero, normal = SIMD3<Float>.zero
            for triangle in face.triStart..<face.triStart + face.triCount {
                let corners = (0..<3).map { positions[Int(indices[3 * triangle + $0])] }
                for corner in corners { low = simd_min(low, corner); high = simd_max(high, corner) }
                let cross = simd_cross(corners[1] - corners[0], corners[2] - corners[0]), size = simd_length(cross)
                if size > largest { (largest, point, normal) = (size, (corners[0] + corners[1] + corners[2]) / 3, cross / size) }
            }
            guard let axis = (0..<3).first(where: { abs(normal[$0]) > 0.999 }) else { return nil }
            return Flat(index: face.index, axis: axis, facesUp: normal[axis] > 0, level: point[axis], area: Float(face.area), low: low, high: high, point: point)
        }
    }
}
