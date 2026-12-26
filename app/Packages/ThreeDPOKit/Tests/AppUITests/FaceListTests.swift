import AppKit
@testable import AppUI
import Core
import TestSupport
import Testing
@testable import Viewport

/// Selecting a face from the inspector's list, for someone who cannot point at it.
@MainActor @Suite(.serialized) struct FaceListTests {
    private func window(_ state: DesignState, listed: Bool = true) async -> TestWindow {
        let window = await TestWindow(state, layout: WindowLayout(segment: .design))
        window.model.layout.openSections = ["faces": listed]
        await window.settle()
        await window.scrollInspectorToEnd()
        return window
    }

    static func rows(_ window: TestWindow) -> [String] {
        window.accessibleElements(in: window.controller.panes.inspectorItem.viewController.view)
            .filter { $0.role == "AXButton" && $0.name.contains("face facing") }.map(\.name)
    }

    @Test func everyFaceIsReadInWordsAndInTheUsersUnits() async {
        let window = await window(DesignFixtures.trayWithFaces())
        #expect(Self.rows(window).count == 6)
        #expect(Self.rows(window).last == "Flat face facing up; center of area (0, 0, 0.984) inches; area 9.3 square inches")
        window.state.units = .metric
        await window.settle()
        #expect(Self.rows(window).last == "Flat face facing up; center of area (0.0, 0.0, 25.0) millimeters; area 6000.0 square millimeters")
    }

    @Test func theSidesGoByTheFrontTheDesignMarks() async throws {
        let state = DesignFixtures.trayWithFaces()
        state.mesh = MeshFixtures.box(size: [100, 60, 25], front: .plusX)
        let window = await window(state)
        // In the fixture's order: -X, +X, -Y, +Y.
        let sides = Self.rows(window).prefix(4).map { String($0.prefix { $0 != ";" }.dropFirst("Flat face facing the ".count)) }
        #expect(sides == ["back", "front", "left", "right"])
        let names = (window.surface?.accessibilityChildren() ?? []).compactMap { ($0 as? NSAccessibilityElement)?.accessibilityLabel() }
        #expect(names.dropFirst().first?.hasPrefix("Flat face facing the front, face 2") == true)
        let texts = window.accessibleElements(in: window.controller.panes.inspectorItem.viewController.view).map(\.name)
        #expect(texts.contains { $0.hasPrefix("Plus Z is up, plus X is the front and plus Y is the right.") })
    }

    @Test func choosingARowIsAClickOnTheFace() async throws {
        let window = await window(DesignFixtures.trayWithFaces())
        #expect(Controls.press("Flat face facing the left; center of area (minus 1.97, 0, 0.492) inches; area 2.33 square inches", in: window.window))
        guard case .selectFace(let pick?) = window.actions.calls.last else { Issue.record("no face was picked"); return }
        #expect(pick.face == 0)
        #expect(pick.point != nil, "a point of the face goes with it, as with a click")
        #expect(window.model.layout.segment == .design)
    }

    /// One too small to have been given a triangle cannot be clicked, so the list is the way to it.
    @Test func aFaceThatIsNotDrawnCanBeChosen() async throws {
        let state = DesignFixtures.trayWithFaces()
        let mesh = try #require(state.mesh)
        var faces = mesh.faces
        faces[5].triCount = 0
        state.mesh = try ViewportMesh(positions: mesh.positions, normals: mesh.normals, indices: mesh.indices, faces: faces,
                                      edgePoints: [], edges: [], isCAD: true)
        let window = await window(state)
        let row = try #require(Self.rows(window).last)
        #expect(Controls.press(row, in: window.window))
        // With no place on it, because none is known.
        #expect(window.actions.calls == [.selectFace(FacePick(face: 5))])
    }

    @Test func theListOpensAndClosesWithAPress() async {
        let window = await window(DesignFixtures.trayWithFaces(), listed: false)
        #expect(Controls.press("Faces", in: window.window))
        await window.settle()
        await window.scrollInspectorToEnd()
        #expect(Self.rows(window).count == 6)
        #expect(Controls.press("Faces", in: window.window))
        await window.settle()
        #expect(Self.rows(window).isEmpty)
    }

    @Test func thereIsNoListWithoutFacesOfTheCurrentPart() async {
        #expect(Self.rows(await window(DesignFixtures.trayWithFaces(), listed: false)).isEmpty)
        #expect(Self.rows(await window(DesignFixtures.tray())).isEmpty)
        #expect(Self.rows(await window(DesignFixtures.importedMesh())).isEmpty)
        let earlier = DesignFixtures.trayWithFaces()
        earlier.previewing = earlier.iterations[0].id
        #expect(Self.rows(await window(earlier)).isEmpty)
    }

    @Test func theFacesInThe3DViewHaveTheSameWords() async throws {
        let window = await window(DesignFixtures.trayWithFaces())
        let surface = try #require(window.surface)
        let names = (surface.accessibilityChildren() ?? []).compactMap { ($0 as? NSAccessibilityElement)?.accessibilityLabel() }
        #expect(names.count == 6)
        #expect(names[0] == "Flat face facing the left, face 1, 2.33 square inches")
        window.state.pendingValues = ["WALL": .number(3)]
        await window.settle()
        #expect((surface.accessibilityChildren()?.first as? NSAccessibilityElement)?.accessibilityLabel() == "Flat face 1, 2.33 square inches")
    }
}

/// `scripts/check.sh` runs the suites called `…TimedTests` by themselves once the rest has finished,
/// because what they measure means nothing on a busy Mac.
@MainActor @Suite(.serialized) struct FaceListTimedTests {
    @Test func aPartWithHundredsOfFacesOpensItsListQuickly() async throws {
        let state = DesignFixtures.trayWithFaces()
        // A staircase of 540 flat strips.
        var positions: [SIMD3<Float>] = [], indices: [UInt32] = [], faces: [ViewportMesh.Face] = []
        for number in 0..<540 {
            let (x, z) = (Float(number) / 6, Float(number) / 20), base = UInt32(number * 4)
            positions += [[x, 0, z], [x + 0.1, 0, z], [x + 0.1, 40, z], [x, 40, z]]
            indices += [base, base + 1, base + 2, base, base + 2, base + 3]
            faces.append(ViewportMesh.Face(index: number, triStart: number * 2, triCount: 2, type: "plane", area: 4))
        }
        let mesh = try ViewportMesh(positions: positions, normals: positions.map { _ in [0, 0, 1] }, indices: indices, faces: faces,
                                    edgePoints: [], edges: [], isCAD: true)
        state.mesh = mesh
        state.faces = mesh.faces.map { NamedFace(label: "Flat face facing +Z", place: "area \($0.index).0 mm2") }
        let window = await TestWindow(state, layout: WindowLayout(segment: .design))
        let start = ContinuousClock.now
        window.model.layout.openSections = ["faces": true]
        await window.settle()
        // It takes half a second here, in a debug build.
        #expect(ContinuousClock.now - start < .seconds(5))
        #expect(FaceListTests.rows(window).count == 540)
    }
}
