import AppUI
import Core
import DesignDocument
import os
import Quartz
import SwiftUI

/// The space-bar preview of a saved design. What it shows is `DesignPreview`, from the picture in
/// the package and the record of its current iteration; no code in the design is run or read.
final class PreviewController: NSViewController, QLPreviewingController {
    private static let log = Logger(subsystem: "io.github.dhaulagiri.3dpo.design", category: "preview")

    override func loadView() { view = NSView(frame: NSRect(x: 0, y: 0, width: 560, height: 640)) }

    func preparePreviewOfFile(at url: URL) async throws {
        let glance = PackageGlance(of: url)
        let host = NSHostingView(rootView: DesignPreview(picture: glance.picture, darkPicture: glance.darkPicture, iteration: glance.iteration, units: Self.units))
        host.frame = view.bounds
        host.autoresizingMask = [.width, .height]
        view.addSubview(host)
        preferredContentSize = view.frame.size
        // Read by scripts/quicklook.sh, which may not take a picture of the screen. It names no file.
        Self.log.notice("prepared: picture \(glance.picture?.count ?? 0) bytes, iteration \(glance.iteration != nil), units \(Self.units.rawValue, privacy: .public)")
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        Self.log.notice("shown: \(Int(self.view.frame.width)) x \(Int(self.view.frame.height)), in a window \(self.view.window != nil)")
    }

    /// The app's own setting. This runs in a process and a sandbox of its own, which is let read
    /// the app's preferences and nothing else of it (`com.apple.security.temporary-exception…`).
    private static var units: DisplayUnits {
        let app = Bundle.main.bundleIdentifier?.split(separator: ".").dropLast().joined(separator: ".")
        return UserDefaults(suiteName: app).map { .saved(in: $0) } ?? .imperial
    }
}
