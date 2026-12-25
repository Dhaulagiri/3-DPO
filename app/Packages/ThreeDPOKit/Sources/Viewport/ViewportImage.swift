import Core
import CoreGraphics

/// Pictures of a mesh, for iteration previews and Finder thumbnails. Needs no window and can be
/// called from any thread; it returns when the GPU has finished.
public enum ViewportImage {
    /// The whole part, as large as fits. The same mesh gives the same picture on every
    /// Mac.
    ///
    /// - Parameters:
    ///   - width: Pixels, as is `height`.
    ///   - view: Where to look from. `nil` is where the 3D view first shows the part from.
    ///   - highlight: The index of a face to colour.
    ///   - showsBed: Whether to draw the grid the part stands on.
    ///   - gridSpacing: The side of one of its squares, in millimetres.
    public static func render(
        _ mesh: ViewportMesh, width: Int, height: Int, appearance: ViewportAppearance,
        view: StandardView? = nil, highlight: Int? = nil, showsBed: Bool = false,
        gridSpacing: Double = 10
    ) throws -> CGImage {
        guard width > 0, height > 0 else { throw ViewportError.imageSize }
        let renderer = try SceneRenderer.shared.get()
        let lens = Lens(width: Float(width), height: Float(height))
        var camera = OrbitCamera()
        if let view { camera.look(view, front: mesh.front) } else { camera.lookAsOpened(front: mesh.front) }
        camera.frame(mesh.box, lens: lens)
        let shot = SceneRenderer.Shot(
            camera: camera, lens: lens,
            // Lines keep their proportion to the picture, down to one pixel in a thumbnail.
            scale: max(1, Float(min(width, height)) / 400),
            theme: ViewportTheme(appearance), highlight: highlight, showsBed: showsBed)
        return try renderer.image(MeshGeometry(mesh, gridSpacing: gridSpacing, device: renderer.device), shot, width: width, height: height)
    }
}
