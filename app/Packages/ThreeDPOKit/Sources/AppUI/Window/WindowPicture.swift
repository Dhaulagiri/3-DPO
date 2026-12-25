import AppKit
import CoreImage
import Metal
import QuartzCore

extension DesignWindowController {
    struct CannotDraw: Error {}

    /// The window as it is on screen now, drawn by the app: not a picture of the screen, which
    /// would need permission.
    ///
    /// Core Animation's renderer cannot draw a window that has been on screen, so the window's own
    /// views, with their state, are moved into one that has not, drawn there and moved back. Two
    /// things differ from the screen: the window looks like one in the background, and the
    /// toolbar's buttons are not lined up with the panes.
    public func pictureFromScreen() async throws -> CGImage {
        guard let window else { throw CannotDraw() }
        let studio = NSWindow(contentRect: window.contentRect(forFrameRect: window.frame), styleMask: window.styleMask, backing: .buffered, defer: true)
        studio.isReleasedWhenClosed = false
        studio.appearance = window.effectiveAppearance
        studio.title = window.title
        studio.subtitle = window.subtitle
        studio.isDocumentEdited = window.isDocumentEdited
        studio.toolbarStyle = window.toolbarStyle
        move(from: window, to: studio)
        defer { move(from: studio, to: window) }
        // AppKit and SwiftUI need the run loop to turn before everything has been drawn again.
        for _ in 0..<20 {
            studio.layoutIfNeeded()
            try? await Task.sleep(for: .milliseconds(50))
        }
        return try picture(of: studio)
    }

    private func move(from: NSWindow, to: NSWindow) {
        let size = from.frame.size
        let content = from.contentViewController, toolbar = from.toolbar
        from.contentViewController = nil
        from.toolbar = nil
        to.contentViewController = content
        to.toolbar = toolbar
        to.setFrame(CGRect(origin: to.frame.origin, size: size), display: false)
    }

    /// Draws a window that has never been on screen, with the part as the 3D view shows it.
    func picture(of window: NSWindow) throws -> CGImage {
        guard let root = window.contentView?.superview?.layer else { throw CannotDraw() }
        let part = try model.viewport.coverWithPicture(scale: max(1, root.contentsScale))
        defer { part?.removeFromSuperlayer() }
        return try Self.drawing(of: window)
    }

    /// Draws any window that has never been on screen, except for what Metal shows in it.
    ///
    /// Core Animation's own renderer draws the window's layers into a texture. (`cacheDisplay`
    /// leaves out the sidebar and draws dark-mode text black.)
    static func drawing(of window: NSWindow) throws -> CGImage {
        func need<T>(_ value: T?) throws -> T { if let value { value } else { throw CannotDraw() } }

        let frame = try need(window.contentView?.superview)
        let root = try need(frame.layer)
        let scale = max(1, root.contentsScale)
        let (width, height) = (Int(frame.bounds.width * scale), Int(frame.bounds.height * scale))
        let device = try need(MTLCreateSystemDefaultDevice())
        let queue = try need(device.makeCommandQueue())
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        let texture = try need(device.makeTexture(descriptor: descriptor))
        let space = try need(CGColorSpace(name: CGColorSpace.sRGB))
        let renderer = CARenderer(mtlTexture: texture, options: [kCARendererColorSpace: space, kCARendererMetalCommandQueue: queue])
        let transform = root.transform
        renderer.layer = root
        renderer.bounds = CGRect(x: 0, y: 0, width: width, height: height)
        root.transform = CATransform3DMakeScale(scale, scale, 1)
        // The renderer sees only what was committed after it was given the layer.
        CATransaction.flush()
        renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
        renderer.addUpdate(renderer.bounds)
        renderer.render()
        renderer.endFrame()
        // The renderer's work is on this queue, so an empty buffer behind it says when it is done.
        let fence = try need(queue.makeCommandBuffer())
        fence.commit()
        fence.waitUntilCompleted()
        renderer.layer = nil
        root.transform = transform
        CATransaction.flush()

        // Core Image reads a texture bottom row first, which is how the renderer wrote it.
        let drawn = try need(CIImage(mtlTexture: texture, options: [.colorSpace: space]))
        return try need(CIContext(mtlCommandQueue: queue).createCGImage(drawn, from: drawn.extent))
    }
}
