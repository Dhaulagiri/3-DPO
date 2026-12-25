import AppKit
import Core
import simd
@testable import Viewport

/// Clicks every face of a CAD part and compares the answer with the ray caster. For each face it
/// takes the middles of its eight roomiest triangles and the first of 14 camera angles that shows
/// one, as the prototype's harness did. Used by the picking test on the coarse plate and by the
/// benchmark on the full one.
@MainActor
struct PickingCheck {
    var clicked = 0
    /// Clicks that returned the face the point was taken from.
    var asAimed = 0
    /// Clicks that returned the face at the centre of the clicked pixel, by the ray caster.
    var asDrawn = 0
    var wrong: [String] = []
    /// Largest distance between a reported point and the ray caster's, in millimetres.
    var worstPoint: Float = 0
    var milliseconds: [Double] = []

    /// Azimuth and elevation: around the part from above and below, then from each side.
    static let angles: [(Float, Float)] = {
        var angles: [(Float, Float)] = []
        for elevation in [Float(0.55), -0.55] {
            for quarter in 0..<4 { angles.append((Float(quarter) * .pi / 2 + .pi / 4, elevation)) }
        }
        angles += [(0.3, 1.5), (0.3, -1.5)]
        for quarter in 0..<4 { angles.append((Float(quarter) * .pi / 2, 0.05)) }
        return angles
    }()

    init(_ surface: ViewportSurface) {
        let mesh = surface.mesh!, rays = Raycaster(mesh)
        var waiting = mesh.pickableFaces.map { (face: $0.index, points: Self.roomiestPoints(mesh, $0)) }
        let pixel = 1 / surface.convertToBacking(NSSize(width: 1, height: 1)).width
        for (azimuth, elevation) in Self.angles {
            surface.camera.azimuth = azimuth
            surface.camera.elevation = elevation
            surface.fit()
            let eye = surface.camera.eye
            waiting.removeAll { target in
                for (point, normal) in target.points {
                    let toEye = eye - point, distance = simd_length(toEye)
                    guard simd_dot(normal, toEye) > 0, rays.hit(from: eye, -toEye / distance, limit: distance * (1 - 1e-4)) == nil,
                          let at = surface.project(point), surface.bounds.insetBy(dx: 3, dy: 3).contains(at) else { continue }

                    let start = ContinuousClock.now
                    let pick = surface.pick(at: at)
                    milliseconds.append((ContinuousClock.now - start) / .milliseconds(1))

                    let centre = CGPoint(x: (floor(at.x / pixel) + 0.5) * pixel, y: (floor(at.y / pixel) + 0.5) * pixel)
                    let clip = SIMD2(Float(centre.x / surface.bounds.width), Float(centre.y / surface.bounds.height)) * 2 - 1
                    let direction = surface.camera.direction(through: clip, lens: surface.lens)
                    let hit = rays.hit(from: eye, direction)
                    let drawn = hit.flatMap { mesh.face(ofTriangle: $0.triangle) }

                    clicked += 1
                    if pick?.face == target.face { asAimed += 1 }
                    if pick?.face == drawn {
                        asDrawn += 1
                        if let p = pick?.point, let hit {
                            let truth = eye + direction * hit.distance
                            worstPoint = max(worstPoint, simd_distance(SIMD3(Float(p[0]), Float(p[1]), Float(p[2])), truth))
                        }
                    } else {
                        wrong.append("face \(target.face) from \(azimuth), \(elevation): got \(pick.map { "\($0.face)" } ?? "nothing"), drawn \(drawn.map { "\($0)" } ?? "nothing")")
                    }
                    return true
                }
                return false
            }
        }
    }

    private static func roomiestPoints(_ mesh: ViewportMesh, _ face: ViewportMesh.Face) -> [(SIMD3<Float>, SIMD3<Float>)] {
        var found: [(room: Float, point: SIMD3<Float>, normal: SIMD3<Float>)] = []
        mesh.forEachTriangle(in: face.triStart..<face.triStart + face.triCount) { _, a, b, c in
            let la = simd_distance(b, c), lb = simd_distance(c, a), lc = simd_distance(a, b)
            let cross = simd_cross(b - a, c - a), size = simd_length(cross), around = la + lb + lc
            if size > 0 { found.append((size / around, (la * a + lb * b + lc * c) / around, cross / size)) }
        }
        return found.sorted { $0.room > $1.room }.prefix(8).map { ($0.point, $0.normal) }
    }
}
