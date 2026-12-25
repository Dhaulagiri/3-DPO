import AppKit
import simd

/// The part's width, depth and height as a drawing has them: a line beside the part for each,
/// with its size in it or beside it. The lines lie beside the edges nearest the eye and follow the camera.
///
/// They are ink with a rim of the ground's colour round them, so that they are read by that pair
/// wherever they cross the part or the grid, whatever colour the part is.
///
/// They are layers of the 3D view and not elements of their own: VoiceOver has the size from the
/// view's summary and from the caption.
final class MarksLayer: CALayer {
    static let offset: CGFloat = 20, tick: CGFloat = 5, gap: CGFloat = 5
    /// How far the rim reaches round a line or a letter.
    static let rim: CGFloat = 2

    struct Mark: Equatable {
        var from, to: CGPoint
        /// Where its size is written: the middle of the line.
        var middle: CGPoint { CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2) }
        var length: CGFloat { hypot(to.x - from.x, to.y - from.y) }
    }

    /// Where the marks go for a box seen from here. `nil` for a side seen end on, or too short to
    /// have a mark. `project` gives a point's place in the view.
    static func marks(of box: Box, from camera: OrbitCamera, project: (SIMD3<Float>) -> CGPoint?) -> [Mark?] {
        let back = camera.back, low = box.low, high = box.high
        let nearX = back.x >= 0 ? high.x : low.x, farX = back.x >= 0 ? low.x : high.x
        let nearY = back.y >= 0 ? high.y : low.y, farY = back.y >= 0 ? low.y : high.y
        let corners = box.corners.compactMap(project)
        guard corners.count == 8 else { return [nil, nil, nil] }
        let middle = CGPoint(x: corners.map(\.x).reduce(0, +) / 8, y: corners.map(\.y).reduce(0, +) / 8)
        func mark(_ a: SIMD3<Float>, _ b: SIMD3<Float>, atLeast: CGFloat) -> Mark? {
            guard let a = project(a), let b = project(b) else { return nil }
            let length = hypot(b.x - a.x, b.y - a.y)
            guard length >= atLeast else { return nil }
            var out = CGVector(dx: -(b.y - a.y) / length, dy: (b.x - a.x) / length)
            if out.dx * ((a.x + b.x) / 2 - middle.x) + out.dy * ((a.y + b.y) / 2 - middle.y) < 0 { out = CGVector(dx: -out.dx, dy: -out.dy) }
            return Mark(from: CGPoint(x: a.x + out.dx * offset, y: a.y + out.dy * offset), to: CGPoint(x: b.x + out.dx * offset, y: b.y + out.dy * offset))
        }
        // The two upright edges at the sides of what is seen. The right one, as in the logo.
        let sides = [(nearX, farY), (farX, nearY)].map { mark(SIMD3($0.0, $0.1, low.z), SIMD3($0.0, $0.1, high.z), atLeast: 16) }
        return [
            mark(SIMD3(low.x, nearY, low.z), SIMD3(high.x, nearY, low.z), atLeast: 30),
            mark(SIMD3(nearX, low.y, low.z), SIMD3(nearX, high.y, low.z), atLeast: 30),
            sides.compactMap { $0 }.max { $0.middle.x < $1.middle.x },
        ]
    }

    private let rims = CAShapeLayer(), lines = CAShapeLayer()
    private let wordRims = (0..<3).map { _ in CATextLayer() }, words = (0..<3).map { _ in CATextLayer() }
    private let font = NSFont.systemFont(ofSize: 14, weight: .semibold, width: .condensed)

    override init() {
        super.init()
        let still = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull(), "hidden": NSNull(), "path": NSNull(), "strokeColor": NSNull()]
        for (line, width) in [(rims, 1.5 + 2 * Self.rim), (lines, 1.5)] {
            line.fillColor = nil
            line.lineWidth = width
            line.lineCap = .round
            line.lineJoin = .round
            line.actions = still
            addSublayer(line)
        }
        for word in wordRims + words {
            word.actions = still
            word.alignmentMode = .center
            addSublayer(word)
        }
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("not used") }

    func draw(_ marks: [Mark?], labels: [String], ink: NSColor, ground: NSColor, scale: CGFloat) {
        let path = CGMutablePath()
        lines.strokeColor = ink.cgColor
        rims.strokeColor = ground.cgColor
        for (index, (word, rim)) in zip(words, wordRims).enumerated() {
            guard let mark = marks[index], labels.indices.contains(index) else {
                word.isHidden = true
                rim.isHidden = true
                continue
            }
            let text = NSAttributedString(string: labels[index], attributes: [.font: font, .foregroundColor: ink])
            let size = text.size()
            // A stroke is centred on the letter's edge, and its width is a share of the type's size.
            let outlined = NSAttributedString(string: labels[index], attributes: [
                .font: font, .strokeColor: ground, .strokeWidth: 2 * Self.rim / font.pointSize * 100])
            for (layer, string) in [(word, text), (rim, outlined)] {
                layer.isHidden = false
                layer.contentsScale = scale
                layer.string = string
            }
            let along = CGVector(dx: (mark.to.x - mark.from.x) / mark.length, dy: (mark.to.y - mark.from.y) / mark.length)
            let across = CGVector(dx: -along.dy, dy: along.dx)
            // How much of the line the words cover, going through their middle.
            let half = min(abs(along.dx) > 0.001 ? (size.width / 2 + Self.gap) / abs(along.dx) : .infinity,
                           abs(along.dy) > 0.001 ? (size.height / 2 + 2) / abs(along.dy) : .infinity)
            var middle = mark.middle
            // In an upright line the words would reach the part.
            let fits = mark.length > 2 * half + 12 && abs(along.dx) > 0.5
            if !fits {
                // The words go beside the line, to the right, and it is not broken.
                middle.x += size.width / 2 + 10
            }
            word.frame = CGRect(x: middle.x - size.width / 2, y: middle.y - size.height / 2, width: size.width, height: size.height)
            rim.frame = word.frame
            for (end, sign) in [(mark.from, 1.0), (mark.to, -1.0)] {
                path.move(to: CGPoint(x: end.x + across.dx * Self.tick, y: end.y + across.dy * Self.tick))
                path.addLine(to: CGPoint(x: end.x - across.dx * Self.tick, y: end.y - across.dy * Self.tick))
                path.move(to: end)
                let run = fits ? mark.length / 2 - half : mark.length / 2
                path.addLine(to: CGPoint(x: end.x + along.dx * run * sign, y: end.y + along.dy * run * sign))
            }
        }
        lines.path = path
        rims.path = path
    }
}
