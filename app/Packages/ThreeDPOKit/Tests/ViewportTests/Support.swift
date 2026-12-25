import AppKit
import Core
import Foundation
import ImageIO
import UniformTypeIdentifiers
@testable import Viewport

enum Part {
    /// The filleted plate with 100 bosses from `scripts/viewport-parts/dense_part.py`: 508
    /// faces, tessellated coarsely (0.3 mm, 1.2 rad) to keep the file small.
    static let plate = try! load("plate-508")
    /// The toolkit's own example, `designs/cable-clip`.
    static let clip = try! load("cable-clip")

    static func load(_ name: String) throws -> ViewportMesh {
        try ViewportMesh(contentsOf: resources.appending(component: name + ".pkvm"))
    }

    static let resources = Bundle.module.resourceURL!.appending(component: "Resources")
}

/// An image's pixels as red, green and blue bytes.
struct Pixels {
    let width, height: Int
    private let bytes: [UInt8]

    init(_ image: CGImage) {
        width = image.width
        height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes {
            let context = CGContext(data: $0.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                    bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        self.bytes = bytes
    }

    func colour(x: Int, y: Int) -> SIMD3<Int> {
        let at = (y * width + x) * 4
        return SIMD3(Int(bytes[at]), Int(bytes[at + 1]), Int(bytes[at + 2]))
    }

    func brightness(x: Int, y: Int) -> Int { Int(bytes[(y * width + x) * 4 + 1]) }

    /// The largest difference in any channel at one pixel, counted from the top left.
    func difference(_ other: Pixels, x: Int, y: Int) -> Int {
        let at = (y * width + x) * 4
        return (0..<3).map { abs(Int(bytes[at + $0]) - Int(other.bytes[at + $0])) }.max()!
    }

    /// The share of pixels that differ by more than `tolerance` levels of 255.
    func shareDiffering(from other: Pixels, tolerance: Int) -> Double {
        guard (width, height) == (other.width, other.height) else { return 1 }
        var count = 0
        for y in 0..<height { for x in 0..<width where difference(other, x: x, y: y) > tolerance { count += 1 } }
        return Double(count) / Double(width * height)
    }
}

func writePNG(_ image: CGImage, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw CocoaError(.fileWriteUnknown)
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
}

func readPNG(_ url: URL) throws -> CGImage {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        throw CocoaError(.fileReadCorruptFile)
    }
    return image
}
