import Core
import Foundation
import Testing
import simd
import TestSupport
@testable import Viewport

/// Other designs that are printed on the same bed as the part: drawn where they stand, in their
/// own colours, and never what a click is on.
@MainActor @Suite struct OthersOnBed {
    private let tray = MeshFixtures.box(size: [40, 20, 10])
    /// Modeled round its own origin and thinner than the tray, as another design is.
    private let lid = MeshFixtures.box(size: [30, 30, 2])
    private var lids: StandingMesh { StandingMesh(mesh: lid, offsets: [[41, 0], [77, 0]], colours: ["#2F5FD0"]) }

    @Test func eachStandsOnTheBedWhereItIsPrinted() throws {
        let device = try SceneRenderer.shared.get().device
        var geometry = try MeshGeometry(tray, copies: [[-46, 0]], others: [lids], device: device)
        let other = try #require(geometry.others.first)
        // The middle of each is so far from the middle of the tray, and its underside is on the bed.
        let centres = other.places.map { lid.box.centre + $0 }
        #expect(centres.map(\.x) == [tray.box.centre.x + 41, tray.box.centre.x + 77] && centres.allSatisfy { $0.y == tray.box.centre.y })
        #expect(other.places.allSatisfy { lid.boundsMin.z + $0.z == tray.boundsMin.z })
        #expect(geometry.whole == Box(low: [-66, -15, 0], high: [92, 15, 10]), "the view fits all of it")
        #expect(geometry.scene.high.x > 92, "and the grid is under all of it")

        // Moved, or one more of it, it is the same mesh on the GPU.
        let positions = other.positions
        try geometry.stand(copies: [], others: [StandingMesh(mesh: lid, offsets: [[0, 31]], colours: ["#FF0000"])], gridSpacing: 10, device: device)
        #expect(geometry.others.first?.positions === positions && geometry.others.first?.places.count == 1)
        #expect(geometry.whole == Box(low: [-20, -10, 0], high: [20, 46, 10]))
        try geometry.stand(copies: [], others: [], gridSpacing: 10, device: device)
        #expect(geometry.others.isEmpty && geometry.whole == tray.box)
    }

    /// A control that is moved builds the part again and again. What stands beside it is the same.
    @Test func anotherPartBesideThemLeavesThemOnTheGPU() throws {
        let surface = try makeSurface(nil)
        surface.others = [lids]
        try surface.show(tray, fits: true)
        let loaded = try #require(surface.geometry?.others.first?.positions)
        let wider = MeshFixtures.box(size: [60, 20, 10])
        try surface.show(wider, fits: false)
        let other = try #require(surface.geometry?.others.first)
        #expect(other.positions === loaded)
        #expect(other.places.map { lid.box.centre.x + $0.x } == [wider.box.centre.x + 41, wider.box.centre.x + 77], "placed by the new part")

        surface.others = []
        try surface.show(tray, fits: false)
        #expect(surface.geometry?.others.isEmpty == true)
    }

    @Test func aClickOnOneIsAClickOnNothingAndItHidesWhatIsBehindIt() throws {
        let surface = try makeSurface(nil)
        surface.others = [lids]
        try surface.show(tray, fits: true)
        let onTray = try #require(surface.project([7, -3, 10])), onLid = try #require(surface.project([41, 0, 2]))
        #expect(surface.pick(at: onTray)?.face == 5)
        #expect(surface.pick(at: onLid) == nil)
        let camera = surface.camera
        surface.others = []
        #expect(surface.camera == camera, "the camera stays when they go")

        // A pin on the tray's front, with something tall standing in front of it.
        let tall = MeshFixtures.box(size: [40, 20, 60])
        let front = try makeSurface(tray)
        front.show(.front)
        let pin = try #require(ViewportPin(number: 1, point: [0, -10, 5], normal: [0, -1, 0]))
        let renderer = try SceneRenderer.shared.get()
        let alone = try MeshGeometry(tray, device: renderer.device)
        let behind = try MeshGeometry(tray, others: [StandingMesh(mesh: tall, offsets: [[0, -30]], colours: [nil])], device: renderer.device)
        #expect(!renderer.isHidden(pin, alone, camera: front.camera, lens: front.lens))
        #expect(renderer.isHidden(pin, behind, camera: front.camera, lens: front.lens))
    }

    @Test func eachIsDrawnInItsOwnColour() throws {
        let renderer = try SceneRenderer.shared.get(), lens = Lens(width: 900, height: 600)
        let twoColours = StandingMesh(mesh: MeshFixtures.dottedBlock, offsets: [[0, 40]], colours: ["#1E8A3C", "#D02F2F"])
        let geometry = try MeshGeometry(tray, others: [lids, twoColours], device: renderer.device)
        var camera = OrbitCamera()
        camera.look(.top, front: nil)
        camera.frame(geometry.whole, lens: lens)
        let image = try renderer.image(geometry, .init(camera: camera, lens: lens, scale: 2, theme: ViewportTheme(.light), highlight: nil, showsBed: true), width: 900, height: 600)
        let pixels = Pixels(image)
        func colour(at place: SIMD3<Float>) throws -> SIMD3<Int> {
            let at = try #require(lens.project(place, from: camera))
            return pixels.colour(x: Int(at.x), y: 600 - Int(at.y))
        }
        let part = try colour(at: [10, 5, 10]), first = try colour(at: [41, 0, 2]), second = try colour(at: [77, 5, 2])
        #expect(first.z > first.x + 60 && first == second, "both lids are blue: \(first) \(second)")
        #expect(abs(part.x - part.z) < 30, "the part is as it was: \(part)")
        let block = MeshFixtures.dottedBlock.box
        let green = try colour(at: [block.low.x + 2 - block.centre.x, 40 + block.low.y + 2 - block.centre.y, block.high.z - block.low.z])
        #expect(green.y > green.x + 40 && green.y > green.z + 40, "the two-colour design has its body colours: \(green)")
        if let folder = ProcessInfo.processInfo.environment["VIEWPORT_PICTURES"] {
            try writePNG(image, to: URL(filePath: folder).appending(component: "others.png"))
        }
    }
}
