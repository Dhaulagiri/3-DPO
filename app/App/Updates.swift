import AppKit
import Sparkle

/// Sparkle, which finds, checks and installs a newer release (docs/release.md). It starts only in
/// a released app: scripts/release-build.sh writes the address of the list of releases and the key
/// their signatures are checked with into the app's Info.plist, and no other build has them. A
/// launch with stand-ins never starts it either.
@MainActor
enum Updates {
    static let controller: SPUStandardUpdaterController? = {
        let info = Bundle.main.infoDictionary ?? [:]
        guard info["SUFeedURL"] is String, info["SUPublicEDKey"] is String, !AppEnvironment.shared.isScripted else { return nil }
        return SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    }()

    static var canCheck: Bool { controller?.updater.canCheckForUpdates ?? false }

    static func check(_ sender: Any?) { controller?.checkForUpdates(sender) }
}
