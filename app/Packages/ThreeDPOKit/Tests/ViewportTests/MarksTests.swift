import Core
import Testing
import simd
import TestSupport
@testable import Viewport

/// Marks on the design, such as where it is cut: drawn where they are in it, and part of nothing else.
@MainActor @Suite struct Marks {
    @Test func aMarkIsDrawnWhereItsMeshHasItAndCountsForNothing() throws {
        let tray = MeshFixtures.box(size: [40, 20, 10]), band = StandingMesh.mark(MeshFixtures.box(size: [1, 21, 11]), colour: "#D96A00")
        let geometry = try MeshGeometry(tray, others: [band], device: SceneRenderer.shared.get().device)
        #expect(geometry.whole == tray.box, "the view and the grid are those of the part")

        let surface = try makeSurface(nil)
        surface.others = [band]
        try surface.show(tray, fits: true)
        let onBand = try #require(surface.project([0, 0, 10]))
        #expect(surface.pick(at: onBand)?.face == 5, "a click goes through to the part")
    }
    /// Near the camera as well as far from it.
    @Test func aMarkIsDrawnInItsColourOverThePart() throws {
        let renderer = try SceneRenderer.shared.get(), lens = Lens(width: 900, height: 600)
        let tray = MeshFixtures.box(size: [100, 40, 10])
        let bands = [Float(-30), 30].map { StandingMesh.mark(MeshFixtures.box(size: [4, 42, 12], at: [$0, 0, -1]), colour: "#D96A00") }
        let geometry = try MeshGeometry(tray, others: bands, device: renderer.device)
        var camera = OrbitCamera()
        camera.look(.isometric, front: nil)
        camera.frame(geometry.whole, lens: lens)
        let image = try renderer.image(geometry, .init(camera: camera, lens: lens, scale: 2, theme: ViewportTheme(.light), highlight: nil, showsBed: true), width: 900, height: 600)
        let pixels = Pixels(image)
        func colour(at place: SIMD3<Float>) throws -> SIMD3<Int> {
            let at = try #require(lens.project(place, from: camera))
            return pixels.colour(x: Int(at.x), y: 600 - Int(at.y))
        }
        for x in [Float(-30), 30] {
            let band = try colour(at: [x, 0, 11]), beside = try colour(at: [x + 10, 0, 10])
            #expect(band.x > band.z + 80 && abs(beside.x - beside.z) < 40, "\(band) beside \(beside)")
        }
    }
}
