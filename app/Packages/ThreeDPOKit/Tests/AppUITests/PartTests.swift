import AppKit
@testable import AppUI
import Core
import simd
import TestSupport
import Testing
@testable import Viewport

/// The real 3D view in the real window: what a click, a menu and the state do to it.
@MainActor @Suite(.serialized) struct PartTests {
    private func surface(_ window: TestWindow) throws -> ViewportSurface { try #require(window.surface) }

    /// Clicks where a point of the part is drawn, through the view's own mouse handling.
    private func click(_ point: SIMD3<Float>, in window: TestWindow) throws {
        let surface = try surface(window)
        let place = surface.convert(try #require(surface.project(point)), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: 0,
                                                        windowNumber: window.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            type == .leftMouseDown ? surface.mouseDown(with: event) : surface.mouseUp(with: event)
        }
    }

    @Test func theViewShowsTheStatesMeshInTheUncoveredArea() async throws {
        let window = await TestWindow(DesignFixtures.tray(), layout: WindowLayout(sidebarShown: true))
        let surface = try surface(window)
        #expect(surface.mesh == window.state.mesh)
        let free = window.controller.panes.partItem.viewController.view.safeAreaRect
        #expect(surface.obscured.top >= free.minY && surface.obscured.left > free.minX)
        #expect(surface.obscured.right > 1280 - free.maxX && surface.obscured.bottom > 0)
        // Every corner of the part is drawn clear of the toolbar, the sidebar and the inspector.
        let mesh = try #require(surface.mesh)
        for corner in mesh.positions {
            let at = try #require(surface.project(corner))
            #expect(at.x > free.minX && at.x < free.maxX && at.y > 0 && at.y < free.height)
        }
        window.state.mesh = MeshFixtures.box(size: [20, 20, 20])
        await window.settle()
        #expect(surface.mesh == window.state.mesh)
        window.state.mesh = nil
        await window.settle()
        #expect(surface.mesh == nil)
    }

    @Test func aClickSelectsTheFaceAndTheStateColoursIt() async throws {
        let window = await TestWindow(DesignFixtures.tray())
        let surface = try surface(window)
        try click([0, 0, 25], in: window)
        guard case .selectFace(let pick?) = window.actions.calls.last else { Issue.record("no face was picked"); return }
        #expect(pick.face == 5)
        #expect(simd_distance(SIMD3(pick.point!.map(Float.init)), [0, 0, 25]) < 1)
        #expect(window.model.layout.segment == .design)
        // The click alone colours nothing: the state decides.
        #expect(surface.highlight == nil)
        window.state.selection = DesignFixtures.trayWithSelection().selection
        await window.settle()
        #expect(surface.highlight == 5)
        window.model.perform(.clearSelection)
        #expect(window.actions.calls.last == .selectFace(nil))
        window.state.selection = nil
        await window.settle()
        #expect(surface.highlight == nil)
    }

    @Test func commandsMoveTheRealCamera() async throws {
        let window = await TestWindow(DesignFixtures.tray())
        let surface = try surface(window)
        let start = surface.camera
        window.model.perform(.zoomIn)
        #expect(surface.camera.distance < start.distance)
        window.model.perform(.zoomOut)
        window.model.perform(.zoomOut)
        #expect(surface.camera.distance > start.distance)
        window.model.perform(.zoomToFit)
        #expect(abs(surface.camera.distance - start.distance) < 0.01)
        for (command, view) in [(Command.viewTop, StandardView.top), (.viewFront, .front), (.viewRight, .right), (.viewIsometric, .isometric)] {
            window.model.perform(command)
            #expect(surface.camera.azimuth == view.angles().azimuth && surface.camera.elevation == view.angles().elevation, "\(view)")
        }
        window.model.perform(.nextFace)
        window.model.perform(.nextFace)
        window.model.perform(.previousFace)
        let faces = window.actions.calls.compactMap { call -> Int? in
            guard case .selectFace(let pick) = call else { return nil }
            return pick?.face
        }
        #expect(faces == [0, 1, 0])
    }

    @Test func theCameraStaysForASimilarPartAndFitsAVeryDifferentOne() async throws {
        let window = await TestWindow(DesignFixtures.tray())
        let surface = try surface(window)
        window.model.perform(.zoomIn)
        let camera = surface.camera
        let ids = window.state.iterations.map(\.id)
        window.model.show(ids[0])
        window.state.previewing = ids[0]
        window.state.mesh = MeshFixtures.box(size: [100, 60, 26])
        await window.settle()
        #expect(surface.camera == camera)
        window.model.show(ids[1])
        window.state.size = [20, 20, 20]
        window.state.mesh = MeshFixtures.box(size: [20, 20, 20])
        await window.settle()
        #expect(surface.camera.distance < camera.distance)
    }

    @Test func onlyAMeshTheDesignSaysIsNewIsShownWhole() async throws {
        let window = await TestWindow(DesignFixtures.tray())
        window.model.perform(.zoomIn)
        let camera = try surface(window).camera
        window.state.mesh = MeshFixtures.box(size: [100, 60, 26])
        await window.settle()
        #expect(try surface(window).camera == camera, "another part keeps the camera")

        let imported = MeshFixtures.plainBox(size: [100, 60, 27])
        window.state.meshShownWhole = imported
        window.state.mesh = imported
        await window.settle()
        #expect(try surface(window).camera != camera)
    }

    @Test func aRebuildKeepsTheCameraOfAPartOpenedFromItsFront() async throws {
        let state = DesignFixtures.tray()
        state.mesh = MeshFixtures.box(size: [100, 60, 25], front: .plusX)
        let window = await TestWindow(state)
        let surface = try surface(window), opened = surface.camera
        var front = opened
        front.lookAsOpened(front: .plusX)
        #expect(opened == front)

        window.model.perform(.viewRight)
        window.model.perform(.zoomIn)
        let left = surface.camera
        for front in [PartSide.plusX, .minusX, nil] {
            window.state.mesh = MeshFixtures.box(size: [100, 60, 26], front: front)
            await window.settle()
            #expect(surface.camera == left)
        }
    }

    @Test func theContextMenuActsOnTheFaceUnderThePointer() async throws {
        let window = await TestWindow(DesignFixtures.trayWithSelection())
        let surface = try surface(window)
        let pick = FacePick(face: 2)
        let menu = try #require(surface.contextMenu(pick))
        #expect(window.actions.calls.isEmpty)
        let titles = menu.items.map(\.title).filter { !$0.isEmpty }
        #expect(titles == ["Ask About This", "Put Pin 1 Here", "Clear Selection", "Zoom to Fit", "Top", "Front", "Right", "Isometric", "Send to Bambu Connect", "Share"])
        menu.performActionForItem(at: 0)
        await window.settle()
        #expect(window.actions.calls == [.selectFace(pick)])
        #expect(window.model.layout.segment == .conversation)
        #expect(window.window.firstResponder is PromptNSTextView)

        window.state.selection = nil
        let beside = try #require(surface.contextMenu(nil))
        #expect(beside.items.first?.title == "Zoom to Fit")
    }

    /// The view would colour the whole body for face 0, which would say more than was picked.
    @Test func aPointOnAPlainMeshIsReportedAndColoursNothing() async throws {
        let window = await TestWindow(DesignFixtures.importedMesh())
        try click([12, -8, 30], in: window)
        guard case .selectFace(let pick?) = window.actions.calls.last else { Issue.record("nothing was picked"); return }
        #expect(simd_distance(SIMD3(pick.point!.map(Float.init)), [12, -8, 30]) < 1)
        window.state.selection = ReferenceImageTests.Scene.importedMeshWithPoint().selection
        await window.settle()
        #expect(try surface(window).highlight == nil)
    }

    @Test func facesHaveSpokenNames() async throws {
        let window = await TestWindow(DesignFixtures.trayWithSelection())
        func names() throws -> [String] {
            (try surface(window).accessibilityChildren() ?? []).compactMap { ($0 as? NSAccessibilityElement)?.accessibilityLabel() }
        }
        #expect(try names().count == 6)
        #expect(try names()[0] == "Flat face 1, 2.33 square inches")
        #expect(try names()[5] == "Flat face facing up")
        window.state.units = .metric
        await window.settle()
        #expect(try names()[0] == "Flat face 1, 1,500 square millimeters")
    }
}
