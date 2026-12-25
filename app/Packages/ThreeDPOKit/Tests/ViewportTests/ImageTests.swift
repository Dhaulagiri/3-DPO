import AppKit
import Core
import Testing
import simd
import TestSupport
@testable import Viewport

/// Off-screen images against the references in `Resources/references`. To make them again after
/// a deliberate change, run
///
///     UPDATE_VIEWPORT_REFERENCES=1 swift test --filter ViewportTests.Images
///
/// from the package folder, look at every changed picture, and commit them.
@Suite struct Images {
    enum Sample: String, CaseIterable {
        case clip, plate, plainBox = "plain-box", nameTag = "name-tag", dot

        var mesh: ViewportMesh {
            switch self {
            case .clip: Part.clip
            case .plate: Part.plate
            case .nameTag: MeshFixtures.nameTag
            case .dot: MeshFixtures.dottedBlock
            case .plainBox: MeshFixtures.plainBox(size: [40, 20, 10])
            }
        }
        /// The clip shows the bed and a coloured face, and the dotted block a face selected on a part
        /// in several colours. The others are the plain picture for a preview.
        var highlight: Int? { [.clip, .dot].contains(self) ? 8 : nil }
    }

    /// The same GPU draws the same bytes every time, but another Mac's may round differently, so
    /// up to 0.5% of the pixels may differ by more than 8 levels of 255.
    static let tolerance = 8
    static let allowedShare = 0.005

    @Test(arguments: Sample.allCases, ViewportAppearance.allCases)
    func matchesReference(_ sample: Sample, _ appearance: ViewportAppearance) throws {
        let image = try ViewportImage.render(sample.mesh, width: 640, height: 400, appearance: appearance,
                                             highlight: sample.highlight, showsBed: sample == .clip)
        let name = "\(sample.rawValue)-\(appearance.rawValue).png"
        if ProcessInfo.processInfo.environment["UPDATE_VIEWPORT_REFERENCES"] != nil {
            try writePNG(image, to: URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Resources/references/\(name)"))
            return
        }
        let reference = try readPNG(Part.resources.appending(path: "references/\(name)"))
        let share = Pixels(image).shareDiffering(from: Pixels(reference), tolerance: Self.tolerance)
        if share > Self.allowedShare {
            let drawn = FileManager.default.temporaryDirectory.appending(path: "viewport-tests/\(name)")
            try writePNG(image, to: drawn)
            Issue.record("\(name): \(share * 100)% of the pixels differ. What was drawn is in \(drawn.path)")
        }
    }

    /// The comparison has to notice the changes it is there for.
    @Test func theToleranceStillSeesRealChanges() throws {
        func draw(_ appearance: ViewportAppearance = .light, view: StandardView? = nil, highlight: Int? = 8, bed: Bool = true) throws -> Pixels {
            Pixels(try ViewportImage.render(Part.clip, width: 640, height: 400, appearance: appearance, view: view, highlight: highlight, showsBed: bed))
        }
        let base = try draw()
        #expect(base.shareDiffering(from: try draw(), tolerance: 0) == 0)
        for other in [try draw(.dark), try draw(view: .front), try draw(highlight: nil), try draw(highlight: 9), try draw(bed: false)] {
            #expect(base.shareDiffering(from: other, tolerance: Self.tolerance) > Self.allowedShare)
        }
    }

    /// The pictures of the iterations and in the Finder are drawn without naming a view.
    @Test func aPictureIsFromWhereThePartOpens() throws {
        func draw(_ front: PartSide?, _ view: StandardView? = nil) throws -> Pixels {
            Pixels(try ViewportImage.render(MeshFixtures.box(size: [40, 20, 10], front: front), width: 200, height: 200, appearance: .light, view: view))
        }
        #expect(try draw(nil).shareDiffering(from: draw(nil, .isometric), tolerance: 0) == 0)
        #expect(try draw(.minusY).shareDiffering(from: draw(nil), tolerance: Self.tolerance) > 0.05)
        // The box looks the same from opposite sides, in the same light, and different from the next one.
        #expect(try draw(.plusX).shareDiffering(from: draw(.minusX), tolerance: Self.tolerance) < Self.allowedShare)
        #expect(try draw(.plusX).shareDiffering(from: draw(.minusY), tolerance: Self.tolerance) > 0.05)
    }

    @Test func standardViewsLookFromTheRightSide() throws {
        // 40 wide, 20 deep, 10 high: each view shows a rectangle of its own proportions.
        let mesh = MeshFixtures.box(size: [40, 20, 10])
        let nothing = try ViewportMesh(positions: [], normals: [], indices: [], faces: [], isCAD: false)
        let ground = Pixels(try ViewportImage.render(nothing, width: 400, height: 400, appearance: .light))
        for (view, proportion) in [(StandardView.top, 2.0), (.front, 4.0), (.right, 2.0)] {
            let picture = Pixels(try ViewportImage.render(mesh, width: 400, height: 400, appearance: .light, view: view))
            let columns = (0..<400).filter { picture.difference(ground, x: $0, y: 200) > 8 }.count
            let rows = (0..<400).filter { picture.difference(ground, x: 200, y: $0) > 8 }.count
            #expect(abs(Double(columns) / Double(rows) - proportion) < 0.15, "\(view.rawValue): \(columns) × \(rows)")
            #expect(columns > 340, "the part fills the picture")
        }
    }

    /// In colours that cannot be mistaken: a blue ground, a green line and a red part, which never
    /// touches the ground. The clip has rounded corners, where faces meet at sharp edges.
    @Test func theOutlineHasNoGaps() throws {
        var look = ViewportLook(), palette = look.light
        (palette.background, palette.glow) = (SIMD4(0, 0, 1, 1), SIMD4(0, 0, 1, 1))
        (palette.part, palette.edge) = (SIMD4(1, 0, 0, 1), SIMD4(0, 1, 0, 1))
        look.light = palette
        let renderer = try SceneRenderer.shared.get(), lens = Lens(width: 960, height: 640)
        for view in [StandardView.isometric, .front, .right] {
            var camera = OrbitCamera()
            camera.look(view)
            camera.frame(Part.clip.box, lens: lens)
            let shot = SceneRenderer.Shot(camera: camera, lens: lens, scale: 2, theme: ViewportTheme(.light, style: look), highlight: nil, showsBed: false)
            let picture = Pixels(try renderer.image(MeshGeometry(Part.clip, device: renderer.device), shot, width: 960, height: 640))
            var gaps = 0
            for y in 0..<639 {
                for x in 0..<959 {
                    let here = picture.colour(x: x, y: y)
                    for next in [picture.colour(x: x + 1, y: y), picture.colour(x: x, y: y + 1)] {
                        // Neither has any green in it to speak of, and they are of different kinds.
                        if max(here.y, next.y) < 60, (here.x > here.z) != (next.x > next.z) { gaps += 1 }
                    }
                }
            }
            #expect(gaps == 0, "\(view.rawValue)")
        }
    }

    @Test func smallAndOddSizesAndEmptyMeshes() async throws {
        // From another thread, at a thumbnail's size.
        let small = try await Task.detached { try ViewportImage.render(Part.clip, width: 33, height: 32, appearance: .dark) }.value
        #expect((small.width, small.height) == (33, 32))
        let empty = try ViewportMesh(positions: [], normals: [], indices: [], faces: [], isCAD: false)
        #expect(try ViewportImage.render(empty, width: 64, height: 64, appearance: .light).width == 64)
        #expect(throws: ViewportError.imageSize) { try ViewportImage.render(Part.clip, width: 0, height: 10, appearance: .light) }
        #expect(throws: ViewportError.imageSize) { try ViewportImage.render(Part.clip, width: 20_000, height: 10, appearance: .light) }
    }
}

@Suite struct EdgeLines {
    @Test func thinningStaysWithinItsTolerance() {
        let circle = (0...2000).map { i in
            let angle = Float(i) / 2000 * 2 * .pi
            return SIMD3<Float>(10 * cos(angle), 10 * sin(angle), 0)
        }
        let kept = ViewportMesh.thinned(circle[...])
        #expect(kept.count > 50 && kept.count < 200)
        #expect(kept.first == circle.first && kept.last == circle.last)
        for (a, b) in zip(kept, kept.dropFirst()) {
            #expect(simd_length((a + b) / 2) > 10 - 0.0025)
        }
        // A tessellation that is coarse already, and a line back to its start, keep every corner.
        let square: [SIMD3<Float>] = [[0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0], [0, 0, 0]]
        #expect(ViewportMesh.thinned(square[...]) == square)
        #expect(ViewportMesh.thinned(square[1..<3]) == [square[1], square[2]])
    }

    @Test func plainMeshesHaveNoEdgesAndSeamsAreLeftOut() {
        #expect(MeshFixtures.box(size: [1, 1, 1]).edgeSegments.count == 24)
        #expect(MeshFixtures.plainBox(size: [1, 1, 1]).edgeSegments.isEmpty)
        #expect(Part.clip.edges.contains { $0.seam })
    }
}

/// A part in several colours.
@Suite struct BodyColours {
    /// The box's top is on the second body, and in the view from above it is all there is.
    private static func box(top: String?, sides: String? = "#F7F3E8") -> ViewportMesh {
        MeshFixtures.box(size: [40, 40, 40], bodies: [.init(label: "block", colour: sides), .init(label: "lid", colour: top)])
    }

    private static func draw(_ mesh: ViewportMesh, _ appearance: ViewportAppearance = .light, highlight: Int? = nil, colours: [String?]? = nil) throws -> Pixels {
        let renderer = try SceneRenderer.shared.get()
        var camera = OrbitCamera()
        let lens = Lens(width: 200, height: 200)
        camera.look(.top)
        camera.frame(mesh.box, lens: lens)
        let shot = SceneRenderer.Shot(camera: camera, lens: lens, scale: 1, theme: ViewportTheme(appearance), highlight: highlight,
                                      bodyColours: colours, showsBed: false)
        return Pixels(try renderer.image(MeshGeometry(mesh, device: renderer.device), shot, width: 200, height: 200))
    }

    @Test func eachBodyIsDrawnInItsOwnColour() throws {
        let runs = Self.box(top: "#00AE42").bodyRuns
        #expect(runs.map(\.triangles) == [0..<10, 10..<12] && runs.map(\.body) == [0, 1])
        #expect(MeshFixtures.box(size: [1, 1, 1]).bodyRuns.count == 1)
        let green = try Self.draw(Self.box(top: "#00AE42")), blue = try Self.draw(Self.box(top: "#0A2CA5"))
        #expect(green.difference(blue, x: 100, y: 100) > 60)
        // Changed since the mesh was made, before it is made again.
        #expect(try Self.draw(Self.box(top: "#00AE42"), colours: ["#F7F3E8", "#0A2CA5"]).shareDiffering(from: blue, tolerance: 0) == 0)
    }

    @Test(arguments: ViewportAppearance.allCases)
    func aBodyWithoutAColourLooksAsAPartInOneFilamentDoes(appearance: ViewportAppearance) throws {
        let plain = try Self.draw(MeshFixtures.box(size: [40, 40, 40]), appearance)
        #expect(plain.shareDiffering(from: try Self.draw(Self.box(top: nil, sides: nil), appearance), tolerance: 0) == 0)
    }

    /// The edges are ink, so a body as dark has to be drawn lighter than it is.
    @Test func edgesShowOnABlackBody() {
        for palette in [ViewportLook.standard.light, ViewportLook.standard.dark] {
            #expect(ViewportLook.standard.body("#000000")!.min() == ViewportLook.standard.darkestBody)
            #expect(ViewportLook.standard.darkestBody > [palette.edge.x, palette.edge.y, palette.edge.z].max()! + 0.05)
        }
        #expect(ViewportLook.standard.body("#FF6A13")!.x == 1)
        for wrong in [nil, "", "orange", "#FF", "#GG0000"] { #expect(ViewportLook.standard.body(wrong) == nil) }
    }

    /// On a body of the very orange a selected face is filled with, and on the lightest and darkest.
    @Test(arguments: ["#FF8F29", "#FF8A21", "#FFFFFF", "#000000", "#B84A00"], ViewportAppearance.allCases)
    func aSelectedFaceShowsOnAnyColour(colour: String, appearance: ViewportAppearance) throws {
        let before = try Self.draw(Self.box(top: colour), appearance), after = try Self.draw(Self.box(top: colour), appearance, highlight: 5)
        #expect(after.shareDiffering(from: before, tolerance: 60) > 0.15)
        // The face itself is hatched: along a line through it, light and dark take turns.
        let row = (60..<140).map { after.brightness(x: $0, y: 100) }
        #expect(row.max()! - row.min()! > 60)
    }
}
