import Core
import CoreGraphics
import QuartzCore

/// The commands a window's menus and toolbar send to its 3D view. The window makes one, keeps it,
/// and gives it to its `ViewportView`. Commands do nothing while no part is shown.
@MainActor
public final class ViewportController {
    weak var surface: ViewportSurface?
    /// Set by `fitNextMesh()` and used up by the next mesh that differs from the one on screen.
    var fitsNextMesh = false

    public init() {}

    /// Shows the whole part from the current angle.
    public func fit() { surface?.fit() }
    public func zoomIn() { surface?.zoom(ViewportSurface.zoomStep) }
    public func zoomOut() { surface?.zoom(1 / ViewportSurface.zoomStep) }
    /// Turns to a standard view and shows the whole part.
    public func show(_ view: StandardView) { surface?.show(view) }

    /// Picks the face after the highlighted one, in the part's own order and round to the first,
    /// and reports it the way a click is reported.
    public func nextFace() { surface?.stepFace(by: 1) }
    public func previousFace() { surface?.stepFace(by: -1) }

    /// Picks a face by its number, as a click on it would. One with no triangles, which cannot be
    /// clicked, is picked without a point.
    public func pick(face number: Int) {
        guard let surface, let face = surface.mesh?.face(number) else { return }
        surface.choose(face)
    }

    /// A new mesh normally leaves the camera where it is. Call this before handing over a mesh
    /// that should be shown whole, such as another iteration of a very different size.
    public func fitNextMesh() { fitsNextMesh = true }

    /// Puts a layer holding a picture of what the view is showing over the view's own, and returns
    /// it to be removed again. It is for drawing a window without the screen: what Metal has drawn
    /// into a layer is out of reach there. The picture is drawn again from the view itself, with
    /// its mesh, camera, margins, colours, highlight and grid.
    ///
    /// - Parameter scale: Pixels to the point.
    public func coverWithPicture(scale: CGFloat) throws -> CALayer? {
        guard let surface, let layer = surface.layer else { return nil }
        let picture = CALayer()
        picture.frame = layer.bounds
        let background = surface.theme.palette.background
        picture.backgroundColor = CGColor(srgbRed: CGFloat(background.x), green: CGFloat(background.y), blue: CGFloat(background.z), alpha: 1)
        if let mesh = surface.mesh {
            let renderer = try SceneRenderer.shared.get()
            let shot = SceneRenderer.Shot(camera: surface.camera, lens: surface.lens, scale: Float(scale), theme: surface.theme,
                                          highlight: surface.highlight, showsBed: true)
            picture.contents = try renderer.image(
                MeshGeometry(mesh, gridSpacing: surface.gridSpacing, device: renderer.device), shot,
                width: Int(surface.bounds.width * scale), height: Int(surface.bounds.height * scale))
        } else {
            picture.contents = try SceneRenderer.shared.get().emptyImage(surface.theme, width: Int(surface.bounds.width * scale), height: Int(surface.bounds.height * scale))
        }
        surface.placeMarks(scale: scale)
        // Under the sizes and the focus ring.
        layer.insertSublayer(picture, at: 0)
        return picture
    }
}
