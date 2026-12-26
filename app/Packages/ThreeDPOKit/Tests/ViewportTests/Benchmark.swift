import AppKit
import Core
import Metal
import QuartzCore
import TestSupport
import Testing
@testable import Viewport

private let benchmarkModel = ProcessInfo.processInfo.environment["VIEWPORT_BENCHMARK_MODEL"]
/// A print with as many lines as the toolkit ever sends.
private let benchmarkLayers = ProcessInfo.processInfo.environment["VIEWPORT_BENCHMARK_LAYERS"]

/// Orbits a dense part, and then the layers of a large print, for ten seconds each in a real window. Run by `scripts/viewport-benchmark.sh`,
/// which makes the part; skipped everywhere else.
@MainActor
@Suite(.enabled(if: benchmarkModel != nil), .serialized)
struct Benchmark {
    static let seconds = 10.0
    /// What the prototype measured at worst.
    static let allowedSlowFrames = 2

    @Test func orbitsWithoutDroppingFrames() async throws {
        let mesh = try ViewportMesh(contentsOf: URL(filePath: benchmarkModel!))
        try await orbit("\(mesh.triangleCount) triangles, \(mesh.faces.count) faces") { try $0.show(mesh, fits: true) }
    }

    @Test(.enabled(if: benchmarkLayers != nil)) func orbitsTheLayersOfALargePrintWithoutDroppingFrames() async throws {
        let reading = ContinuousClock.now
        let layers = try PrintLayers(contentsOf: URL(filePath: benchmarkLayers!))
        print("benchmark: \(layers.data.count / 1_000_000) MB of layers read in \(Int((ContinuousClock.now - reading) / .milliseconds(1))) ms")
        let size = layers.object.high - layers.object.low
        let mesh = MeshFixtures.box(size: [Double(size.x), Double(size.y), layers.height(through: layers.layers.count - 1)])
        try await orbit("\(layers.lineCount) lines, \(layers.layers.count) layers") {
            try $0.show(mesh, fits: true)
            $0.layers = ViewportLayers(print: layers, layer: .max)
        }
    }

    /// How long the GPU takes for a frame of the same, which needs no window and no screen.
    @Test(.enabled(if: benchmarkLayers != nil)) func drawsTheLayersOfALargePrintInTime() throws {
        let layers = try PrintLayers(contentsOf: URL(filePath: benchmarkLayers!))
        let size = layers.object.high - layers.object.low, last = layers.layers.count - 1
        let surface = try makeSurface(MeshFixtures.box(size: [Double(size.x), Double(size.y), layers.height(through: last)]), size: NSSize(width: 1280, height: 786))
        let base = surface.camera
        let start = ContinuousClock.now
        surface.layers = ViewportLayers(print: layers, layer: last)
        print("benchmark: taken to the GPU in \(Int((ContinuousClock.now - start) / .milliseconds(1))) ms")
        for (layer, isMoving) in [(last, true), (last / 2, true), (last, false)] {
            surface.layers = ViewportLayers(print: layers, layer: layer)
            let times = try (0..<60).map { frame in
                surface.camera.azimuth = base.azimuth + Float(frame) / 60 * 2 * .pi
                surface.camera.elevation = 0.5 + 0.35 * sin(Float(frame) / 60 * 2 * .pi)
                return try surface.gpuMilliseconds(isMoving: isMoving)
            }.sorted()
            print("benchmark: \(layers.lines(through: layer)) lines \(isMoving ? "moving" : "at rest"), GPU time per frame without a window, median \(times[30]) ms, longest \(times[59]) ms")
            #expect(times[30] < (isMoving ? 12 : 50))
        }
    }

    private func orbit(_ what: String, show: (ViewportSurface) throws -> Void) async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        if !NSApplication.shared.isRunning { startApp() }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 786), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Viewport benchmark"
        let surface = try makeSurface(nil, size: NSSize(width: 1280, height: 786))
        window.contentView = surface
        // Above other windows: macOS does not show the frames of a covered one.
        window.level = .floating
        window.center()
        window.orderFrontRegardless()
        defer { window.close() }

        let loading = ContinuousClock.now
        try show(surface)
        let loaded = (ContinuousClock.now - loading) / .milliseconds(1)
        try await Task.sleep(for: .seconds(1))
        try #require(window.occlusionState.contains(.visible), "the window must be visible: wake the screen, unlock it and leave full-screen apps")

        let log = FrameLog()
        surface.onFrame = { drawable, commands in
            log.drew(CACurrentMediaTime())
            drawable.addPresentedHandler { log.presented($0.presentedTime) }
            commands.addCompletedHandler { log.gpu($0.gpuEndTime - $0.gpuStartTime) }
        }
        let orbit = Orbit(surface: surface, seconds: Self.seconds)
        let link = surface.displayLink(target: orbit, selector: #selector(Orbit.tick))
        link.add(to: .main, forMode: .common)
        try await Task.sleep(for: .seconds(Self.seconds))
        link.invalidate()
        surface.onFrame = nil
        try await Task.sleep(for: .seconds(0.5))

        let (drawn, shown, gpu) = log.results
        try #require(!gpu.isEmpty && !shown.isEmpty, "no frames reached the screen: was the window covered, or the screen off?")
        let slowDrawn = drawn.filter { $0 > 25 }.count, slowShown = shown.filter { $0 > 25 }.count
        print("""
            benchmark: \(what), \(Int(surface.drawableSize.width)) × \(Int(surface.drawableSize.height)) pixels, \
            display \(window.screen?.maximumFramesPerSecond ?? 0) Hz, loaded in \(Int(loaded)) ms
            benchmark: \(drawn.count + 1) frames drawn, \(slowDrawn) over 25 ms, longest \(drawn.max() ?? 0) ms
            benchmark: \(shown.count + 1) frames shown, \(slowShown) over 25 ms, longest \(shown.max() ?? 0) ms
            benchmark: GPU time per frame, median \(gpu[gpu.count / 2]) ms, 99th percentile \(gpu[gpu.count * 99 / 100]) ms
            """)
        #expect(Double(shown.count) > Self.seconds * 55, "too few frames reached the screen: was the window covered, or the screen off?")
        #expect(slowDrawn <= Self.allowedSlowFrames)
        #expect(slowShown <= Self.allowedSlowFrames)
    }

    /// Runs the application in the background of this test, as in a real app. It has to start from
    /// the run loop: started from a test, which occupies the main queue, it never draws a view.
    /// It is not stopped again, because that also ends the loop the test runner itself depends on.
    private func startApp() {
        RunLoop.main.perform { MainActor.assumeIsolated { NSApplication.shared.run() } }
    }

    @Test func picksEveryFaceAsDrawn() throws {
        let mesh = try ViewportMesh(contentsOf: URL(filePath: benchmarkModel!))
        let check = PickingCheck(try makeSurface(mesh, size: NSSize(width: 1280, height: 786)))
        print("""
            benchmark: \(check.clicked) of \(mesh.faces.count) faces clicked, \(check.asDrawn) as drawn, \(check.asAimed) as aimed, \
            \(check.milliseconds.reduce(0, +) / Double(check.milliseconds.count)) ms on average, \(check.milliseconds.max() ?? 0) ms at most
            """)
        #expect(check.clicked == mesh.pickableFaces.count)
        #expect(check.asDrawn == check.clicked, "\(check.wrong)")
    }

    /// One turn in the given time, swinging 20 degrees up and down.
    @MainActor private final class Orbit: NSObject {
        let surface: ViewportSurface
        let seconds: Double
        let start = CACurrentMediaTime()
        let base: OrbitCamera

        init(surface: ViewportSurface, seconds: Double) {
            self.surface = surface
            self.seconds = seconds
            base = surface.camera
        }

        @objc func tick(_ link: CADisplayLink) {
            let turn = Float((CACurrentMediaTime() - start) / seconds) * 2 * .pi
            surface.camera.azimuth = base.azimuth + turn
            surface.camera.elevation = 0.5 + 0.35 * sin(turn)
        }
    }

    /// Frame times, collected from the main thread and from Metal's own.
    private final class FrameLog: @unchecked Sendable {
        private let lock = NSLock()
        private var drawnAt: [Double] = [], shownAt: [Double] = [], gpuTimes: [Double] = []

        func drew(_ time: Double) { lock.withLock { drawnAt.append(time) } }
        /// The time is 0 for a frame that never reached the screen.
        func presented(_ time: Double) { lock.withLock { if time > 0 { shownAt.append(time) } } }
        func gpu(_ time: Double) { lock.withLock { gpuTimes.append(time * 1000) } }

        /// Milliseconds between frames drawn, between frames shown, and on the GPU, sorted.
        var results: (drawn: [Double], shown: [Double], gpu: [Double]) {
            func gaps(_ times: [Double]) -> [Double] { zip(times.sorted().dropFirst(), times.sorted()).map { ($0 - $1) * 1000 } }
            return lock.withLock { (gaps(drawnAt), gaps(shownAt), gpuTimes.sorted()) }
        }
    }
}
