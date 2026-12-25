import Core
import CoreGraphics
import simd

/// The views CAD tools offer by name.
public enum StandardView: String, CaseIterable, Sendable {
    case top, front, right, isometric

    /// - Parameter front: The side the part's design marks as its front. The views go by it, and
    ///   from the top it is at the bottom of the picture.
    func angles(front: PartSide? = nil) -> (azimuth: Float, elevation: Float) {
        let ahead = -.pi / 2 + Float((front ?? .usualFront).quarterTurns) * .pi / 2
        return switch self {
        case .top: (ahead, .pi / 2)
        case .front: (ahead, 0)
        case .right: (ahead + .pi / 2, 0)
        case .isometric: (ahead + .pi / 4, atan(1 / Float(2).squareRoot()))
        }
    }
}

/// An axis-aligned box in millimetres.
struct Box: Equatable {
    var low: SIMD3<Float>
    var high: SIMD3<Float>

    var centre: SIMD3<Float> { (low + high) / 2 }
    var radius: Float { simd_length(high - low) / 2 }
    var corners: [SIMD3<Float>] {
        (0..<8).map { SIMD3($0 & 1 == 0 ? low.x : high.x, $0 & 2 == 0 ? low.y : high.y, $0 & 4 == 0 ? low.z : high.z) }
    }
}

/// How the camera's picture lies on the view: the view's size, and the margins covered by a
/// toolbar or an inspector. The part is centred in what is left.
struct Lens: Equatable {
    var width: Float
    var height: Float
    var top: Float = 0
    var left: Float = 0
    var bottom: Float = 0
    var right: Float = 0

    static let halfTangent: Float = tan(15 * .pi / 180)

    /// Half the width and height of the whole view, one unit in front of the eye.
    var halfExtent: SIMD2<Float> { SIMD2(Self.halfTangent * width / height, Self.halfTangent) }
    /// The same for the uncovered part. If next to nothing is uncovered, the whole view counts.
    var visibleHalfExtent: SIMD2<Float> {
        let w = width - left - right, h = height - top - bottom
        return w > 10 && h > 10 ? halfExtent * SIMD2(w / width, h / height) : halfExtent
    }
    /// The middle of the uncovered part, in clip space.
    var centre: SIMD2<Float> { SIMD2((left - right) / width, (bottom - top) / height) }

    /// Where a point of the part lands in the view, from its lower left, or `nil` if it is behind the eye.
    func project(_ point: SIMD3<Float>, from camera: OrbitCamera) -> CGPoint? {
        let p = projection(near: 1, far: 2) * camera.viewMatrix * SIMD4(point, 1)
        guard p.w > 0 else { return nil }
        return CGPoint(x: CGFloat(p.x / p.w + 1) / 2 * CGFloat(width), y: CGFloat(p.y / p.w + 1) / 2 * CGFloat(height))
    }

    /// Right-handed perspective into Metal's clip space, where z runs from 0 to 1.
    func projection(near n: Float, far f: Float) -> simd_float4x4 {
        let half = halfExtent, c = centre
        return simd_float4x4(columns: (
            SIMD4(1 / half.x, 0, 0, 0), SIMD4(0, 1 / half.y, 0, 0),
            SIMD4(-c.x, -c.y, f / (n - f), -1), SIMD4(0, 0, n * f / (n - f), 0)))
    }
}

/// A turntable camera around a target, Z up as on the printer.
struct OrbitCamera: Equatable {
    var target: SIMD3<Float> = .zero
    var distance: Float = 100
    /// Radians around +Z, from +X.
    var azimuth: Float = StandardView.isometric.angles().azimuth
    /// Radians above the bed.
    var elevation: Float = StandardView.isometric.angles().elevation

    /// The camera's axes. Worked out from the angles, so that looking straight down is not a
    /// special case.
    var right: SIMD3<Float> { SIMD3(-sin(azimuth), cos(azimuth), 0) }
    var back: SIMD3<Float> { SIMD3(cos(elevation) * cos(azimuth), cos(elevation) * sin(azimuth), sin(elevation)) }
    var up: SIMD3<Float> { simd_cross(back, right) }
    var eye: SIMD3<Float> { target + distance * back }

    var viewMatrix: simd_float4x4 {
        let r = right, u = up, b = back, e = eye
        return simd_float4x4(columns: (
            SIMD4(r.x, u.x, b.x, 0), SIMD4(r.y, u.y, b.y, 0), SIMD4(r.z, u.z, b.z, 0),
            SIMD4(-simd_dot(r, e), -simd_dot(u, e), -simd_dot(b, e), 1)))
    }

    /// Clipping distances that take in `scene` however far the camera has zoomed.
    func clipping(_ scene: Box) -> (near: Float, far: Float) {
        let toCentre = simd_length(scene.centre - eye), radius = scene.radius * 1.01
        let near = max(distance * 0.01, toCentre - radius)
        return (near, max(near * 2, toCentre + radius))
    }

    /// The direction from the eye through a point of the view given in clip space (−1 to 1).
    func direction(through point: SIMD2<Float>, lens: Lens) -> SIMD3<Float> {
        let offset = (point - lens.centre) * lens.halfExtent
        return simd_normalize(right * offset.x + up * offset.y - back)
    }

    mutating func look(_ view: StandardView, front: PartSide? = nil) {
        (azimuth, elevation) = view.angles(front: front)
    }

    /// Turns to where a part is first seen from: a marked front from a little above and to one
    /// side, as docs/worker-protocol.md has it, and any other part from its corner.
    mutating func lookAsOpened(front: PartSide?) {
        look(front == nil ? .isometric : .front, front: front)
        guard front != nil else { return }
        azimuth += 20 * .pi / 180
        elevation = 20 * .pi / 180
    }

    /// Moves so that `box` just fits the uncovered part of the view from the current angle.
    mutating func frame(_ box: Box, lens: Lens) {
        target = box.centre
        let half = lens.visibleHalfExtent, r = right, u = up, b = back
        let needed = box.corners.map { corner in
            let p = corner - box.centre
            return simd_dot(p, b) + max(abs(simd_dot(p, r)) / half.x, abs(simd_dot(p, u)) / half.y)
        }
        distance = max(needed.max()! * 1.1, 0.01)
    }

    /// `dx` and `dy` in points, y down.
    mutating func orbit(dx: Float, dy: Float) {
        azimuth = (azimuth - dx * 0.01).remainder(dividingBy: 2 * .pi)
        elevation = min(max(elevation + dy * 0.01, -.pi / 2), .pi / 2)
    }

    /// `dx` and `dy` in points, y down. The target follows the pointer.
    mutating func pan(dx: Float, dy: Float, lens: Lens) {
        let perPoint = 2 * distance * Lens.halfTangent / lens.height
        target += (up * dy - right * dx) * perPoint
    }

    /// Multiplies the distance, stopping before the part of `radius` fills or leaves the view.
    /// A camera already past a limit, after a mesh of another size arrived, is not pulled back.
    mutating func zoom(_ factor: Float, radius: Float) {
        let wanted = distance * factor
        distance = factor < 1 ? max(wanted, min(distance, radius * 0.05)) : min(wanted, max(distance, radius * 40))
    }
}
