import AppKit
import Core
import ImageIO
import Testing
import simd
import TestSupport
@testable import Viewport

/// Pins in the 3D view: where they are drawn, and what the mouse and the keyboard do to them.
@MainActor @Suite struct PinMarkTests {
    let box = MeshFixtures.box(size: [40, 20, 10])

    final class Heard {
        var placed: [FacePick] = [], moved: [(Int, FacePick)] = [], selected: [Int] = [], aimed: [FacePick?] = [], picked: [FacePick?] = []
        var cancelled = 0
    }

    private func surface(_ mesh: ViewportMesh, _ list: [ViewportPin], placing: ViewportPins.Placing? = nil) throws -> (ViewportSurface, Heard) {
        let surface = try makeSurface(mesh), heard = Heard()
        var pins = ViewportPins()
        pins.pins = list
        pins.placing = placing
        pins.onPlace = { heard.placed.append($0) }
        pins.onMove = { heard.moved.append(($0, $1)) }
        pins.onSelect = { heard.selected.append($0) }
        pins.onAim = { heard.aimed.append($0) }
        pins.onCancel = { heard.cancelled += 1 }
        surface.pins = pins
        surface.onPick = { heard.picked.append($0) }
        return (surface, heard)
    }

    private func pin(_ number: Int, _ pick: FacePick, isSent: Bool = false) -> ViewportPin {
        ViewportPin(number: number, point: pick.point!, normal: pick.normal, isSent: isSent)!
    }

    private var three: [ViewportPin] { PinFixtures.three.map { pin($0.number, $0.pick) } }

    private func key(_ characters: String, _ modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
                                      characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0))
    }

    private func arrow(_ key: NSEvent.SpecialKey) -> String { String(Character(key.unicodeScalar)) }

    // MARK: the mouse

    @Test func aClickPlacesAPinWhilePlacingAndPicksAFaceOtherwise() throws {
        let (placing, heard) = try surface(box, [], placing: .new)
        let at = try #require(placing.project(SIMD3(5, 2, 10)))
        placing.click(at: at)
        #expect(heard.picked.isEmpty && heard.placed.count == 1)
        #expect(heard.placed[0].face == 5 && simd_distance(SIMD3(heard.placed[0].point!), SIMD3(5, 2, 10)) < 0.2)
        placing.click(at: CGPoint(x: 2, y: 2))
        #expect(heard.picked.isEmpty && heard.placed.count == 1, "beside the part there is nowhere to put one")

        let (usual, other) = try surface(box, [])
        usual.click(at: at)
        #expect(other.picked.map { $0?.face } == [5] && other.placed.isEmpty)
    }

    @Test func aClickOnAPinSelectsItAndNotTheFaceUnderIt() throws {
        let (surface, heard) = try surface(box, three)
        let tip = try #require(surface.project(three[0].point))
        surface.click(at: CGPoint(x: tip.x, y: tip.y + PinMark(number: 1, ink: .zero, ground: .zero).rise))
        #expect(heard.selected == [1] && heard.picked.isEmpty)
        surface.click(at: CGPoint(x: tip.x + 40, y: tip.y))
        #expect(heard.selected == [1] && heard.picked.count == 1)
    }

    @Test(arguments: [false, true]) func draggingAPinMovesItAndLeavesTheCameraAlone(isSent: Bool) throws {
        let (surface, heard) = try surface(box, [pin(1, PinFixtures.picks[0], isSent: isSent)])
        let camera = surface.camera, from = try #require(surface.project(SIMD3(-8, -1.5, 10))), to = try #require(surface.project(SIMD3(6, 3, 10)))
        func mouse(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: surface.convert(point, to: nil), modifierFlags: [], timestamp: 0, windowNumber: 0,
                                            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        // By its head, a little above the spot it is on.
        surface.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: from.x, y: from.y + 18)))
        surface.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: to.x, y: to.y + 18)))
        surface.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: to.x, y: to.y + 18)))
        guard !isSent else { return #expect(heard.moved.isEmpty, "an earlier request's pins stay where they were") }
        let spot = try #require(heard.moved.last)
        #expect(spot.0 == 1 && simd_distance(SIMD3(spot.1.point!), SIMD3(6, 3, 10)) < 0.2)
        #expect(surface.camera == camera && heard.selected.isEmpty)
    }

    // MARK: the keyboard

    @Test func theCrosshairPlacesAPinFromTheKeyboard() throws {
        let (surface, heard) = try surface(box, [], placing: .new)
        let camera = surface.camera
        surface.keyDown(with: try key(arrow(.rightArrow)))
        let first = try #require(surface.aim)
        surface.keyDown(with: try key(arrow(.upArrow), .shift))
        #expect(surface.aim == CGPoint(x: first.x, y: first.y + 1), "Shift goes in small steps")
        #expect(surface.camera == camera && heard.aimed.count == 2)
        surface.keyDown(with: try key("\r"))
        #expect(heard.placed.count == 1 && heard.placed[0] == heard.aimed[1])
        surface.keyDown(with: try key(arrow(.leftArrow), .option))
        #expect(surface.camera != camera, "Option turns the part")
        surface.keyDown(with: try key("\u{1b}"))
        #expect(heard.cancelled == 1 && heard.picked.isEmpty)
    }

    @Test func theBracketKeysGoFromFaceToFace() throws {
        let (surface, heard) = try surface(box, [], placing: .new)
        for _ in 0..<6 { surface.keyDown(with: try key("]")) }
        surface.keyDown(with: try key("\r"))
        #expect(Set(heard.aimed.compactMap { $0?.face }).count == 6, "those at the back and underneath too")
        let last = try #require(heard.placed.first)
        #expect(last == heard.aimed[5])
        // The part has turned so that the spot is in sight.
        let shown = ViewportPin(number: 1, point: last.point!, normal: last.normal)!
        #expect(!SceneRenderer.facesAway(shown, from: surface.camera))
    }

    /// Select Next Face in the menu, which reaches the view by this and not as a key.
    @Test func steppingToAFaceWhilePlacingMovesTheCrosshairAndPlacesNothing() throws {
        let (surface, heard) = try surface(box, [], placing: .new)
        for _ in 0..<3 { surface.stepFace(by: 1) }
        surface.stepFace(by: -1)
        #expect(heard.placed.isEmpty && heard.picked.isEmpty)
        #expect(Set(heard.aimed.compactMap { $0?.face }).count == 3)
        #expect(heard.aimed[3] == heard.aimed[1])
        surface.keyDown(with: try key("\r"))
        #expect(heard.placed == [heard.aimed[3]])
    }

    @Test func theCrosshairBeginsAtThePinThatIsMoved() throws {
        let (surface, _) = try surface(box, three, placing: .moving(2))
        surface.startAiming()
        #expect(surface.aim == surface.project(three[1].point))
        surface.pins.placing = nil
        #expect(surface.aim == nil)
    }

    @Test func pressingAFaceWhilePlacingPutsThePinInItsMiddle() throws {
        let (surface, heard) = try surface(box, [], placing: .new)
        let elements = surface.accessibilityChildren() as? [FaceElement]
        #expect(elements?.count == 6 && elements?[2].accessibilityPerformPress() == true)
        let spot = try #require(heard.placed.first)
        #expect(spot.face == 2 && spot.normal == [0, -1, 0] && simd_distance(SIMD3(spot.point!), SIMD3(0, -10, 5)) < 0.001)
    }

    @Test func anImportedModelTakesAPinAtTheCrosshair() throws {
        let (surface, heard) = try surface(MeshFixtures.plainBox(size: [40, 20, 10]), [], placing: .new)
        #expect((surface.accessibilityChildren()?.first as? FaceElement)?.accessibilityPerformPress() == true)
        surface.keyDown(with: try key(arrow(.rightArrow)))
        surface.keyDown(with: try key("\r"))
        #expect(heard.placed.count == 2 && heard.placed.allSatisfy { $0.face == 0 && $0.point != nil })
        #expect(heard.placed[0] != heard.placed[1])
    }

    // MARK: VoiceOver

    @Test func eachPinIsAButtonBeforeTheFaces() throws {
        let (surface, heard) = try surface(box, three)
        surface.pins.name = { "Pin \($0) here" }
        let children = try #require(surface.accessibilityChildren())
        #expect(children.count == 9)
        let second = try #require(children[1] as? PinElement)
        #expect(second.accessibilityLabel() == "Pin 2 here" && second.accessibilityPerformPress())
        #expect(heard.selected == [2])
    }

    // MARK: how they are drawn

    @Test func aPinBehindThePartIsFaint() throws {
        let renderer = try SceneRenderer.shared.get(), geometry = try MeshGeometry(box, device: renderer.device)
        let surface = try makeSurface(box)
        func isHidden(_ pick: FacePick) -> Bool { renderer.isHidden(pin(1, pick), geometry, camera: surface.camera, lens: surface.lens) }
        for pick in PinFixtures.picks { #expect(!isHidden(pick)) }
        #expect(isHidden(FacePick(face: 3, point: [0, 10, 5], normal: [0, 1, 0])))
        #expect(isHidden(FacePick(face: 4, point: [0, 0, 0], normal: [0, 0, -1])))
        // Without a direction there is still the part in between.
        #expect(isHidden(FacePick(face: 3, point: [0, 10, 5])))
    }

    @Test func theMiddleOfAFaceIsOnTheFace() throws {
        #expect(box.middlePick(of: box.faces[5]).point == [0, 0, 10])
        // Holes, fillets and cylinders, where the middle may be in the air.
        for mesh in [Part.clip, MeshFixtures.dottedBlock] {
            for face in mesh.pickableFaces {
                let pick = mesh.middlePick(of: face), point = SIMD3(pick.point!.map(Float.init))
                var nearest = Float.infinity
                mesh.forEachTriangle(in: face.triStart..<face.triStart + face.triCount) { _, a, b, c in
                    let cross = simd_cross(b - a, c - a), size = simd_length(cross)
                    guard size > 0, [(a, b), (b, c), (c, a)].allSatisfy({ simd_dot(simd_cross($1 - $0, point - $0), cross) >= -0.01 * size * size }) else { return }
                    nearest = min(nearest, abs(simd_dot(point - a, cross / size)))
                }
                #expect(nearest < 0.02, "face \(face.index)")
            }
        }
    }

    // MARK: the picture for the agent

    private func views(_ pins: [ViewportPin]) throws -> [PinPicture.View] {
        let renderer = try SceneRenderer.shared.get()
        return PinPicture.views(of: try MeshGeometry(box, device: renderer.device), pins: pins, from: .init(.isometric), renderer: renderer)
    }

    @Test func thePictureIsFromAsManySidesAsItTakes() throws {
        #expect(try views(three).map { $0.words(front: nil) } == ["From the front and the right, above"])
        let behind = pin(4, FacePick(face: 3, point: [0, 10, 5], normal: [0, 1, 0])), under = pin(5, FacePick(face: 4, point: [0, 0, 0], normal: [0, 0, -1]))
        let both = try views(three + [behind, under])
        #expect(both.count == 2 && both[1].words(front: nil).contains("the back") && both[1].words(front: nil).hasSuffix(", below"), "one that shows both")
    }

    @Test func thePictureNamesSidesFromTheFrontTheDesignMarks() {
        #expect(PinPicture.View(.right).words(front: nil) == "From the right")
        #expect(PinPicture.View(.right).words(front: .plusX) == "From the front")
        for front in PartSide.allCases {
            #expect(PinPicture.View(.front, front: front).words(front: front) == "From the front")
            #expect(PinPicture.View(.isometric, front: front).words(front: front) == "From the front and the right, above")
        }
    }

    @Test func thePictureIsAPNGWithThePinsOnIt() throws {
        let controller = ViewportController()
        func picture(_ pins: [ViewportPin]) throws -> CGImage {
            let data = try #require(controller.pinPicture(of: box, pins: pins))
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            #expect(CGImageSourceGetType(source) as String? == "public.png")
            return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        }
        let with = try picture(three), without = try picture([])
        #expect(with.width == 900 && with.height == 700)
        let share = Pixels(with).shareDiffering(from: Pixels(without), tolerance: 30)
        #expect(share > 0.003 && share < 0.03, "\(share)")
        if let folder = ProcessInfo.processInfo.environment["THREEDPO_PIN_PICTURES"] {
            let behind = pin(4, FacePick(face: 3, point: [0, 10, 5], normal: [0, 1, 0]))
            try writePNG(picture(three + [behind]), to: URL(filePath: folder).appending(component: "agent-picture.png"))
        }
    }
}
