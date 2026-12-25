import AppKit
import Core
import ImageIO
import UniformTypeIdentifiers
import simd

extension ViewportController {
    /// The part with its pins, for an agent to look at, as PNG data: from where the user is looking,
    /// and from as many other sides as it takes to see every pin. `nil` if it cannot be drawn.
    ///
    /// - Parameter mesh: The part the pins were put on, which may not be the one on screen.
    public func pinPicture(of mesh: ViewportMesh, pins: [ViewportPin], highlight: Int? = nil, bodyColours: [String?]? = nil) -> Data? {
        let angles = surface.map { PinPicture.View(azimuth: $0.camera.azimuth, elevation: $0.camera.elevation) }
        guard let image = try? PinPicture.render(mesh, pins: pins, from: angles ?? .init(.isometric, front: mesh.front), highlight: highlight, bodyColours: bodyColours) else { return nil }
        let data = NSMutableData()
        guard let file = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(file, image, nil)
        return CGImageDestinationFinalize(file) ? data as Data : nil
    }
}

enum PinPicture {
    struct View: Equatable {
        var azimuth, elevation: Float

        init(azimuth: Float, elevation: Float) { (self.azimuth, self.elevation) = (azimuth, elevation) }
        init(_ view: StandardView, front: PartSide? = nil) { (azimuth, elevation) = view.angles(front: front) }

        /// "From the front and the right, above": which sides of the part are seen,
        /// named from the front its design marks.
        func words(front: PartSide?) -> String {
            if elevation > 1.45 { return "From above" }
            if elevation < -1.45 { return "From below" }
            let turned = azimuth - Float((front ?? .usualFront).quarterTurns) * .pi / 2
            let x = cos(turned), y = sin(turned)
            let sides = [y < -0.38 ? "the front" : y > 0.38 ? "the back" : nil, x < -0.38 ? "the left" : x > 0.38 ? "the right" : nil].compactMap(\.self)
            return "From " + sides.joined(separator: " and ") + (elevation > 0.15 ? ", above" : elevation < -0.15 ? ", below" : "")
        }
    }

    static let size = CGSize(width: 900, height: 700)
    /// The most sides it is drawn from.
    static let mostViews = 6

    /// Every other side it may be drawn from: the eight corners, then straight at each side.
    private static let others: [View] = {
        let tilt = StandardView.isometric.angles().elevation
        let corners = [tilt, -tilt].flatMap { elevation in [-1, 1, 3, -3].map { View(azimuth: Float($0) * .pi / 4, elevation: elevation) } }
        return corners + [View(.front), View(.right), View(azimuth: .pi / 2, elevation: 0), View(azimuth: .pi, elevation: 0), View(.top), View(azimuth: -.pi / 2, elevation: -.pi / 2)]
    }()

    private static func camera(_ view: View, _ mesh: ViewportMesh, _ lens: Lens) -> OrbitCamera {
        var camera = OrbitCamera()
        (camera.azimuth, camera.elevation) = (view.azimuth, view.elevation)
        camera.frame(mesh.box, lens: lens)
        return camera
    }

    /// The part is drawn to leave room for a pin above its highest point, and for the words.
    private static var lens: Lens {
        Lens(width: Float(size.width), height: Float(size.height), top: 90, left: 40, bottom: 30, right: 40)
    }

    /// The first view, and then each that shows the most of the pins not seen yet.
    static func views(of geometry: MeshGeometry, pins: [ViewportPin], from first: View, renderer: SceneRenderer) -> [View] {
        func seen(_ view: View, _ pins: [ViewportPin]) -> Set<Int> {
            let camera = camera(view, geometry.mesh, lens)
            return Set(pins.filter { !renderer.isHidden($0, geometry, camera: camera, lens: lens) }.map(\.number))
        }
        var views = [first], left = pins, isFirst = true
        var candidates = others
        while views.count < mostViews {
            if isFirst {
                let found = seen(first, left)
                left.removeAll { found.contains($0.number) }
                isFirst = false
            }
            guard !left.isEmpty else { break }
            var best: (view: View, seen: Set<Int>)?
            for view in candidates {
                let found = seen(view, left)
                if found.count > best?.seen.count ?? 0 { best = (view, found) }
                if found.count == left.count { break }
            }
            guard let best else { break }
            views.append(best.view)
            candidates.removeAll { $0 == best.view }
            left.removeAll { best.seen.contains($0.number) }
        }
        return views
    }

    static func render(_ mesh: ViewportMesh, pins: [ViewportPin], from first: View, highlight: Int?, bodyColours: [String?]?) throws -> CGImage {
        let renderer = try SceneRenderer.shared.get()
        let geometry = try MeshGeometry(mesh, device: renderer.device), theme = ViewportTheme(.light)
        let views = views(of: geometry, pins: pins, from: first, renderer: renderer)
        let columns = views.count == 1 ? 1 : 2, rows = (views.count + columns - 1) / columns
        let (width, height) = (Int(size.width), Int(size.height))
        guard let context = CGContext(data: nil, width: width * columns, height: height * rows, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw ViewportError.outOfMemory }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width * columns, height: height * rows))
        let ink = theme.palette.marks, inkColour = CGColor(srgbRed: CGFloat(ink.x), green: CGFloat(ink.y), blue: CGFloat(ink.z), alpha: 1)
        for (index, view) in views.enumerated() {
            let camera = camera(view, mesh, lens)
            let shot = SceneRenderer.Shot(camera: camera, lens: lens, scale: 1.5, theme: theme, highlight: highlight, bodyColours: bodyColours, showsBed: true)
            let place = CGRect(x: index % columns * width, y: (rows - 1 - index / columns) * height, width: width, height: height)
            context.saveGState()
            context.clip(to: place)
            context.draw(try renderer.image(geometry, shot, width: width, height: height), in: place)
            let marks = pins.map { pin in
                (pin, PinMark(number: pin.number, isHidden: renderer.isHidden(pin, geometry, camera: camera, lens: lens), ink: ink, ground: theme.palette.glow))
            }
            for (pin, mark) in marks.sorted(by: { simd_distance($0.0.point, camera.eye) > simd_distance($1.0.point, camera.eye) }) {
                guard let tip = lens.project(pin.point, from: camera) else { continue }
                context.saveGState()
                context.translateBy(x: place.minX + tip.x, y: place.minY + tip.y)
                context.scaleBy(x: 1.5, y: 1.5)
                mark.draw(in: context)
                context.restoreGState()
            }
            let words = view.words(front: mesh.front) + (marks.contains { $0.1.isHidden } ? ". A faint pin is behind the part." : "")
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: words, attributes: [
                .font: NSFont.systemFont(ofSize: 20, weight: .semibold), .foregroundColor: NSColor(cgColor: inkColour) ?? .black]))
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: place.minX + 20, y: place.maxY - 34)
            CTLineDraw(line, context)
            context.restoreGState()
            if views.count > 1 {
                context.setStrokeColor(inkColour)
                context.setLineWidth(1)
                context.stroke(place.insetBy(dx: 0.5, dy: 0.5))
            }
        }
        guard let image = context.makeImage() else { throw ViewportError.outOfMemory }
        return image
    }
}
