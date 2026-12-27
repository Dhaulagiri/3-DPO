import AppKit
import Core
import SwiftUI
import Testing
import simd
import TestSupport
@testable import Viewport

@MainActor
func makeSurface(_ mesh: ViewportMesh?, size: NSSize = NSSize(width: 900, height: 600)) throws -> ViewportSurface {
    let surface = ViewportSurface(renderer: try SceneRenderer.shared.get())
    surface.setFrameSize(size)
    try surface.show(mesh, fits: false)
    return surface
}

@MainActor
@Suite struct CameraMoves {
    let box = MeshFixtures.box(size: [40, 20, 10])

    /// Where the corners of the part land in the view.
    private func outline(_ surface: ViewportSurface) -> CGRect {
        let points = surface.mesh!.box.corners.map { surface.project($0)! }
        let xs = points.map(\.x), ys = points.map(\.y)
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }

    @Test func fitShowsTheWholePartFromEveryStandardView() throws {
        for size in [NSSize(width: 900, height: 600), NSSize(width: 300, height: 700)] {
            let surface = try makeSurface(box, size: size)
            for view in StandardView.allCases {
                surface.show(view)
                let outline = outline(surface)
                #expect(surface.bounds.contains(outline), "\(view.rawValue)")
                #expect(max(outline.width / size.width, outline.height / size.height) > 0.7, "\(view.rawValue)")
            }
        }
    }

    /// Which upright face is in the middle of the view, by the fixture's order.
    private func side(_ surface: ViewportSurface) -> PartSide? {
        let sides: [PartSide] = [.minusX, .plusX, .minusY, .plusY]
        return surface.pick(at: CGPoint(x: 450, y: 300)).flatMap { sides.indices.contains($0.face) ? sides[$0.face] : nil }
    }

    @Test(arguments: PartSide.allCases) func aPartWithAFrontOpensFromItAndTheViewsGoByIt(front: PartSide) throws {
        let surface = try makeSurface(MeshFixtures.box(size: [20, 20, 60], front: front))
        #expect(side(surface) == front)
        #expect(surface.bounds.contains(outline(surface)))
        // From above, and with the side to its right in view too.
        let towards = surface.camera.back, corner = Float(0.3)
        #expect(towards.z > corner && towards.z < 0.5)
        surface.show(.right)
        #expect(side(surface) == front.right)
        #expect(simd_dot(surface.camera.back, towards) > corner)
        surface.show(.front)
        #expect(side(surface) == front)
        let right = surface.camera.right
        surface.show(.top)
        #expect(surface.camera.right == right, "the front is at the bottom of the view from above")
    }

    @Test func aPartWithoutAFrontOpensFromTheCorner() throws {
        let surface = try makeSurface(box)
        #expect(surface.camera.azimuth == -.pi / 4 && surface.camera.elevation == atan(1 / Float(2).squareRoot()))
    }

    @Test func onlyTheFirstPartIsTurnedToItsFront() throws {
        let surface = try makeSurface(box)
        surface.camera.orbit(dx: 30, dy: 10)
        let (azimuth, elevation) = (surface.camera.azimuth, surface.camera.elevation)
        try surface.show(MeshFixtures.box(size: [40, 20, 12], front: .plusY), fits: false)
        #expect(surface.camera.azimuth == azimuth && surface.camera.elevation == elevation)
        // After there was none, the next part is a first one again.
        try surface.show(nil, fits: false)
        try surface.show(MeshFixtures.box(size: [40, 20, 12], front: .plusY), fits: false)
        #expect(surface.camera.back.y > 0.8)
    }

    @Test func fitKeepsClearOfWhatCoversTheView() throws {
        let surface = try makeSurface(box)
        surface.obscured = NSEdgeInsets(top: 50, left: 0, bottom: 0, right: 320)
        let free = CGRect(x: 0, y: 0, width: 580, height: 550), outline = outline(surface)
        #expect(free.contains(outline))
        #expect(outline.width / free.width > 0.8)
        // Picking follows the moved centre.
        #expect(surface.pick(at: CGPoint(x: 290, y: 275)) != nil)
        #expect(surface.pick(at: CGPoint(x: 800, y: 275)) == nil)
    }

    @Test func theGridsSquaresAreAsWideAsAsked() throws {
        let tenths = MeshGeometry.bedGrid(under: box.box, spacing: 10), inches = MeshGeometry.bedGrid(under: box.box, spacing: 25.4)
        #expect(tenths.points[2].x - tenths.points[0].x == 10)
        #expect(abs(inches.points[2].x - inches.points[0].x - 25.4) < 0.001)
        // The part, 40 × 20 mm about the origin, stands on two squares by two, with two more on each side.
        #expect(inches.points.count == 2 * (7 + 7))
        let surface = try makeSurface(box)
        surface.fit()
        let camera = surface.camera
        surface.gridSpacing = 25.4
        #expect(surface.mesh == box && surface.camera == camera)
    }

    @Test func aNewMeshKeepsTheCameraUnlessAskedToFit() throws {
        let surface = try makeSurface(box)
        surface.camera.orbit(dx: 30, dy: 10)
        surface.zoom(0.7)
        let before = surface.camera
        let bigger = MeshFixtures.box(size: [80, 60, 30])
        try surface.show(bigger, fits: false)
        #expect(surface.camera == before)
        try surface.show(box, fits: true)
        #expect(surface.camera != before)
        #expect(surface.camera.azimuth == before.azimuth, "fitting does not turn the part")
        #expect(surface.bounds.contains(outline(surface)))
    }

    @Test func resizingFitsAgainUntilTheUserMovesTheCamera() throws {
        let surface = try makeSurface(box)
        surface.setFrameSize(NSSize(width: 300, height: 600))
        #expect(surface.bounds.contains(outline(surface)))
        surface.zoom(0.5)
        let zoomed = surface.camera
        surface.setFrameSize(NSSize(width: 900, height: 600))
        #expect(surface.camera == zoomed)
    }

    @Test func zoomStopsShortOfNothingAndNeverJumpsBack() throws {
        let surface = try makeSurface(box)
        let radius = box.box.radius
        for _ in 0..<100 { surface.zoom(0.5) }
        #expect(surface.camera.distance == radius * 0.05)
        for _ in 0..<100 { surface.zoom(2) }
        #expect(surface.camera.distance == radius * 40)
        // A camera left outside the limits by a smaller part stays there when zooming out.
        surface.camera.distance = radius * 100
        surface.zoom(1.1)
        #expect(surface.camera.distance == radius * 100)
        surface.zoom(0.5)
        #expect(surface.camera.distance == radius * 50)
    }

    @Test func clippingTakesInThePartAtEveryZoom() throws {
        let scene = Box(low: SIMD3(-100, -100, 0), high: SIMD3(100, 100, 50))
        for distance in [Float(1), 10, 100, 1000, 7000] {
            let camera = OrbitCamera(target: scene.centre, distance: distance)
            let (near, far) = camera.clipping(scene)
            let furthest = scene.corners.map { simd_dot(camera.eye - $0, camera.back) }.max()!
            #expect(near > 0 && far >= furthest)
            #expect(near <= distance)
        }
    }

    @Test func aMeshThatCannotBeDrawnIsKeptToSaySoAndTheNextOneIsShown() throws {
        let surface = try makeSurface(box)
        let large = MeshFixtures.box(size: [400, 200, 100])
        surface.refuses = { $0 == large }
        surface.take(large, fits: true)
        #expect(surface.mesh == nil && surface.undrawn == large)
        surface.take(box, fits: false)
        #expect(surface.mesh == box && surface.undrawn == nil)
        surface.take(large, fits: false)
        surface.take(nil, fits: false)
        #expect(surface.mesh == nil && surface.undrawn == nil, "with no mesh there is nothing to say")
    }

    @Test func commandsBeforeThereIsAPartDoNothing() throws {
        let controller = ViewportController()
        controller.fit(); controller.zoomIn(); controller.nextFace()
        let surface = try makeSurface(nil)
        controller.surface = surface
        let before = surface.camera
        controller.fit(); controller.zoomOut(); controller.show(.top); controller.nextFace()
        #expect(surface.camera == before)
    }
}

@MainActor
@Suite struct FaceCommands {
    @Test func nextAndPreviousGoRoundAndReportLikeAClick() throws {
        let surface = try makeSurface(MeshFixtures.box(size: [40, 20, 10]))
        let controller = ViewportController()
        controller.surface = surface
        var picks: [FacePick?] = []
        surface.onPick = { picks.append($0) }
        controller.previousFace()
        controller.nextFace()
        controller.nextFace()   // before any highlight has come back
        #expect(picks.map { $0?.face } == [5, 0, 1])
        surface.highlight = 3
        controller.nextFace()
        #expect(picks.last??.face == 4)
        #expect(picks.last??.normal == [0, 0, -1])
        #expect(picks.last??.point?[2] == 0)
        // Escape clears, and stepping starts over.
        surface.keyDown(with: try key("\u{1b}"))
        #expect(picks.last! == nil)
        surface.keyDown(with: try key("]"))
        #expect(picks.last??.face == 0)
    }

    @Test func arrowAndZoomKeysMoveTheCamera() throws {
        let surface = try makeSurface(MeshFixtures.box(size: [40, 20, 10]))
        let start = surface.camera
        surface.keyDown(with: try key(String(UnicodeScalar(NSLeftArrowFunctionKey)!), code: 123))
        #expect(surface.camera.azimuth != start.azimuth)
        surface.keyDown(with: try key("+"))
        #expect(surface.camera.distance < start.distance)
    }

    @Test func aPressThatMovesOrbitsAndOneThatDoesNotPicks() throws {
        let surface = try makeSurface(MeshFixtures.box(size: [40, 20, 10]))
        var picks: [FacePick?] = []
        surface.onPick = { picks.append($0) }
        let start = surface.camera
        surface.mouseDown(with: try mouse(.leftMouseDown, 450, 300))
        surface.mouseDragged(with: try mouse(.leftMouseDragged, 451, 300))
        surface.mouseUp(with: try mouse(.leftMouseUp, 451, 300))
        #expect(picks.count == 1 && picks[0] != nil)
        #expect(surface.camera == start)

        surface.mouseDown(with: try mouse(.leftMouseDown, 450, 300))
        surface.mouseDragged(with: try mouse(.leftMouseDragged, 480, 300))
        surface.mouseUp(with: try mouse(.leftMouseUp, 480, 300))
        #expect(picks.count == 1, "a drag is not a click")
    }

    @Test func facesAreNamedElementsThatPick() throws {
        let surface = try makeSurface(MeshFixtures.box(size: [40, 20, 10]))
        surface.faceName = { "Side \($0.index + 1) (\($0.type))" }
        surface.highlight = 2
        var picked: FacePick?
        surface.onPick = { picked = $0 }
        let elements = try #require(surface.accessibilityChildren() as? [FaceElement])
        #expect(elements.map { $0.accessibilityLabel() } == (1...6).map { "Side \($0) (plane)" })
        #expect(elements.allSatisfy { $0.accessibilityRole() == .button })
        #expect(elements.map { $0.isAccessibilitySelected() } == [false, false, true, false, false, false])
        #expect(elements[5].accessibilityPerformPress())
        #expect(picked?.face == 5)
        surface.faceName = { _ in "Renamed" }
        #expect(surface.accessibilityChildren()?.first as? FaceElement === elements[0])
        #expect(elements[0].accessibilityLabel() == "Renamed")
        try surface.show(MeshFixtures.plainBox(size: [40, 20, 10]), fits: false)
        #expect(surface.accessibilityChildren()?.count == 1)
    }

    private func key(_ characters: String, code: UInt16 = 0) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                      characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    private func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0, windowNumber: 0,
                                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
}

/// The SwiftUI view in a window that is never shown.
@MainActor
@Suite struct HostedView {
    @MainActor private struct Host {
        let window: NSWindow
        let hosting: NSHostingView<AnyView>
        var surface: ViewportSurface { get throws { try #require(Self.find(hosting)) } }

        init(_ view: some View) {
            hosting = NSHostingView(rootView: AnyView(view))
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
        }

        func update(_ view: some View) {
            hosting.rootView = AnyView(view)
            hosting.layoutSubtreeIfNeeded()
        }

        private static func find(_ view: NSView) -> ViewportSurface? {
            if let surface = view as? ViewportSurface { return surface }
            return view.subviews.lazy.compactMap { find($0) }.first
        }
    }

    private let box = MeshFixtures.box(size: [40, 20, 10])

    @Test func showsHighlightsReportsAndKeepsTheCamera() throws {
        let controller = ViewportController()
        var picked: [FacePick?] = []
        func view(_ mesh: ViewportMesh?, highlight: Int? = nil, _ appearance: ViewportAppearance? = nil, shownWhole: ViewportMesh? = nil) -> some View {
            ViewportView(mesh: mesh, shownWhole: shownWhole, highlight: highlight, appearance: appearance, controller: controller,
                         faceName: { "Face \($0.index)" }, onPick: { picked.append($0) })
        }
        let host = Host(view(nil))
        let surface = try host.surface
        #expect(surface.mesh == nil)
        host.update(view(box, .dark))
        #expect(try host.surface === surface)
        #expect(surface.mesh == box)
        #expect(surface.look == .dark)
        #expect(surface.theme.palette.background == ViewportTheme(.dark).palette.background)

        controller.show(.top)
        surface.click(at: CGPoint(x: surface.bounds.midX, y: surface.bounds.midY))
        #expect(picked.map { $0?.face } == [5])
        host.update(view(box, highlight: 5))
        #expect(surface.highlight == 5)

        controller.zoomIn()
        let camera = surface.camera
        let other = MeshFixtures.box(size: [90, 90, 40])
        host.update(view(other))
        #expect(surface.mesh == other)
        #expect(surface.camera == camera)
        host.update(view(box, shownWhole: box))
        #expect(surface.camera != camera)
        let fitted = surface.camera
        host.update(view(other, shownWhole: box))
        #expect(surface.camera == fitted, "only the mesh that is to be shown whole is fitted")
    }

    @Test func theContextMenuKnowsTheFace() throws {
        let controller = ViewportController()
        let host = Host(ViewportView(mesh: box, controller: controller, faceName: { _ in "" }, onPick: { _ in }) { pick in
            if let pick {
                Button("Ask About Face \(pick.face)") {}
                Button("Other") {}
            }
        })
        let surface = try host.surface
        controller.show(.top)
        let menu = try #require(surface.contextMenu(surface.pick(at: CGPoint(x: surface.bounds.midX, y: surface.bounds.midY))))
        #expect(menu.items.map(\.title) == ["Ask About Face 5", "Other"])
        #expect(surface.contextMenu(nil) == nil, "an empty menu is not shown")
    }
}
