import AppKit
import Core
import simd

/// A numbered pin as the 3D view shows it.
public struct ViewportPin: Equatable, Sendable, Identifiable {
    public var number: Int
    /// Where its tip is, in millimetres.
    public var point: SIMD3<Float>
    /// The way the surface faces there, which says whether the pin is on the far side of the part.
    public var normal: SIMD3<Float>?
    public var isSelected: Bool
    /// It went with an earlier request: it is drawn hollow, and cannot be moved.
    public var isSent: Bool

    public var id: Int { number }

    /// `nil` for a point that is not three numbers.
    public init?(number: Int, point: [Double], normal: [Double]?, isSelected: Bool = false, isSent: Bool = false) {
        guard point.count == 3 else { return nil }
        self.number = number
        self.point = SIMD3(point.map(Float.init))
        self.normal = normal.flatMap { $0.count == 3 ? SIMD3($0.map(Float.init)) : nil }
        self.isSelected = isSelected
        self.isSent = isSent
    }
}

/// The pins of a 3D view, and what is to happen when they are worked with.
@MainActor
public struct ViewportPins {
    public enum Placing: Equatable, Sendable { case new, moving(Int) }

    public var pins: [ViewportPin] = []
    /// The next click on the part, or Return at the crosshair, says where a pin goes, and does not
    /// pick a face.
    public var placing: Placing?
    /// What VoiceOver calls a pin.
    public var name: (Int) -> String = { "Pin \($0)" }
    /// Where a pin goes, while one is being placed.
    public var onPlace: (FacePick) -> Void = { _ in }
    /// A pin was dragged to another spot. Called all along the way.
    public var onMove: (Int, FacePick) -> Void = { _, _ in }
    public var onSelect: (Int) -> Void = { _ in }
    /// What is under the crosshair now that the keyboard has moved it.
    public var onAim: (FacePick?) -> Void = { _ in }
    /// Escape was pressed while a pin was being placed.
    public var onCancel: () -> Void = {}

    public init() {}
}

/// How a pin is drawn: a drop of ink whose tip is on the spot, with its number in it, and a rim of
/// the ground's colour round it as the sizes beside the part have. It is ink and never orange, which
/// is for the selected face. The same drawing goes on the screen and into the picture for the agent.
struct PinMark: Equatable {
    static let radius: CGFloat = 11, selectedRadius: CGFloat = 13, rim: CGFloat = 2
    /// The most a pin reaches from its tip, up and to either side.
    static let height: CGFloat = 46, halfWidth: CGFloat = 20

    var number: Int
    var isSelected = false
    var isSent = false
    /// It is on the far side of the part, or behind some of it.
    var isHidden = false
    var ink, ground: SIMD4<Float>

    var radius: CGFloat { isSelected ? Self.selectedRadius : Self.radius }
    /// From the tip up to the middle of the head.
    var rise: CGFloat { radius * 1.75 }

    /// Draws it with its tip at the origin, in a context whose y goes up.
    func draw(in context: CGContext) {
        func colour(_ c: SIMD4<Float>) -> NSColor { NSColor(srgbRed: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1) }
        let ink = colour(ink), ground = colour(ground)
        context.saveGState()
        defer { context.restoreGState() }
        // As one picture, so that the lines under a faint pin do not add up.
        context.setAlpha(isHidden ? 0.38 : 1)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        defer { context.endTransparencyLayer() }
        context.setLineJoin(.round)
        let shape = outline
        func stroke(_ width: CGFloat, _ colour: NSColor) {
            context.addPath(shape)
            context.setStrokeColor(colour.cgColor)
            context.setLineWidth(width)
            context.strokePath()
        }
        // The selected one has a second line round it.
        if isSelected {
            stroke(4 * Self.rim + 5, ground)
            stroke(2 * Self.rim + 5, ink)
        }
        stroke(2 * Self.rim + (isSent ? 3 : 0), ground)
        if isSent { stroke(3, ink) }
        context.addPath(shape)
        context.setFillColor((isSent ? ground : ink).cgColor)
        context.fillPath()

        let font = NSFont.systemFont(ofSize: radius * 1.25, weight: .bold, width: .condensed)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "\(number)", attributes: [.font: font, .foregroundColor: isSent ? ink : ground]))
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: -width / 2, y: rise - font.capHeight / 2)
        CTLineDraw(line, context)
    }

    /// A circle drawn out to a point at the origin.
    private var outline: CGPath {
        let path = CGMutablePath(), angle = asin(radius / rise)
        path.move(to: .zero)
        path.addArc(center: CGPoint(x: 0, y: rise), radius: radius, startAngle: -angle, endAngle: .pi + angle, clockwise: false)
        path.closeSubpath()
        return path
    }

    /// Whether a point, given from the tip, is on the pin or right beside it.
    func contains(_ point: CGPoint) -> Bool {
        hypot(point.x, point.y - rise) <= radius + 3 || (abs(point.x) <= 4 && (-2...rise).contains(point.y))
    }
}

/// The pins over the part, as layers of the 3D view.
final class PinsLayer: CALayer {
    private final class PinLayer: CALayer {
        var mark: PinMark? { didSet { if mark != oldValue { setNeedsDisplay() } } }

        override func draw(in context: CGContext) {
            context.translateBy(x: PinMark.halfWidth, y: 4)
            mark?.draw(in: context)
        }

        override func action(forKey event: String) -> (any CAAction)? { nil }
    }

    private var layers: [PinLayer] = []

    override func action(forKey event: String) -> (any CAAction)? { nil }

    /// - Parameter marks: Each with where its tip is in the view, the farthest first.
    func show(_ marks: [(mark: PinMark, tip: CGPoint)], scale: CGFloat) {
        while layers.count > marks.count { layers.removeLast().removeFromSuperlayer() }
        while layers.count < marks.count {
            let layer = PinLayer()
            addSublayer(layer)
            layers.append(layer)
        }
        for (layer, (mark, tip)) in zip(layers, marks) {
            if layer.contentsScale != scale { layer.contentsScale = scale; layer.setNeedsDisplay() }
            layer.frame = CGRect(x: tip.x - PinMark.halfWidth, y: tip.y - 4, width: 2 * PinMark.halfWidth, height: PinMark.height + 4)
            layer.mark = mark
            layer.displayIfNeeded()
        }
    }
}

/// Where the keyboard would put a pin: a cross with a ring round its middle.
final class CrosshairLayer: CAShapeLayer {
    private let line = CAShapeLayer()

    override init() {
        super.init()
        let path = CGMutablePath()
        path.addEllipse(in: CGRect(x: -7, y: -7, width: 14, height: 14))
        for (x, y) in [(1.0, 0.0), (-1, 0), (0, 1), (0, -1)] {
            path.move(to: CGPoint(x: x * 3, y: y * 3))
            path.addLine(to: CGPoint(x: x * 16, y: y * 16))
        }
        for (layer, width) in [(self, 6.0), (line, 2.0)] {
            layer.path = path
            layer.fillColor = nil
            layer.lineWidth = width
            layer.lineCap = .round
        }
        addSublayer(line)
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("not used") }
    override func action(forKey event: String) -> (any CAAction)? { nil }

    func dress(ink: CGColor, ground: CGColor) {
        strokeColor = ground
        line.strokeColor = ink
    }
}

extension ViewportMesh {
    /// The pick for the middle of a face, where a pin goes that is put on a face and not at a spot.
    /// The middle of its largest triangle where the face is not there in its middle: round a hole, or
    /// on a cylinder.
    func middlePick(of face: Face) -> FacePick {
        let triangles = face.triStart..<face.triStart + face.triCount
        var sum = SIMD3<Float>.zero, area: Float = 0
        forEachTriangle(in: triangles) { _, a, b, c in
            let size = simd_length(simd_cross(b - a, c - a))
            sum += (a + b + c) / 3 * size
            area += size
        }
        let fallback = representativePick(of: face)
        guard area > 0 else { return fallback }
        let middle = sum / area
        var found: FacePick?
        forEachTriangle(in: triangles) { _, a, b, c in
            let cross = simd_cross(b - a, c - a), size = simd_length(cross)
            guard found == nil, size > 0 else { return }
            let normal = cross / size
            guard abs(simd_dot(middle - a, normal)) < 0.01 else { return }
            let inside = [(a, b), (b, c), (c, a)].allSatisfy { simd_dot(simd_cross($1 - $0, middle - $0), normal) >= -1e-3 * size }
            if inside { found = FacePick(face: face.index, point: middle, normal: normal) }
        }
        return found ?? fallback
    }
}

extension SceneRenderer {
    /// Whether the part itself or a copy of it is between the eye and a pin's tip.
    func isHidden(_ pin: ViewportPin, _ geometry: MeshGeometry, camera: OrbitCamera, lens: Lens) -> Bool {
        if Self.facesAway(pin, from: camera) { return true }
        let clip = lens.projection(near: 1, far: 2) * camera.viewMatrix * SIMD4(pin.point, 1)
        guard clip.w > 0 else { return true }
        let at = SIMD2(clip.x, clip.y) / clip.w
        guard let drawn = try? whatIs(at: at, pixels: SIMD2(lens.width, lens.height) * 2, geometry, camera: camera, lens: lens) else { return false }
        // Another design on the bed stands between the eye and the part there.
        guard case .part(let found) = drawn else { return true }
        guard let seen = geometry.mesh.pick(triangle: found.triangle, eye: found.eye(camera), direction: camera.direction(through: at, lens: lens))?.point else { return false }
        let distance = simd_distance(camera.eye, pin.point)
        return simd_distance(found.eye(camera), SIMD3(seen.map(Float.init))) < distance - max(0.1, distance * 0.003)
    }

    static func facesAway(_ pin: ViewportPin, from camera: OrbitCamera) -> Bool {
        pin.normal.map { simd_dot($0, camera.eye - pin.point) <= 0 } ?? false
    }
}
