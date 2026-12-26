import AppKit
import ImageIO
import UniformTypeIdentifiers

/// A copy of a picture in a form that both agents can look at and the toolkit can trace, for the
/// ones they cannot read: a photo from an iPhone (HEIC), a logo in SVG and the like. The toolkit
/// traces an SVG by its own shapes, and this picture of it only where those have no exact outline.
struct ReadablePicture {
    let data: Data
    let fileExtension: String

    /// What needs no copy.
    private static let readable = ["png", "jpg", "jpeg", "gif", "webp"]
    /// The longer side of a copy, in pixels.
    private static let longestSide = 4096
    /// The same for a drawing, which has no pixels of its own.
    private static let drawingSide: CGFloat = 2048

    /// `nil` for a file that is no picture, that can be read as it is, or that the system cannot
    /// read either.
    init?(copyOf file: URL) {
        let ending = file.pathExtension.lowercased()
        guard !Self.readable.contains(ending), let type = UTType(filenameExtension: ending), type.conforms(to: .image),
              let (image, isOpaque) = type.conforms(to: .svg) ? Self.drawing(file) : Self.photo(file) else { return nil }
        // A photo as a PNG is many times the size.
        let copy = NSBitmapImageRep(cgImage: image)
        guard let data = copy.representation(using: isOpaque ? .jpeg : .png, properties: isOpaque ? [.compressionFactor: 0.9] : [:]) else { return nil }
        self.data = data
        fileExtension = isOpaque ? "jpg" : "png"
    }

    /// Turned the right way up: a phone writes that beside the picture, and a copy would lose it.
    private static func photo(_ file: URL) -> (CGImage, isOpaque: Bool)? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        // Asked of the file: the copy has room for transparency either way.
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let hasAlpha = properties?[kCGImagePropertyHasAlpha] as? Bool ?? false
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longestSide,
        ] as CFDictionary).map { ($0, !hasAlpha) }
    }

    /// On a clear background, which the tracing leaves out.
    private static func drawing(_ file: URL) -> (CGImage, isOpaque: Bool)? {
        guard let image = NSImage(contentsOf: file), image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = drawingSide / max(image.size.width, image.size.height)
        var frame = CGRect(x: 0, y: 0, width: max(1, (image.size.width * scale).rounded()), height: max(1, (image.size.height * scale).rounded()))
        guard let context = CGContext(data: nil, width: Int(frame.width), height: Int(frame.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let graphics = NSGraphicsContext(cgContext: context, flipped: false)
        guard let drawn = image.cgImage(forProposedRect: &frame, context: graphics, hints: nil) else { return nil }
        context.draw(drawn, in: frame)
        return context.makeImage().map { ($0, false) }
    }
}
