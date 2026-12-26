import AppKit
import Core
import Testing
import simd
import TestSupport
@testable import Viewport

/// Copies of the part beside it, all drawn from the one mesh.
@MainActor @Suite struct Copies {
    private let box = MeshFixtures.box(size: [40, 20, 10])
    private let three: [SIMD2<Float>] = [[-46, 0], [0, 26], [-46, 26]]

    private func surface(_ mesh: ViewportMesh, copies: [SIMD2<Float>]) throws -> ViewportSurface {
        let surface = try makeSurface(nil)
        surface.copies = copies
        try surface.show(mesh, fits: false)
        return surface
    }

    @Test func aClickOnACopyIsAClickOnThePartAtTheSamePlace() throws {
        for mesh in [box, MeshFixtures.plainBox(size: [40, 20, 10])] {
            let surface = try surface(mesh, copies: three)
            for offset in [.zero] + three {
                let place = SIMD3<Float>(offset.x + 7, offset.y - 3, 10)
                let at = try #require(surface.project(place))
                let pick = try #require(surface.pick(at: at))
                #expect(pick.face == (mesh.isCAD ? 5 : 0) && pick.normal == [0, 0, 1])
                #expect(simd_distance(SIMD3(pick.point!.map(Float.init)), [7, -3, 10]) < 0.2)
            }
        }
    }

    @Test func allOfThemAreShownWholeAndTheCameraStaysWhenTheyMove() throws {
        let surface = try surface(box, copies: three)
        func isSeen(_ offset: SIMD2<Float>) -> Bool {
            box.box.corners.allSatisfy { surface.project($0 + SIMD3(offset, 0)).map(surface.bounds.contains) ?? false }
        }
        for view in StandardView.allCases {
            surface.show(view)
            #expect(([.zero] + three).allSatisfy(isSeen), "\(view.rawValue)")
        }
        let camera = surface.camera
        surface.copies = [[-50, 0]]
        #expect(surface.camera == camera)
        surface.copies = []
        surface.show(.isometric)
        #expect(surface.camera == (try makeSurface(box)).camera, "one alone is seen as it always was")
    }

    @Test func thePartIsNotCopied() throws {
        let device = try SceneRenderer.shared.get().device
        var geometry = try MeshGeometry(box, device: device)
        let positions = geometry.positions
        try geometry.stand(copies: three, others: [], gridSpacing: 10, device: device)
        #expect(geometry.positions === positions && geometry.places.count == 4)
        #expect(geometry.whole == Box(low: [-66, -10, 0], high: [20, 36, 10]))
        #expect(geometry.scene.low.x < -66 && geometry.scene.high.y > 36, "the grid is under all of them")
    }

    @Test func aPinBehindACopyIsFaint() throws {
        let tall = MeshFixtures.box(size: [40, 20, 60])
        let surface = try surface(tall, copies: [[0, -26]])
        surface.show(.front)
        let pin = try #require(ViewportPin(number: 1, point: [0, -10, 30], normal: [0, -1, 0]))
        let renderer = try SceneRenderer.shared.get()
        let alone = try MeshGeometry(tall, device: renderer.device)
        let both = try MeshGeometry(tall, copies: [[0, -26]], device: renderer.device)
        #expect(!renderer.isHidden(pin, alone, camera: surface.camera, lens: surface.lens))
        #expect(renderer.isHidden(pin, both, camera: surface.camera, lens: surface.lens))
    }

    @Test func eachIsDrawnAsThePartIs() throws {
        let renderer = try SceneRenderer.shared.get(), lens = Lens(width: 900, height: 600)
        let geometry = try MeshGeometry(MeshFixtures.dottedBlock, copies: three, device: renderer.device)
        var camera = OrbitCamera()
        camera.frame(geometry.whole, lens: lens)
        let image = try renderer.image(geometry, .init(camera: camera, lens: lens, scale: 2, theme: ViewportTheme(.light), highlight: 8, showsBed: true), width: 900, height: 600)
        let pixels = Pixels(image), box = geometry.mesh.box
        let colours = try ([SIMD2<Float>.zero] + three).map { offset in
            let corner = SIMD3(box.high.x - 5, box.low.y + 4, box.high.z) + SIMD3(offset, 0)
            let at = try #require(lens.project(corner, from: camera))
            return pixels.colour(x: Int(at.x), y: 600 - Int(at.y))
        }
        #expect(colours.allSatisfy { ($0 &- colours[0]).x.magnitude < 12 && $0.x > 200 }, "\(colours)")
        if let folder = ProcessInfo.processInfo.environment["VIEWPORT_PICTURES"] {
            try writePNG(image, to: URL(filePath: folder).appending(component: "copies.png"))
        }
    }
}
