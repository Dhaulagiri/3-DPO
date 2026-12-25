import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The small picture every iteration keeps: at most 512 pixels on its longer side, stored as
/// HEIC, which came to about 18 KB for the spike's parts. Making one takes some milliseconds and
/// is safe off the main actor.
public struct PreviewImage: Equatable, Sendable {
    public static let maximumSide = 512

    public let heic: Data
    /// The same picture in dark, for a window or a preview that is dark. An iteration made before
    /// there was one has none.
    public private(set) var dark: Data?

    /// Shrinks a picture in any format ImageIO reads. `nil` if it is not a picture.
    public init?(imageData: Data) {
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let small = Self.thumbnail(of: source),
              let heic = Self.encode(small, as: .heic)
        else { return nil }
        self.heic = heic
    }

    /// Shrinks the pictures the viewport drew.
    public init?(_ image: CGImage, dark: CGImage? = nil) {
        guard let png = Self.encode(image, as: .png) else { return nil }
        self.init(imageData: png)
        self.dark = dark.flatMap { Self($0) }?.heic
    }

    /// Pictures that were already made small, read back from a package.
    init(stored heic: Data, dark: Data? = nil) { (self.heic, self.dark) = (heic, dark) }

    /// The stored picture as PNG, for `QuickLook/Preview.png`.
    static func png(fromStored heic: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(heic as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        return encode(image, as: .png)
    }

    private static func thumbnail(of source: CGImageSource) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumSide,
        ] as CFDictionary)
    }

    private static func encode(_ image: CGImage, as type: UTType) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
