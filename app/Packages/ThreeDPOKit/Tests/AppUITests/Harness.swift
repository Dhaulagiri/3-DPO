import AppKit
@testable import AppUI
import Core
import TestSupport
import Testing
@testable import Viewport

/// A design's real window, laid out but never put on screen, so no test needs Screen Recording
/// or Accessibility permission or disturbs whoever is using the Mac.
@MainActor
final class TestWindow {
    let state: DesignState
    /// What the window asked for, unless it was given something real to ask.
    let actions = RecordingDesignActions()
    let links = FakeLinkOpener()
    let files = FakeDesignFiles()
    let controller: DesignWindowController
    var model: WindowModel { controller.model }
    var window: NSWindow { controller.window! }

    init(_ state: DesignState, actions real: (any DesignActions)? = nil, layout: WindowLayout = WindowLayout(), size: CGSize = WindowLayout.defaultContentSize, dark: Bool = false) async {
        Self.pinAccentColour
        _ = NSApplication.shared
        self.state = state
        controller = DesignWindowController(state: state, actions: real ?? actions, layout: layout, links: links, files: files)
        // Without this the saved toolbar of an earlier run could change the picture.
        window.toolbar?.autosavesConfiguration = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.setContentSize(size)
        await Self.finishOpening(window)
    }

    /// Blue, whatever this Mac's owner has chosen, for this process only: the selected face, the
    /// chips and the user's messages are all drawn in the accent colour.
    private static let pinAccentColour: Void = {
        let defaults = UserDefaults.standard
        var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        arguments["AppleAccentColor"] = 4
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
    }()

    /// Lets a new window be laid out. Nothing has happened to it yet that a test could be waiting to
    /// see the end of, so each turn is over as soon as the run loop has nothing left to do. That is
    /// quicker than `settle` on a quiet Mac, and on a busy one no work is cut short.
    static func finishOpening(_ window: NSWindow) async {
        for _ in 0..<5 {
            window.layoutIfNeeded()
            runLoopUntilIdle()
            try? await Task.sleep(for: .milliseconds(2))
        }
        window.layoutIfNeeded()
    }

    private static func runLoopUntilIdle() {
        let idle = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, .max) { _, _ in
            CFRunLoopStop(CFRunLoopGetMain())
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), idle, .defaultMode)
        CFRunLoopRunInMode(.defaultMode, 0.5, false)
        CFRunLoopRemoveObserver(CFRunLoopGetMain(), idle, .defaultMode)
    }

    /// Lets the window follow a change. AppKit and SwiftUI need the run loop to turn, and the
    /// window's own tasks need this test to give up the main actor.
    func settle() async {
        for _ in 0..<5 {
            turnRunLoop()
            try? await Task.sleep(for: .milliseconds(2))
        }
        window.layoutIfNeeded()
    }

    private func turnRunLoop() {
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
    }

    /// The whole window as a picture at one pixel to the point, drawn the way the app draws one
    /// for a scripted launch.
    func picture() throws -> Picture {
        // Scroll bars fade out over time and depend on the user's settings.
        for scroll in views(NSScrollView.self) { scroll.hasVerticalScroller = false }
        Self.stopSpinners(in: window)
        return try Self.picture(controller.picture(of: window), of: window)
    }

    /// The same for any window, such as Settings.
    static func picture(of window: NSWindow) throws -> Picture {
        stopSpinners(in: window)
        return try picture(DesignWindowController.drawing(of: window), of: window)
    }

    /// Every `ProgressView` that spins, in the toolbar too. A stopped one always stands the same way
    /// round; a turning one is drawn wherever it has got to.
    static func spinners(in window: NSWindow) -> [NSProgressIndicator] {
        func search(_ view: NSView) -> [NSProgressIndicator] { ((view as? NSProgressIndicator).map { [$0] } ?? []) + view.subviews.flatMap(search) }
        return (window.contentView?.superview).map(search)?.filter(\.isIndeterminate) ?? []
    }

    /// Before each picture, because SwiftUI may have made a new one since the last.
    private static func stopSpinners(in window: NSWindow) {
        for spinner in spinners(in: window) { spinner.stopAnimation(nil) }
    }

    private static func picture(_ image: CGImage, of window: NSWindow) throws -> Picture {
        let size = try #require(window.contentView?.superview).bounds.size
        return try Picture(image, width: Int(size.width), height: Int(size.height))
    }

    /// The window's picture once it is ready: when `isReady` says so of a picture, or else the last
    /// one after `limit`.
    ///
    /// `settle` waits for a length of time, and on a busy Mac that can pass before AppKit and
    /// SwiftUI have done their work. AppKit enables and disables the toolbar's buttons on a later
    /// turn of the run loop, for one, and a picture taken before that differs by 194 pixels.
    func picture(within limit: Duration = .seconds(5), when isReady: (Picture) throws -> Bool) async throws -> Picture {
        let deadline = ContinuousClock.now + limit
        var picture = try picture()
        while try !isReady(picture), .now < deadline {
            await settle()
            picture = try self.picture()
        }
        return picture
    }

    /// The 3D view inside the window.
    var surface: ViewportSurface? { views(ViewportSurface.self).first }

    struct Element {
        var role: String
        var name: String
        /// Where it is on the screen, or would be.
        var frame = CGRect.zero
    }

    /// What the window tells assistive programs, read from inside the process, which needs no
    /// permission.
    /// - Parameter root: The window's content unless given; its frame view has the toolbar too.
    func accessibleElements(in root: NSView? = nil) -> [Element] {
        var found: [Element] = []
        // SwiftUI's elements answer these messages without declaring the protocol, so they are
        // sent by name.
        func ask(_ object: NSObject, _ message: String) -> Any? {
            let selector = Selector((message))
            return object.responds(to: selector) ? object.perform(selector)?.takeUnretainedValue() : nil
        }
        func visit(_ object: Any, _ depth: Int) {
            guard depth < 60, let element = object as? NSObject else { return }
            let role = ask(element, "accessibilityRole") as? String ?? ""
            // The parts of a scroll bar are the system's and are not presented on their own.
            if role == "AXScrollBar" { return }
            let names = ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"].map { message in
                let name = ask(element, message)
                return name as? String ?? (name as? NSAttributedString)?.string
            }
            let frame = element.responds(to: Selector(("accessibilityFrame"))) ? (element.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue : nil
            found.append(Element(role: role, name: names.compactMap { $0 }.first { !$0.isEmpty } ?? "", frame: frame ?? .zero))
            // Nor are the two arrows inside a stepper, which itself has a name.
            if role == "AXIncrementor" { return }
            for child in ask(element, "accessibilityChildren") as? [Any] ?? [] { visit(child, depth + 1) }
        }
        // SwiftUI builds its tree only for an app that says an assistive program is listening.
        NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        visit(root ?? window.contentView!, 0)
        return found
    }

    /// Scrolls the Design segment's form to its last section.
    func scrollInspectorToEnd() async {
        let scroll = views(NSScrollView.self, in: controller.panes.inspectorItem.viewController.view).first!
        let document = scroll.documentView!
        // Again if the form was still being laid out, and grew after it was scrolled.
        for _ in 0..<20 {
            document.scroll(CGPoint(x: 0, y: document.isFlipped ? document.bounds.height : 0))
            await settle()
            let shown = scroll.documentVisibleRect
            if document.bounds.height > shown.height, abs(document.bounds.height - shown.maxY) < 1 { return }
        }
    }

    /// The fields of the Design segment that a parameter is typed into. The one before them is for
    /// how many copies to print.
    var parameterFields: [NSTextField] {
        Array(views(NSTextField.self, in: controller.panes.inspectorItem.viewController.view).filter(\.isEditable).dropFirst())
    }

    func views<V: NSView>(_ type: V.Type, in root: NSView? = nil) -> [V] {
        func search(_ view: NSView) -> [V] { ((view as? V).map { [$0] } ?? []) + view.subviews.flatMap(search) }
        return search(root ?? window.contentView!)
    }
}

/// Red, green, blue and a spare byte per pixel, top row first.
struct Picture {
    let width: Int
    let height: Int
    let bytes: [UInt8]

    /// Core Graphics does the scaling and the unpacking, which plain loops are too slow for in a
    /// debug build.
    init(_ image: CGImage, width: Int, height: Int) throws {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try #require(Self.context(buffer.baseAddress, width: width, height: height))
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        (self.width, self.height, self.bytes) = (width, height, bytes)
    }

    init(contentsOf file: URL) throws {
        let image = try #require(NSBitmapImageRep(data: Data(contentsOf: file))?.cgImage)
        try self.init(image, width: image.width, height: image.height)
    }

    private static func context(_ data: UnsafeMutableRawPointer?, width: Int, height: Int) -> CGContext? {
        CGContext(data: data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    }

    func write(to file: URL) throws {
        var bytes = bytes
        let image = try bytes.withUnsafeMutableBytes { try #require(Self.context($0.baseAddress, width: width, height: height)?.makeImage()) }
        try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])).write(to: file)
    }

    /// True for a picture of nothing, which would match any other picture of nothing.
    var isBlank: Bool { stride(from: 4, to: bytes.count, by: 4).allSatisfy { bytes[$0..<$0 + 3] == bytes[0..<3] } }

    /// The smallest rectangle around the pixels that differ from another picture of the same size,
    /// to say where to look.
    func area(differingFrom other: Picture, by threshold: Int) -> CGRect {
        var area = CGRect.null
        for y in 0..<min(height, other.height) {
            for x in 0..<min(width, other.width) {
                let at = (y * width + x) * 4
                if (0..<3).contains(where: { abs(Int(bytes[at + $0]) - Int(other.bytes[at + $0])) > threshold }) {
                    area = area.union(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
        }
        return area
    }

    /// How many pixels differ from another picture by more than `threshold` in some channel.
    func pixelsDiffering(from other: Picture, by threshold: Int) -> Int {
        guard width == other.width, height == other.height else { return width * height }
        let row = width * 4
        return bytes.withUnsafeBytes { mine in
            other.bytes.withUnsafeBytes { theirs in
                (0..<height).reduce(0) { total, y in
                    // Most rows are the same to the last bit, and this is the quick way to see it.
                    if memcmp(mine.baseAddress! + y * row, theirs.baseAddress! + y * row, row) == 0 { return total }
                    return total + (0..<width).count { x in
                        (0..<3).contains { abs(Int(mine[y * row + x * 4 + $0]) - Int(theirs[y * row + x * 4 + $0])) > threshold }
                    }
                }
            }
        }
    }
}
