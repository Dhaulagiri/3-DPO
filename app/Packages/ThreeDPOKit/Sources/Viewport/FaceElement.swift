import AppKit
import Core

/// One face of the part as VoiceOver sees it: a button that picks the face.
final class FaceElement: NSAccessibilityElement {
    let target: Target

    @MainActor
    init(face: ViewportMesh.Face, surface: ViewportSurface) {
        target = Target(face: face, surface: surface)
        super.init()
        setAccessibilityRole(.button)
        setAccessibilityParent(surface)
    }

    // AppKit declares these without an actor but calls them on the main thread.

    /// Asked for each time, so that new names do not mean new elements, which would lose
    /// VoiceOver's place.
    override func accessibilityLabel() -> String? { onMain { $0.name } }
    override func accessibilityFrame() -> NSRect { onMain { $0.frame } }
    override func isAccessibilitySelected() -> Bool { onMain { $0.isSelected } }
    override func accessibilityPerformPress() -> Bool { onMain { $0.press() } }
    override func accessibilityPerformShowMenu() -> Bool { onMain { $0.showMenu() } }

    private func onMain<R: Sendable>(_ body: @MainActor (Target) -> R) -> R {
        let target = target
        return MainActor.assumeIsolated { body(target) }
    }

    /// The face in the view: what the element reports, and what it does.
    @MainActor
    final class Target {
        let face: ViewportMesh.Face
        private weak var surface: ViewportSurface?
        private var box: Box?

        init(face: ViewportMesh.Face, surface: ViewportSurface) {
            self.face = face
            self.surface = surface
        }

        var name: String? { surface?.faceName(face) }
        var isSelected: Bool { surface?.highlight == face.index }

        /// The rectangle around the face as it is drawn now, on the screen.
        var frame: NSRect {
            guard let surface, let mesh = surface.mesh else { return .zero }
            let box = box ?? mesh.box(of: face)
            self.box = box
            let corners = box.corners.compactMap { surface.project($0) }
            guard corners.count == 8 else { return NSAccessibility.screenRect(fromView: surface, rect: surface.bounds) }
            let xs = corners.map(\.x), ys = corners.map(\.y)
            let rect = NSRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
            return NSAccessibility.screenRect(fromView: surface, rect: rect.intersection(surface.bounds))
        }

        func press() -> Bool {
            surface?.choose(face)
            return surface != nil
        }

        func showMenu() -> Bool {
            guard let surface, let mesh = surface.mesh, let menu = surface.contextMenu(mesh.representativePick(of: face)) else { return false }
            menu.popUp(positioning: nil, at: NSPoint(x: frame.midX, y: frame.midY), in: nil)
            return true
        }
    }
}
