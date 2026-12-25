import AppKit
import Core
import Testing
import TestSupport
@testable import Viewport

@MainActor
@Suite struct Picking {
    /// The condition: every pick returns the face drawn at the clicked pixel.
    @Test func everyFaceOfThePlateIsPickedAsDrawn() throws {
        let check = PickingCheck(try makeSurface(Part.plate, size: NSSize(width: 1280, height: 786)))
        #expect(Part.plate.faces.count == 508)
        #expect(check.clicked == 508)
        #expect(check.asDrawn == check.clicked, "\(check.wrong)")
        #expect(check.worstPoint < 0.05)
        print("picking: \(check.clicked) faces clicked, \(check.asDrawn) as drawn, \(check.asAimed) as aimed, worst point \(check.worstPoint) mm")
    }

    /// Ties the pick to the picture: colouring the picked face changes the pixel that was clicked.
    @Test func colouringThePickedFaceChangesTheClickedPixel() throws {
        let size = 400
        // Without its edge lines, which stay dark whatever the colour of the face under them.
        let clip = try ViewportMesh(positions: Part.clip.positions, normals: Part.clip.normals, indices: Part.clip.indices,
                                    faces: Part.clip.faces, isCAD: true)
        let surface = try makeSurface(clip, size: NSSize(width: size, height: size))
        let plain = Pixels(try ViewportImage.render(clip, width: size, height: size, appearance: .light))
        var coloured: [Int: Pixels] = [:]
        var hits = 0
        for y in stride(from: 5, to: size, by: 15) {
            for x in stride(from: 5, to: size, by: 15) {
                func pick(_ dx: Int, _ dy: Int) -> Int? { surface.pick(at: CGPoint(x: Double(x + dx) + 0.5, y: Double(size - 1 - y + dy) + 0.5))?.face }
                // Not at a face's edge, where the line round the part is ink whatever the face's colour.
                guard let face = pick(0, 0), [(-2, 0), (2, 0), (0, -2), (0, 2)].allSatisfy({ pick($0.0, $0.1) == face }) else { continue }
                if coloured[face] == nil {
                    coloured[face] = Pixels(try ViewportImage.render(clip, width: size, height: size, appearance: .light, highlight: face))
                }
                #expect(coloured[face]!.difference(plain, x: x, y: y) > 20, "face \(face) at \(x), \(y)")
                hits += 1
            }
        }
        #expect(hits > 100)
        #expect(coloured.count > 5)
    }

    @Test func boxFacesPointsAndNormals() throws {
        let surface = try makeSurface(MeshFixtures.box(size: [40, 20, 10]))
        surface.show(.top)
        let top = try #require(surface.pick(at: CGPoint(x: 450, y: 300)))
        #expect(top.face == 5)
        #expect(top.normal == [0, 0, 1])
        #expect(abs(top.point![2] - 10) < 0.001)
        #expect(abs(top.point![0]) < 0.1 && abs(top.point![1]) < 0.1)
        surface.show(.front)
        #expect(surface.pick(at: CGPoint(x: 450, y: 300))?.face == 2)
        surface.show(.right)
        #expect(surface.pick(at: CGPoint(x: 450, y: 300))?.face == 1)
    }

    @Test func aPlainMeshIsOneTargetWithPointAndNormal() throws {
        let surface = try makeSurface(MeshFixtures.plainBox(size: [40, 20, 10]))
        for (view, normal) in [(StandardView.top, [0.0, 0, 1]), (.front, [0, -1, 0]), (.right, [1, 0, 0])] {
            surface.show(view)
            let pick = try #require(surface.pick(at: CGPoint(x: 450, y: 300)))
            #expect(pick.face == 0)
            #expect(pick.normal == normal)
            #expect(pick.point != nil)
        }
    }

    @Test func aClickBesideThePartReportsNothing() throws {
        let surface = try makeSurface(Part.clip)
        var picks: [FacePick?] = []
        surface.onPick = { picks.append($0) }
        surface.click(at: CGPoint(x: 2, y: 2))
        #expect(picks == [nil])
        // With no part there is nothing to click beside.
        try surface.show(nil, fits: false)
        surface.click(at: CGPoint(x: 450, y: 300))
        #expect(picks.count == 1)
    }
}
