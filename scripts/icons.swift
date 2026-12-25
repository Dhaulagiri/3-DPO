// Draws the icon of a saved design from its sources in docs/design:
//
//   swift scripts/icons.swift                    app/App/Design.icns
//   swift scripts/icons.swift <contact.png>      and one picture of it and the app's, on light and on dark
//
// The app's own icon is not made here. It is app/App/AppIcon.icon, a folder of layers that the
// system lights, and darkens or tints as the user has set; Xcode builds it into the app. The
// contact sheet has it as Icon Composer's own tool draws it.
//
// Run it after changing a source, look at the contact sheet, and commit what it wrote. The sources
// are drawn by WebKit, because AppKit's own SVG drawing leaves out the shadows. Nothing is put on
// screen, and nothing is fetched.
import AppKit
import WebKit

let repository = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let sources = repository.appending(components: "docs", "design")
let app = repository.appending(components: "app", "App")

/// Which drawing each size gets: what is thinner than a pixel is left out of the smaller ones.
let documentIcons: [(pixels: Int, source: String)] = [
    (16, "document-16"), (32, "document-64"), (64, "document-64"), (128, "document"), (256, "document"), (512, "document"), (1024, "document"),
]
/// Each icon file: its size in points, and pixels to the point.
let files = [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)]

struct Failure: Error { var message: String }

@MainActor
final class Artist: NSObject, WKNavigationDelegate {
    private var loaded: CheckedContinuation<Void, Never>?
    private var drawn: [String: CGImage] = [:]

    /// A source at 2048 pixels wide, on nothing.
    func drawing(_ name: String) async throws -> CGImage {
        if let done = drawn[name] { return done }
        let svg = try String(contentsOf: sources.appending(component: "\(name).svg"), encoding: .utf8)
        guard let box = svg.firstMatch(of: #/viewBox="0 0 (\d+) (\d+)"/#), let width = Double(box.1), let height = Double(box.2) else {
            throw Failure(message: "\(name).svg has no viewBox")
        }
        let size = CGSize(width: 1024, height: (1024 * height / width).rounded())
        let view = WKWebView(frame: CGRect(origin: .zero, size: size))
        view.setValue(false, forKey: "drawsBackground")
        view.navigationDelegate = self
        view.loadHTMLString("<style>html,body{margin:0;overflow:hidden}svg{display:block;width:100vw}</style>" + svg, baseURL: nil)
        await withCheckedContinuation { loaded = $0 }
        let settings = WKSnapshotConfiguration()
        settings.snapshotWidth = 1024
        settings.afterScreenUpdates = true
        let picture = try await view.takeSnapshot(configuration: settings)
        guard let image = picture.cgImage(forProposedRect: nil, context: nil, hints: nil) else { throw Failure(message: "\(name).svg was not drawn") }
        drawn[name] = image
        return image
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded?.resume()
        loaded = nil
    }
}

func canvas(_ width: Int, _ height: Int) -> CGContext {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.interpolationQuality = .high
    return context
}

/// Halved until it is near the size wanted, so that every pixel of the original counts.
func scaled(_ image: CGImage, to pixels: Int) -> CGImage {
    var image = image
    while image.width >= pixels * 2 {
        let context = canvas(image.width / 2, image.height / 2)
        // Each pixel is then the mean of four, and an edge on a whole pixel stays sharp.
        context.interpolationQuality = .low
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width / 2, height: image.height / 2))
        image = context.makeImage()!
    }
    guard image.width != pixels else { return image }
    let context = canvas(pixels, pixels * image.height / image.width)
    context.draw(image, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
    return context.makeImage()!
}

func write(_ image: CGImage, to file: URL) throws {
    try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: file)
}

func name(_ points: Int, _ scale: Int) -> String { "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png" }

@MainActor
func icons(_ table: [(pixels: Int, source: String)], _ artist: Artist) async throws -> [Int: CGImage] {
    var made: [Int: CGImage] = [:]
    for (pixels, source) in table { made[pixels] = scaled(try await artist.drawing(source), to: pixels) }
    return made
}

func launch(_ tool: String, _ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(filePath: tool)
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw Failure(message: "\(tool) did not work") }
}

/// The app's icon at each size, as the system draws it in light or in dark.
func appIcons(_ sizes: [Int], isDark: Bool) throws -> [Int: CGImage] {
    let tool = "/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool"
    let file = FileManager.default.temporaryDirectory.appending(component: "icon-\(UUID().uuidString).png")
    defer { try? FileManager.default.removeItem(at: file) }
    var made: [Int: CGImage] = [:]
    for size in sizes {
        try launch(tool, [app.appending(component: "AppIcon.icon").path, "--export-image", "--output-file", file.path, "--platform", "macOS",
                          "--rendition", isDark ? "Dark" : "Default", "--width", "\(size)", "--height", "\(size)", "--scale", "1"])
        guard let image = NSBitmapImageRep(data: try Data(contentsOf: file))?.cgImage else { throw Failure(message: "the app's icon was not drawn") }
        made[size] = image
    }
    return made
}

@MainActor
func contactSheet(_ documents: [Int: CGImage], _ artist: Artist, to file: URL) async throws {
    let width = 2200, height = 2800
    let context = canvas(width, height)
    let sizes = [512, 256, 128, 64, 32, 16]
    for (half, isDark) in [false, true].enumerated() {
        let apps = try appIcons(sizes, isDark: isDark)
        let ground = isDark ? CGColor(srgbRed: 0.12, green: 0.125, blue: 0.135, alpha: 1) : CGColor(srgbRed: 0.965, green: 0.965, blue: 0.97, alpha: 1)
        // Core Graphics counts from the bottom.
        let top = height - half * height / 2
        context.setFillColor(ground)
        context.fill(CGRect(x: 0, y: top - height / 2, width: width, height: height / 2))
        func label(_ text: String, x: Int, y: Int) {
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            (text as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [
                .font: NSFont.systemFont(ofSize: 22), .foregroundColor: NSColor(white: isDark ? 0.72 : 0.35, alpha: 1)])
        }
        for (row, set) in [apps, documents].enumerated() {
            var x = 60
            let middle = top - 320 - row * 560
            for size in sizes {
                context.draw(set[size]!, in: CGRect(x: x, y: middle - size / 2, width: size, height: size))
                label("\(size)", x: x + size / 2 - 14, y: middle - size / 2 - 34)
                x += size + 44
            }
            // The three that are too small to judge, eight, six and four times as large.
            context.interpolationQuality = .none
            for (size, times) in [(16, 12), (32, 6), (64, 3)] {
                context.draw(set[size]!, in: CGRect(x: x + 20, y: middle - 96, width: size * times, height: size * times))
                label("\(size), enlarged", x: x + 40, y: middle - 130)
                x += size * times + 24
            }
            context.interpolationQuality = .high
        }
        let word = scaled(try await artist.drawing(isDark ? "wordmark-on-dark" : "wordmark"), to: 440)
        context.draw(word, in: CGRect(x: 60, y: top - 1350, width: word.width, height: word.height))
        let small = scaled(word, to: 120)
        context.draw(small, in: CGRect(x: 560, y: top - 1318, width: small.width, height: small.height))
    }
    try write(context.makeImage()!, to: file)
}

@MainActor
func run() async throws {
    let artist = Artist()
    let documents = try await icons(documentIcons, artist)

    let folder = FileManager.default.temporaryDirectory.appending(component: "Design-\(UUID().uuidString).iconset")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    for (points, scale) in files { try write(documents[points * scale]!, to: folder.appending(component: name(points, scale))) }
    try launch("/usr/bin/iconutil", ["--convert", "icns", "--output", app.appending(component: "Design.icns").path, folder.path])

    if CommandLine.arguments.count > 1 {
        try await contactSheet(documents, artist, to: URL(filePath: CommandLine.arguments[1]))
    }
}

NSApplication.shared.setActivationPolicy(.prohibited)
Task { @MainActor in
    do {
        try await run()
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("icons: \(error)\n".utf8))
        exit(1)
    }
}
NSApplication.shared.run()
