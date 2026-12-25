import AppKit
import Core
import MetalKit
import simd

/// The AppKit view behind `ViewportView`: draws on demand, and turns the mouse, trackpad,
/// keyboard and accessibility into camera moves and picks.
final class ViewportSurface: MTKView, MTKViewDelegate {
    static let zoomStep: Float = 0.8

    var onPick: (FacePick?) -> Void = { _ in }
    var faceName: (ViewportMesh.Face) -> String = { _ in "" }
    /// What VoiceOver reads after the view's name: the part in a few words.
    var summary = "" { didSet { if summary != oldValue { setAccessibilityValue(summary) } } }
    /// Builds the context menu for what is under the pointer. `nil` shows none.
    var contextMenu: (FacePick?) -> NSMenu? = { _ in nil }
    /// Called with each frame's drawable and commands before they are sent. For the benchmark.
    var onFrame: ((MTLDrawable, MTLCommandBuffer) -> Void)?

    private let renderer: SceneRenderer
    private var geometry: MeshGeometry?
    var mesh: ViewportMesh? { geometry?.mesh }
    var camera = OrbitCamera() { didSet { if camera != oldValue { needsDisplay = true; moved() } } }
    /// The part is being turned, moved or zoomed: a dense one is then lit more coarsely, and once
    /// more finely when it has come to rest.
    private(set) var isMoving = false
    private var rest: Task<Void, Never>?
    /// The side of one square of the bed grid, in millimetres. Changing it leaves the camera alone.
    var gridSpacing = 10.0 {
        didSet {
            guard gridSpacing != oldValue, let mesh, let ruled = try? geometry(of: mesh) else { return }
            geometry = ruled
            needsDisplay = true
        }
    }
    /// The box the camera was last fitted to, until the user pans or zooms. While it is set,
    /// resizing the view fits it again.
    private var framed: Box?

    var highlight: Int? {
        didSet {
            guard highlight != oldValue else { return }
            current = highlight
            needsDisplay = true
        }
    }
    /// The filament colours of the mesh's bodies, in its order, once they are no longer the mesh's own.
    var bodyColours: [String?]? { didSet { if bodyColours != oldValue { needsDisplay = true } } }
    /// Where next and previous face step from: the highlight, or a face picked since, whose
    /// highlight may still be on its way.
    private var current: Int?
    /// Something is selected, though perhaps nothing that can be coloured: a point on a plain mesh,
    /// or a face that has gone from the part.
    var hasSelection = false

    var look = ViewportAppearance.light { didSet { if look != oldValue { updateTheme() } } }
    var style = ViewportLook.standard { didSet { if style != oldValue { updateTheme() } } }
    /// Increase Contrast is on.
    var isHighContrast = false { didSet { if isHighContrast != oldValue { updateTheme() } } }
    private(set) var theme: ViewportTheme { didSet { if theme != oldValue { needsDisplay = true } } }
    /// The margins covered by a toolbar or an inspector, in points.
    var obscured = NSEdgeInsets() {
        didSet {
            if lens != lastLens { lensChanged() }
            placeFocusRing()
        }
    }
    private var lastLens: Lens?
    /// The part's width, depth and height in words, which are written beside it.
    var markLabels: [String] = [] { didSet { if markLabels != oldValue { needsDisplay = true } } }
    private var marks: MarksLayer?

    init(renderer: SceneRenderer) {
        self.renderer = renderer
        theme = ViewportTheme(.light)
        super.init(frame: .zero, device: renderer.device)
        colorPixelFormat = SceneRenderer.colorFormat
        depthStencilPixelFormat = SceneRenderer.depthFormat
        depthStencilStorageMode = .memoryless
        sampleCount = SceneRenderer.sampleCount
        clearColor = theme.clearColor
        isPaused = true
        enableSetNeedsDisplay = true
        delegate = self
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("3D view")
        setAccessibilityHelp("The arrow keys turn the part, plus and minus zoom, the bracket keys select the next and the previous face, and Escape clears the selection.")
    }

    required init(coder: NSCoder) { fatalError("not used from a nib") }

    private func updateTheme() {
        theme = ViewportTheme(look, style: style, isHighContrast: isHighContrast)
        clearColor = theme.clearColor
    }

    private func moved() {
        isMoving = true
        rest?.cancel()
        rest = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self else { return }
            isMoving = false
            needsDisplay = true
        }
    }

    // MARK: the mesh and the camera

    /// Shows a mesh. The camera stays put unless `fits` is set or nothing was shown before, and only
    /// then does it turn to the part's front.
    func show(_ mesh: ViewportMesh?, fits: Bool) throws {
        let isFirst = geometry == nil
        geometry = try mesh.map(geometry(of:))
        current = highlight
        faceElements = nil
        if let mesh, isFirst { camera.lookAsOpened(front: mesh.front) }
        if mesh != nil, isFirst || fits { fit() }
        if mesh == nil { camera = OrbitCamera(); framed = nil }
        needsDisplay = true
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    private func geometry(of mesh: ViewportMesh) throws -> MeshGeometry {
        try MeshGeometry(mesh, gridSpacing: gridSpacing, device: renderer.device)
    }

    func fit() {
        guard let mesh else { return }
        framed = mesh.box
        camera.frame(mesh.box, lens: lens)
    }

    func show(_ view: StandardView) {
        guard let mesh else { return }
        camera.look(view, front: mesh.front)
        fit()
    }

    func zoom(_ factor: Float) {
        guard let mesh, factor > 0 else { return }
        framed = nil
        camera.zoom(factor, radius: mesh.box.radius)
    }

    private func orbit(dx: CGFloat, dy: CGFloat) {
        guard mesh != nil else { return }
        framed = nil
        camera.orbit(dx: Float(dx), dy: Float(dy))
    }

    private func pan(dx: CGFloat, dy: CGFloat) {
        guard mesh != nil else { return }
        framed = nil
        camera.pan(dx: Float(dx), dy: Float(dy), lens: lens)
    }

    var lens: Lens {
        Lens(width: Float(max(bounds.width, 1)), height: Float(max(bounds.height, 1)), top: Float(obscured.top),
             left: Float(obscured.left), bottom: Float(obscured.bottom), right: Float(obscured.right))
    }

    private func lensChanged() {
        lastLens = lens
        if let framed { camera.frame(framed, lens: lens) }
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        lensChanged()
        placeFocusRing()
    }

    // MARK: drawing

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { needsDisplay = true }

    func draw(in view: MTKView) {
        placeMarks(scale: window?.backingScaleFactor ?? 2)
        if let geometry { geometry.light.prepare(geometry, renderer: renderer) }
        guard let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let commands = renderer.queue.makeCommandBuffer(),
              let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        if let geometry {
            let pixels = SIMD2(Float(drawableSize.width), Float(drawableSize.height))
            let shot = SceneRenderer.Shot(camera: camera, lens: lens, scale: pixels.x / lens.width, theme: theme,
                                          highlight: highlight, bodyColours: bodyColours, showsBed: true, isMoving: isMoving)
            renderer.encode(geometry, shot, pixels: pixels, into: encoder)
        } else {
            renderer.drawBackdrop(theme, pixels: SIMD2(Float(drawableSize.width), Float(drawableSize.height)), into: encoder)
        }
        encoder.endEncoding()
        onFrame?(drawable, commands)
        commands.present(drawable)
        commands.commit()
    }

    /// Puts the sizes beside the part, where the camera now has it.
    func placeMarks(scale: CGFloat) {
        guard let mesh, let layer, !markLabels.isEmpty else {
            marks?.removeFromSuperlayer()
            marks = nil
            return
        }
        let marks = marks ?? MarksLayer()
        if marks.superlayer == nil { layer.addSublayer(marks) }
        self.marks = marks
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        marks.frame = layer.bounds
        func colour(_ c: SIMD4<Float>) -> NSColor { NSColor(srgbRed: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1) }
        marks.draw(MarksLayer.marks(of: mesh.box, from: camera, project: project), labels: markLabels,
                   ink: colour(theme.palette.marks), ground: colour(theme.palette.glow), scale: scale)
        CATransaction.commit()
    }

    // MARK: picking

    /// What is drawn under a point of the view.
    func pick(at point: CGPoint) -> FacePick? {
        guard let geometry, bounds.contains(point) else { return nil }
        let pixels = convertToBacking(bounds).size, at = convertToBacking(point)
        let size = SIMD2(Float(pixels.width), Float(pixels.height))
        let centre = (SIMD2(Float(at.x), Float(at.y)).rounded(.down) + 0.5) / size * 2 - 1
        guard let triangle = try? renderer.triangle(at: centre, pixels: size, geometry, camera: camera, lens: lens) else { return nil }
        return geometry.mesh.pick(triangle: triangle, eye: camera.eye, direction: camera.direction(through: centre, lens: lens))
    }

    /// Where a point of the part lands in the view, or `nil` if it is behind the eye.
    func project(_ point: SIMD3<Float>) -> CGPoint? {
        let p = lens.projection(near: 1, far: 2) * camera.viewMatrix * SIMD4(point, 1)
        guard p.w > 0 else { return nil }
        return CGPoint(x: CGFloat(p.x / p.w + 1) / 2 * bounds.width, y: CGFloat(p.y / p.w + 1) / 2 * bounds.height)
    }

    private func report(_ pick: FacePick?) {
        current = pick?.face
        onPick(pick)
    }

    func click(at point: CGPoint) {
        guard mesh != nil else { return }
        report(pick(at: point))
    }

    func choose(_ face: ViewportMesh.Face) {
        guard let mesh else { return }
        report(mesh.representativePick(of: face))
    }

    func stepFace(by step: Int) {
        guard let faces = mesh?.pickableFaces, !faces.isEmpty else { return }
        let at = faces.firstIndex { $0.index == current }
        let next = at.map { ($0 + step + faces.count) % faces.count } ?? (step > 0 ? 0 : faces.count - 1)
        choose(faces[next])
    }

    // MARK: mouse and trackpad

    override var acceptsFirstResponder: Bool { true }

    private var press: NSPoint?
    private var isDragging = false

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { return rightMouseDown(with: event) }
        window?.makeFirstResponder(self)
        press = convert(event.locationInWindow, from: nil)
        isDragging = false
    }

    /// Dragging orbits; with Shift it pans. A press that wanders less than 3 points is a click.
    override func mouseDragged(with event: NSEvent) {
        guard let press else { return }
        let point = convert(event.locationInWindow, from: nil)
        if !isDragging, hypot(point.x - press.x, point.y - press.y) < 3 { return }
        isDragging = true
        if event.modifierFlags.contains(.shift) { pan(dx: event.deltaX, dy: event.deltaY) }
        else { orbit(dx: event.deltaX, dy: event.deltaY) }
    }

    override func mouseUp(with event: NSEvent) {
        if press != nil, !isDragging { click(at: convert(event.locationInWindow, from: nil)) }
        press = nil
    }

    /// The middle button pans, as in most CAD programs.
    override func otherMouseDragged(with event: NSEvent) { pan(dx: event.deltaX, dy: event.deltaY) }

    /// Two fingers on a trackpad orbit, or pan with Shift. A mouse wheel zooms.
    override func scrollWheel(with event: NSEvent) {
        if event.hasPreciseScrollingDeltas, event.phase != [] || event.momentumPhase != [] {
            if event.modifierFlags.contains(.shift) { pan(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY) }
            else { orbit(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY) }
        } else {
            zoom(Float(pow(1.1, -event.scrollingDeltaY / 4)))
        }
    }

    override func magnify(with event: NSEvent) { zoom(Float(1 / max(1 + event.magnification, 0.1))) }

    override func menu(for event: NSEvent) -> NSMenu? {
        contextMenu(pick(at: convert(event.locationInWindow, from: nil)))
    }

    // MARK: keyboard

    /// Shows that the arrow keys are the view's. AppKit's own ring would lie outside the view,
    /// under the toolbar and the inspector, so this one is drawn inside what is uncovered.
    private(set) var focusRing: CALayer?

    /// Only the keyboard's own way of getting here needs a ring: a click says where it landed.
    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        if NSApp.currentEvent?.type == .keyDown { showFocusRing() }
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        focusRing?.removeFromSuperlayer()
        focusRing = nil
        return true
    }

    func showFocusRing() {
        guard focusRing == nil, let layer else { return }
        let ring = CALayer()
        ring.borderWidth = 3
        ring.cornerRadius = 6
        // It comes and goes and changes size at once, with none of the animation a layer brings.
        ring.actions = ["bounds": NSNull(), "position": NSNull(), "onOrderIn": NSNull(), "onOrderOut": NSNull(), "sublayers": NSNull()]
        layer.addSublayer(ring)
        focusRing = ring
        placeFocusRing()
    }

    private func placeFocusRing() {
        guard let focusRing else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance { focusRing.borderColor = NSColor.keyboardFocusIndicatorColor.cgColor }
        let free = CGRect(x: obscured.left, y: obscured.bottom, width: max(0, bounds.width - obscured.left - obscured.right),
                          height: max(0, bounds.height - obscured.top - obscured.bottom))
        focusRing.frame = free.insetBy(dx: 2, dy: 2)
    }

    /// Arrows turn the part, + and − zoom, ] and [ step through the faces, Escape clears.
    override func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .leftArrow?: orbit(dx: 15, dy: 0)
        case .rightArrow?: orbit(dx: -15, dy: 0)
        case .upArrow?: orbit(dx: 0, dy: 10)
        case .downArrow?: orbit(dx: 0, dy: -10)
        default:
            switch event.charactersIgnoringModifiers {
            case "+", "=": zoom(Self.zoomStep)
            case "-": zoom(1 / Self.zoomStep)
            case "]": stepFace(by: 1)
            case "[": stepFace(by: -1)
            case "\u{1b}" where current != nil || hasSelection: report(nil)
            default: super.keyDown(with: event)
            }
        }
    }

    // MARK: accessibility: the part as a group of faces, each pressed like a click
    //
    // AppKit declares these methods without an actor but calls them on the main thread.
    // The elements themselves are in FaceElement.swift.

    private var faceElements: [FaceElement]?

    private var currentFaceElements: [FaceElement] {
        if let faceElements { return faceElements }
        let elements = mesh?.pickableFaces.map { FaceElement(face: $0, surface: self) } ?? []
        faceElements = elements
        return elements
    }

    nonisolated override func accessibilityChildren() -> [Any]? {
        // AppKit's elements are marked as not Sendable, but these never leave the main thread.
        nonisolated(unsafe) var elements: [FaceElement] = []
        MainActor.assumeIsolated { elements = currentFaceElements }
        return elements
    }

    nonisolated override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        nonisolated(unsafe) var element: FaceElement?
        MainActor.assumeIsolated {
            guard let window, let face = pick(at: convert(window.convertPoint(fromScreen: point), from: nil))?.face else { return }
            element = currentFaceElements.first { $0.target.face.index == face }
        }
        return element ?? self
    }
}
