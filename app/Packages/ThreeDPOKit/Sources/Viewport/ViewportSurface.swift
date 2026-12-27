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
    var clipboard = ViewportClipboard()
    /// Called with each frame's drawable and commands before they are sent. For the benchmark.
    var onFrame: ((MTLDrawable, MTLCommandBuffer) -> Void)?

    private let renderer: SceneRenderer
    private(set) var geometry: MeshGeometry?
    var mesh: ViewportMesh? { geometry?.mesh }
    var camera = OrbitCamera() { didSet { if camera != oldValue { needsDisplay = true; moved() } } }
    /// The part is being turned, moved or zoomed: a dense one is then lit more coarsely, and once
    /// more finely when it has come to rest.
    private(set) var isMoving = false
    private var rest: Task<Void, Never>?
    /// The side of one square of the bed grid, in millimetres. Changing it leaves the camera alone.
    var gridSpacing = 10.0 {
        didSet {
            if gridSpacing != oldValue { standCopies() }
        }
    }
    /// How far each copy of the part stands from it, in millimetres. The camera stays put.
    var copies: [SIMD2<Float>] = [] {
        didSet {
            guard copies != oldValue else { return }
            standCopies()
            hiddenPinsAreOf = nil
        }
    }
    /// The other designs on the bed beside the part, where they stand. The camera stays put.
    var others: [StandingMesh] = [] {
        didSet {
            guard others != oldValue else { return }
            standCopies()
            hiddenPinsAreOf = nil
        }
    }
    /// The sliced print, which is drawn in place of the part. Another layer of the same print is only
    /// drawn; another print is taken to the GPU first.
    var layers: ViewportLayers? {
        didSet {
            guard layers != oldValue else { return }
            needsDisplay = true
            if layers?.print != oldValue?.print { layersChanged() } else { moved() }
        }
    }
    private(set) var layerGeometry: LayerGeometry?
    var showsLayers: Bool { layerGeometry != nil }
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

    /// The pins on the part, and what is done with them.
    var pins = ViewportPins() {
        didSet {
            if pins.pins != oldValue.pins {
                needsDisplay = true
                hiddenPinsAreOf = nil
                if pins.pins.map(\.number) != oldValue.pins.map(\.number) { pinElements = nil }
            }
            if pins.placing != oldValue.placing { placingChanged() }
        }
    }
    private var pinsLayer: PinsLayer?
    /// The pins behind the part, and what they were worked out for.
    private var hiddenPins: Set<Int> = []
    private var hiddenPinsAreOf: Sight?
    private struct Sight: Equatable { var camera: OrbitCamera; var lens: Lens }
    /// Where the keyboard would put a pin, in the view, while it is being used for that.
    private(set) var aim: CGPoint? { didSet { if aim != oldValue { placeCrosshair() } } }
    /// The spot that was aimed at by stepping to a face, which may be out of sight.
    private var aimedFace: FacePick?
    private var crosshair: CrosshairLayer?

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
        setAccessibilityHelp(usualHelp)
    }

    required init(coder: NSCoder) { fatalError("not used from a nib") }

    private var usualHelp: String { showsLayers ? Self.layersHelp : Self.facesHelp }
    static let layersHelp = "The arrow keys turn the print, plus and minus zoom, and the bracket keys show the next and the previous layer."
    static let facesHelp = "The arrow keys turn the part, plus and minus zoom, the bracket keys select the next and the previous face, and Escape clears the selection."
    static let placingHelp = "The arrow keys move the crosshair, with Shift in small steps, and Return puts the pin there. The bracket keys go to the middle of the next and the previous face. With Option the arrow keys turn the part. Escape stops."

    private func updateTheme() {
        theme = ViewportTheme(look, style: style, isHighContrast: isHighContrast)
        clearColor = theme.clearColor
        placeCrosshair()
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
        hiddenPinsAreOf = nil
        aimedFace = nil
        if mesh != nil, isFirst || fits { fit() }
        if mesh == nil { camera = OrbitCamera(); framed = nil }
        needsDisplay = true
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    /// A mesh the graphics processor had no room for. It is kept so that the view can say so, and so
    /// that it is not tried again each time the view is updated.
    private(set) var undrawn: ViewportMesh?
    /// Stands in for a graphics processor that is out of room, in tests.
    var refuses: ((ViewportMesh) -> Bool)?

    /// Shows a mesh, or nothing if it cannot be drawn.
    func take(_ mesh: ViewportMesh?, fits: Bool) {
        do {
            try show(mesh, fits: fits)
            undrawn = nil
        } catch {
            try? show(nil, fits: false)
            undrawn = mesh
        }
    }

    private func geometry(of mesh: ViewportMesh) throws -> MeshGeometry {
        if refuses?(mesh) == true { throw ViewportError.outOfMemory }
        return try MeshGeometry(mesh, copies: copies, others: others, layers: layerGeometry, gridSpacing: gridSpacing, after: geometry, device: renderer.device)
    }

    private func standCopies() {
        // A design that cannot be loaded is left out; the part and its copies are drawn all the same.
        if (try? geometry?.stand(copies: copies, others: others, layers: layerGeometry, gridSpacing: gridSpacing, device: renderer.device)) == nil {
            try? geometry?.stand(copies: copies, others: [], layers: layerGeometry, gridSpacing: gridSpacing, device: renderer.device)
        }
        needsDisplay = true
    }

    private func layersChanged() {
        layerGeometry = layers.flatMap { try? LayerGeometry($0.print, device: renderer.device) }
        // Millions of lines may not fit in the memory a pass has on the GPU itself.
        depthStencilStorageMode = showsLayers ? .private : .memoryless
        standCopies()
        // What is printed round the part is to be seen too, unless the person has chosen the view.
        if framed != nil { fit() }
        setAccessibilityHelp(usualHelp)
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    /// Shows the part and its copies whole, and in the view of the layers all that is printed.
    func fit() {
        guard let whole = geometry?.whole else { return }
        framed = whole
        aimedFace = nil
        camera.frame(whole, lens: lens)
    }

    func show(_ view: StandardView) {
        guard let mesh else { return }
        camera.look(view, front: mesh.front)
        fit()
    }

    func zoom(_ factor: Float) {
        guard let geometry, factor > 0 else { return }
        (framed, aimedFace) = (nil, nil)
        camera.zoom(factor, radius: geometry.whole.radius)
    }

    private func orbit(dx: CGFloat, dy: CGFloat) {
        guard mesh != nil else { return }
        (framed, aimedFace) = (nil, nil)
        camera.orbit(dx: Float(dx), dy: Float(dy))
    }

    private func pan(dx: CGFloat, dy: CGFloat) {
        guard mesh != nil else { return }
        (framed, aimedFace) = (nil, nil)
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
        placePins(scale: window?.backingScaleFactor ?? 2)
        if let geometry, !showsLayers { geometry.light.prepare(geometry, renderer: renderer) }
        guard let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let commands = renderer.queue.makeCommandBuffer(),
              let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        if let geometry {
            let pixels = SIMD2(Float(drawableSize.width), Float(drawableSize.height))
            let shot = SceneRenderer.Shot(camera: camera, lens: lens, scale: pixels.x / lens.width, theme: theme,
                                          highlight: highlight, bodyColours: bodyColours, showsBed: true, isMoving: isMoving, layers: layers)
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
        guard let mesh, let layer, !markLabels.isEmpty, !showsLayers else {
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

    // MARK: pins

    /// Puts the pins on the part, where the camera now has it. Those behind the part are faint, which
    /// takes a look at the part for each and so waits until it is still.
    func placePins(scale: CGFloat) {
        guard let geometry, let layer, !pins.pins.isEmpty, !showsLayers else {
            pinsLayer?.removeFromSuperlayer()
            pinsLayer = nil
            return
        }
        let shown = pinsLayer ?? PinsLayer()
        if shown.superlayer == nil { layer.addSublayer(shown) }
        pinsLayer = shown
        let sight = Sight(camera: camera, lens: lens)
        if hiddenPinsAreOf != sight, !isMoving || hiddenPinsAreOf == nil {
            hiddenPins = Set(pins.pins.filter { renderer.isHidden($0, geometry, camera: camera, lens: lens) }.map(\.number))
            hiddenPinsAreOf = sight
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shown.frame = layer.bounds
        shown.show(pinsFromTheBack.compactMap { pin in
            guard let tip = project(pin.point) else { return nil }
            let isHidden = hiddenPins.contains(pin.number) || SceneRenderer.facesAway(pin, from: camera)
            return (PinMark(number: pin.number, isSelected: pin.isSelected, isSent: pin.isSent, isHidden: isHidden,
                            ink: theme.palette.marks, ground: theme.palette.glow), tip)
        }, scale: scale)
        CATransaction.commit()
    }

    /// The farthest first, and the selected one over all the others.
    private var pinsFromTheBack: [ViewportPin] {
        pins.pins.sorted { ($0.isSelected ? 1 : 0, -simd_distance($0.point, camera.eye)) < ($1.isSelected ? 1 : 0, -simd_distance($1.point, camera.eye)) }
    }

    /// The pin drawn at a point of the view.
    func pin(at point: CGPoint) -> ViewportPin? {
        showsLayers ? nil : pinsFromTheBack.last { pin in
            guard let tip = project(pin.point) else { return false }
            return PinMark(number: pin.number, isSelected: pin.isSelected, ink: .zero, ground: .zero).contains(CGPoint(x: point.x - tip.x, y: point.y - tip.y))
        }
    }

    func turnToSee(_ pin: ViewportPin) {
        guard let geometry, renderer.isHidden(pin, geometry, camera: camera, lens: lens), let normal = pin.normal else { return }
        lookFrom(normal)
    }

    /// Turns the part so that what faces this way is seen, a little from the side.
    private func lookFrom(_ normal: SIMD3<Float>) {
        if hypot(normal.x, normal.y) > 0.1 { camera.azimuth = atan2(normal.y, normal.x) - 0.35 }
        camera.elevation = min(max(asin(min(max(normal.z, -1), 1)) + (normal.z > 0.9 ? -0.5 : normal.z < -0.9 ? 0.5 : 0.35), -.pi / 2), .pi / 2)
        if let framed { camera.frame(framed, lens: lens) }
    }

    private func placingChanged() {
        aim = nil
        aimedFace = nil
        setAccessibilityHelp(pins.placing == nil ? usualHelp : Self.placingHelp)
        window?.invalidateCursorRects(for: self)
    }

    override func resetCursorRects() {
        if pins.placing != nil { addCursorRect(bounds, cursor: .crosshair) }
    }

    func focusToPlace() {
        window?.makeFirstResponder(self)
        if NSApp.currentEvent?.type == .keyDown || NSWorkspace.shared.isVoiceOverEnabled { startAiming() }
    }

    /// The crosshair begins at the pin that is being moved, on the selected face, or in the middle.
    func startAiming() {
        guard aim == nil, let placing = pins.placing, let mesh else { return }
        if case .moving(let number) = placing, let pin = pins.pins.first(where: { $0.number == number }), let at = project(pin.point) {
            aim = at
        } else if let current, mesh.isCAD, let face = mesh.face(current), face.triCount > 0 {
            aim(at: mesh.middlePick(of: face))
        } else {
            aim = CGPoint(x: obscured.left + (bounds.width - obscured.left - obscured.right) / 2,
                          y: obscured.bottom + (bounds.height - obscured.top - obscured.bottom) / 2)
        }
    }

    private func aim(at pick: FacePick) {
        guard let point = pick.point.map({ SIMD3($0.map(Float.init)) }) else { return }
        if let pin = ViewportPin(number: 0, point: pick.point ?? [], normal: pick.normal) { turnToSee(pin) }
        aim = project(point)
        aimedFace = pick
    }

    private var aimedPick: FacePick? { aimedFace ?? aim.flatMap(pick(at:)) }

    private func moveAim(dx: CGFloat, dy: CGFloat) {
        startAiming()
        guard let from = aim else { return }
        aimedFace = nil
        aim = CGPoint(x: min(max(from.x + dx, obscured.left + 1), bounds.width - obscured.right - 1),
                      y: min(max(from.y + dy, obscured.bottom + 1), bounds.height - obscured.top - 1))
        pins.onAim(aimedPick)
    }

    private func stepAim(by step: Int) {
        guard let mesh, mesh.isCAD else { return }
        let faces = mesh.pickableFaces
        guard !faces.isEmpty else { return }
        let from = aimedPick?.face ?? current
        let at = faces.firstIndex { $0.index == from }.map { ($0 + step + faces.count) % faces.count } ?? (step > 0 ? 0 : faces.count - 1)
        aim(at: mesh.middlePick(of: faces[at]))
        pins.onAim(aimedPick)
    }

    /// Puts the pin where the crosshair is.
    private func placeAtAim() {
        startAiming()
        if let pick = aimedPick { pins.onPlace(pick) } else { pins.onAim(nil) }
    }

    private func placeCrosshair() {
        guard let aim, let layer else {
            crosshair?.removeFromSuperlayer()
            crosshair = nil
            return
        }
        let shown = crosshair ?? CrosshairLayer()
        if shown.superlayer == nil { layer.addSublayer(shown) }
        crosshair = shown
        func colour(_ c: SIMD4<Float>) -> CGColor { CGColor(srgbRed: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1) }
        shown.dress(ink: colour(theme.palette.marks), ground: colour(theme.palette.glow))
        shown.position = aim
    }

    // MARK: picking

    /// What is drawn under a point of the view. A click on a copy is one on the part, at the same
    /// place on it.
    func pick(at point: CGPoint) -> FacePick? {
        guard let geometry, !showsLayers, bounds.contains(point) else { return nil }
        let pixels = convertToBacking(bounds).size, at = convertToBacking(point)
        let size = SIMD2(Float(pixels.width), Float(pixels.height))
        let centre = (SIMD2(Float(at.x), Float(at.y)).rounded(.down) + 0.5) / size * 2 - 1
        guard let seen = try? renderer.triangle(at: centre, pixels: size, geometry, camera: camera, lens: lens) else { return nil }
        return geometry.mesh.pick(triangle: seen.triangle, eye: seen.eye(camera), direction: camera.direction(through: centre, lens: lens))
    }

    /// Where a point of the part lands in the view, or `nil` if it is behind the eye.
    func project(_ point: SIMD3<Float>) -> CGPoint? {
        lens.project(point, from: camera)
    }

    private func report(_ pick: FacePick?) {
        current = pick?.face
        onPick(pick)
    }

    func click(at point: CGPoint) {
        guard mesh != nil, !showsLayers else { return }
        if case .moving = pins.placing {} else if let pin = pin(at: point) { return pins.onSelect(pin.number) }
        guard pins.placing != nil else { return report(pick(at: point)) }
        // The mouse says where, so the crosshair is done with.
        aim = nil
        if let pick = pick(at: point) { pins.onPlace(pick) }
    }

    /// Picks a face without a click. While a pin is being placed it goes in the middle of the face,
    /// or on an imported model, which is all one face, where the crosshair is.
    func choose(_ face: ViewportMesh.Face) {
        guard let mesh, !showsLayers else { return }
        if pins.placing != nil { return mesh.isCAD ? pins.onPlace(mesh.middlePick(of: face)) : placeAtAim() }
        report(mesh.representativePick(of: face))
    }

    /// To the next or the previous layer while layers are shown, and otherwise face.
    private func step(by step: Int) {
        if showsLayers { layers?.onStep(step) } else { stepFace(by: step) }
    }

    /// While a pin is being placed the crosshair goes to the face, as it does for the bracket keys.
    /// Choosing the face would put a pin on it, and the next step would start from the same face.
    func stepFace(by step: Int) {
        guard pins.placing == nil else { return stepAim(by: step) }
        guard let faces = mesh?.pickableFaces, !faces.isEmpty else { return }
        let at = faces.firstIndex { $0.index == current }
        let next = at.map { ($0 + step + faces.count) % faces.count } ?? (step > 0 ? 0 : faces.count - 1)
        choose(faces[next])
    }

    // MARK: mouse and trackpad

    override var acceptsFirstResponder: Bool { true }

    private var press: NSPoint?
    private var isDragging = false
    /// The pin that was pressed, and where on it.
    private var held: (number: Int, offset: CGVector)?

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { return rightMouseDown(with: event) }
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        press = point
        isDragging = false
        held = nil
        if case .moving = pins.placing { return }
        if let pin = pin(at: point), !pin.isSent, let tip = project(pin.point) {
            held = (pin.number, CGVector(dx: tip.x - point.x, dy: tip.y - point.y))
        }
    }

    /// Dragging a pin moves it. Dragging anything else orbits; with Shift it pans. A press that wanders less than 3 points is a click.
    override func mouseDragged(with event: NSEvent) {
        guard let press else { return }
        let point = convert(event.locationInWindow, from: nil)
        if !isDragging, hypot(point.x - press.x, point.y - press.y) < 3 { return }
        isDragging = true
        if let held {
            if let pick = pick(at: CGPoint(x: point.x + held.offset.dx, y: point.y + held.offset.dy)) { pins.onMove(held.number, pick) }
            return
        }
        if event.modifierFlags.contains(.shift) { pan(dx: event.deltaX, dy: event.deltaY) }
        else { orbit(dx: event.deltaX, dy: event.deltaY) }
    }

    override func mouseUp(with event: NSEvent) {
        if press != nil, !isDragging { click(at: convert(event.locationInWindow, from: nil)) }
        press = nil
        held = nil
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
        let point = convert(event.locationInWindow, from: nil)
        // The menu has the commands for the selected pin.
        if let pin = pin(at: point), !pin.isSent {
            pins.onSelect(pin.number)
            return contextMenu(nil)
        }
        return contextMenu(pick(at: point))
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

    /// While a pin is being placed the arrows move the crosshair, ] and [ take it from face to face,
    /// and Return puts the pin there. Everything else is as it always is, the arrows with Option.
    private func placingKeyDown(_ event: NSEvent) -> Bool {
        let isFine = event.modifierFlags.contains(.shift), step: CGFloat = isFine ? 1 : 12
        let arrows: [NSEvent.SpecialKey: (CGFloat, CGFloat)] = [.leftArrow: (-1, 0), .rightArrow: (1, 0), .upArrow: (0, 1), .downArrow: (0, -1)]
        if let key = event.specialKey, let arrow = arrows[key] {
            guard !event.modifierFlags.contains(.option) else { return false }
            moveAim(dx: arrow.0 * step, dy: arrow.1 * step)
            return true
        }
        switch event.charactersIgnoringModifiers {
        case "\r", "\u{3}", " ": placeAtAim()
        case "]": stepAim(by: 1)
        case "[": stepAim(by: -1)
        case "\u{1b}": pins.onCancel()
        default: return false
        }
        return true
    }

    /// Arrows turn the part, + and − zoom, ] and [ step through the faces, Escape clears.
    override func keyDown(with event: NSEvent) {
        if pins.placing != nil, placingKeyDown(event) { return }
        switch event.specialKey {
        case .leftArrow?: orbit(dx: 15, dy: 0)
        case .rightArrow?: orbit(dx: -15, dy: 0)
        case .upArrow?: orbit(dx: 0, dy: 10)
        case .downArrow?: orbit(dx: 0, dy: -10)
        default:
            switch event.charactersIgnoringModifiers {
            case "+", "=": zoom(Self.zoomStep)
            case "-": zoom(1 / Self.zoomStep)
            case "]": step(by: 1)
            case "[": step(by: -1)
            case "\u{1b}" where !showsLayers && ( current != nil || hasSelection): report(nil)
            default: super.keyDown(with: event)
            }
        }
    }

    // MARK: accessibility: the part as a group of faces, each pressed like a click
    //
    // AppKit declares these methods without an actor but calls them on the main thread.
    // The elements themselves are in FaceElement.swift. The pins come before the faces.

    private var faceElements: [FaceElement]?
    private var pinElements: [PinElement]?

    private var currentPinElements: [PinElement] {
        if let pinElements { return pinElements }
        let elements = pins.pins.map { PinElement(number: $0.number, surface: self) }
        pinElements = elements
        return elements
    }

    private var currentFaceElements: [FaceElement] {
        if let faceElements { return faceElements }
        let elements = mesh?.pickableFaces.map { FaceElement(face: $0, surface: self) } ?? []
        faceElements = elements
        return elements
    }

    nonisolated override func accessibilityChildren() -> [Any]? {
        // AppKit's elements are marked as not Sendable, but these never leave the main thread.
        nonisolated(unsafe) var elements: [NSAccessibilityElement] = []
        MainActor.assumeIsolated { elements = showsLayers ? [] : currentPinElements + currentFaceElements }
        return elements
    }

    nonisolated override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        nonisolated(unsafe) var element: NSAccessibilityElement?
        MainActor.assumeIsolated {
            guard let window, !showsLayers else { return }
            let point = convert(window.convertPoint(fromScreen: point), from: nil)
            if let pin = pin(at: point) { return element = currentPinElements.first { $0.target.number == pin.number } }
            guard let face = pick(at: point)?.face else { return }
            element = currentFaceElements.first { $0.target.face.index == face }
        }
        return element ?? self
    }
}
