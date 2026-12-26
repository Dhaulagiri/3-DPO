import AppKit
import Core
import simd
import Testing
import TestSupport
@testable import Viewport

/// The sliced print in place of the part.
@MainActor @Suite struct LayerTests {
    private static let size = [40.0, 20, 10]
    private let box = MeshFixtures.box(size: size)
    private static let two = LayerFixtures.box(size: size, copies: [[0, 0], [-46, 0]], topFrom: 8, supportsTo: 6)

    private func surface(_ print: PrintLayers = two, copies: [SIMD2<Float>] = [[-46, 0]], layer: Int = .max) throws -> ViewportSurface {
        let surface = try makeSurface(box, size: NSSize(width: 640, height: 400))
        surface.copies = copies
        surface.layers = ViewportLayers(print: print, layer: layer, colours: [1: "#E8A13A", 2: "#2358C9"])
        surface.fit()
        return surface
    }

    @Test func theyStandWhereThePartAndItsCopiesDo() throws {
        let surface = try surface(), geometry = try #require(surface.layerGeometry)
        let parts = Box(low: [-66, -10, 0], high: [20, 10, 10]), shift = geometry.shift(under: parts)
        #expect(simd_distance(geometry.print.object.low + SIMD2(shift.x, shift.y), [-66, -10]) < 0.01)
        #expect(simd_distance(geometry.print.object.high + SIMD2(shift.x, shift.y), [20, 10]) < 0.01)
        let all = geometry.box(under: parts)
        #expect(all.high.x > 30 && all.high.y > 30 && abs(all.high.z - 10) < 0.01, "the support and the prime tower")
        #expect(all.corners.allSatisfy { surface.project($0).map(surface.bounds.contains) ?? false }, "and all of it is in view")
        // The same place on the part and on what is printed there, seen from above.
        surface.show(.top)
        let layers = Pixels(try surface.drawnImage())
        let corner = try #require(surface.project([20, 10, 10]))
        func isPrinted(_ dx: Double, _ dy: Double) -> Bool {
            let colour = layers.colour(x: Int((corner.x + dx) * 2), y: Int((400 - corner.y - dy) * 2))
            return colour.z > colour.x + 40  // in the second filament, blue
        }
        #expect(isPrinted(-3, -3) && !isPrinted(3, -3) && !isPrinted(-3, 3))
    }

    @Test func fewerLayersAreLessOfThePrint() throws {
        func ink(_ surface: ViewportSurface) throws -> Pixels { Pixels(try surface.drawnImage()) }
        let whole = try surface(), base = try ink(whole)
        #expect(base.shareDiffering(from: try ink(whole), tolerance: 0) == 0)
        let camera = whole.camera
        for layer in [0, 20, 48] {
            whole.layers?.layer = layer
            #expect(try ink(whole).shareDiffering(from: base, tolerance: 8) > 0.005, "\(layer)")
        }
        #expect(whole.camera == camera, "the view stays put as the slider moves")
        whole.layers = ViewportLayers(print: Self.two, layer: .max, hidden: [.support], colours: [1: "#E8A13A", 2: "#2358C9"])
        #expect(try ink(whole).shareDiffering(from: base, tolerance: 8) > 0.005)
    }

    @Test func theLastLayerIsNeverPastTheEnd() {
        #expect(ViewportLayers(print: Self.two, layer: .max).layer == 49 && ViewportLayers(print: Self.two, layer: -3).layer == 0)
    }

    @Test func nothingIsPickedAndTheBracketKeysStepLayers() throws {
        let surface = try surface()
        var steps: [Int] = [], picks = 0
        surface.layers = ViewportLayers(print: Self.two, layer: 10) { steps.append($0) }
        surface.onPick = { _ in picks += 1 }
        surface.pins.pins = [ViewportPin(number: 1, point: [0, 0, 10], normal: [0, 0, 1])!]
        surface.hasSelection = true
        let middle = CGPoint(x: 320, y: 200)
        #expect(surface.pick(at: middle) == nil && surface.pin(at: surface.project([0, 0, 10])!) == nil)
        surface.click(at: middle)
        for key in ["]", "[", "\u{1b}"] {
            surface.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                                   characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0)!)
        }
        surface.choose(box.faces[0])
        #expect(steps == [1, -1] && picks == 0)
        #expect(surface.accessibilityChildren()?.isEmpty == true && surface.accessibilityHelp() == ViewportSurface.layersHelp)

        surface.layers = nil
        #expect(surface.pick(at: surface.project([0, 0, 10])!)?.face == 5)
        #expect(surface.accessibilityChildren()?.count == 7 && surface.accessibilityHelp() == ViewportSurface.facesHelp)
    }

    /// While a large print is turned its insides are drawn only near the layer that is looked at.
    @Test func aLargePrintIsTheSameFromOutsideWhileItTurns() throws {
        let print = LayerFixtures.box(size: [200, 200, 100])
        #expect(print.lineCount > 50_000 && LayerGeometry.large == 300_000)
        let device = try SceneRenderer.shared.get().device
        #expect(try LayerGeometry(print, device: device).outside == nil)
        let outside = try #require(LayerGeometry.outside(of: print, device: device))
        #expect(outside.ends.count == print.layers.count && outside.ends.last! < print.lineCount)
        #expect(outside.lines.length == outside.ends.last! * PrintLayers.bytesPerLine)
        #expect((0..<outside.ends.last!).allSatisfy { outside.lines.contents().load(fromByteOffset: $0 * 16 + 14, as: UInt8.self) != 2 })
    }

    /// As in `Images`, which says how to make the references again.
    @Test(arguments: ViewportAppearance.allCases)
    func matchesReference(_ appearance: ViewportAppearance) throws {
        let surface = try surface(layer: 27)
        surface.look = appearance
        let image = try surface.drawnImage(), name = "layers-\(appearance.rawValue).png"
        if ProcessInfo.processInfo.environment["UPDATE_VIEWPORT_REFERENCES"] != nil {
            return try writePNG(image, to: URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Resources/references/\(name)"))
        }
        let share = Pixels(image).shareDiffering(from: Pixels(try readPNG(Part.resources.appending(path: "references/\(name)"))), tolerance: Images.tolerance)
        #expect(share < Images.allowedShare)
    }
}

/// A look at real slices, for whoever changes how layers are drawn: skipped unless
/// `LAYERS_MODEL` names a .pkvm, `LAYERS_PRINT` its .pklr and `LAYERS_OUT` where the picture goes.
@MainActor @Suite struct RealLayers {
    @Test func draw() throws {
        let env = ProcessInfo.processInfo.environment
        guard let model = env["LAYERS_MODEL"], let file = env["LAYERS_PRINT"], let out = env["LAYERS_OUT"] else { return }
        let print = try PrintLayers(contentsOf: URL(filePath: file))
        let mesh = try ViewportMesh(contentsOf: URL(filePath: model))
        let surface = try makeSurface(mesh, size: NSSize(width: 1100, height: 750))
        if env["LAYERS_DARK"] != nil { surface.look = .dark }
        surface.layers = ViewportLayers(print: print, layer: env["LAYERS_AT"].flatMap(Int.init) ?? .max, colours: [1: env["LAYERS_COLOUR"] ?? "#E8A13A", 2: "#222222"])
        if let zoom = env["LAYERS_ZOOM"].flatMap(Float.init) { surface.zoom(zoom) }
        try writePNG(surface.drawnImage(), to: URL(filePath: out))
    }
}

extension ViewportSurface {
    /// How long the GPU takes for what the view shows, at two pixels to the point.
    @MainActor func gpuMilliseconds(isMoving: Bool = false) throws -> Double {
        let renderer = try SceneRenderer.shared.get(), pixels = SIMD2(Float(bounds.width * 2), Float(bounds.height * 2))
        func texture(_ format: MTLPixelFormat) throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: Int(pixels.x), height: Int(pixels.y), mipmapped: false)
            (descriptor.textureType, descriptor.sampleCount) = (.type2DMultisample, SceneRenderer.sampleCount)
            (descriptor.usage, descriptor.storageMode) = (.renderTarget, .private)
            return try #require(renderer.device.makeTexture(descriptor: descriptor))
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = try texture(SceneRenderer.colorFormat)
        pass.colorAttachments[0].loadAction = .clear
        pass.depthAttachment.texture = try texture(SceneRenderer.depthFormat)
        pass.depthAttachment.loadAction = .clear
        let geometry = try MeshGeometry(mesh!, copies: copies, layers: layerGeometry, device: renderer.device)
        let commands = try #require(renderer.queue.makeCommandBuffer()), encoder = try #require(commands.makeRenderCommandEncoder(descriptor: pass))
        let shot = SceneRenderer.Shot(camera: camera, lens: lens, scale: 2, theme: theme, showsBed: true, isMoving: isMoving, layers: layers)
        renderer.encode(geometry, shot, pixels: pixels, into: encoder)
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        #expect(commands.error == nil)
        return (commands.gpuEndTime - commands.gpuStartTime) * 1000
    }

    /// What the view shows, drawn without a window.
    @MainActor func drawnImage() throws -> CGImage {
        let renderer = try SceneRenderer.shared.get()
        let shot = SceneRenderer.Shot(camera: camera, lens: lens, scale: 2, theme: theme, highlight: highlight, bodyColours: bodyColours, showsBed: true, layers: layers)
        return try renderer.image(MeshGeometry(mesh!, copies: copies, layers: layerGeometry, device: renderer.device), shot,
                                  width: Int(bounds.width * 2), height: Int(bounds.height * 2))
    }
}
