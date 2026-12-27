import AppKit
import AppUI
import Core

// The app target stays thin: the app delegate, the document's window, and the one place that
// decides what a document works with (`AppEnvironment`). Everything else is in the package.

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, SettingsPresenting, AboutPresenting, UpdateChecking {
    private lazy var settings = SettingsCoordinator()
    private lazy var setup = SetupCoordinator()

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Before the system makes the first document, which asks for it.
        _ = AppEnvironment.shared
        MainMenu.install(in: NSApp, documentItems: FileMenu.documentItems(), undoItems: FileMenu.undoItems())
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate()
        AppSetup.shared.lookAgain = { AppEnvironment.lookAgain() }
        AppSetup.shared.glance = { AppEnvironment.shared.configuration.environmentReport() }
        AppSetup.shared.readCatalogue = { AppEnvironment.readCatalogue() }
        // The stand-ins are in the released app too, for trying it, and an environment variable
        // is all it takes to start with them. Such a launch is marked where it cannot be missed,
        // so that its made-up answers are never taken for the printer's or the slicer's.
        if !AppEnvironment.isOrdinary { NSApp.dockTile.badgeLabel = "Test" }
        if AcceptanceRun.startIfAsked() { return }
        ScriptedFiles.makeIfAsked()
        setup.showIfNeeded()
        DesignIndex.tidy()
        ScriptedRun.startIfAsked()
        ScriptedHandoff.startIfAsked()
        ScriptedIntents.startIfAsked()
        ScriptedInstall.startIfAsked()
        _ = Updates.controller
    }

    func applicationDidBecomeActive(_ notification: Notification) { AppSetup.shared.noticeWhatAppeared() }

    /// An acceptance run makes its designs itself, with the menu.
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { !AcceptanceRun.Request.isAsked }

    /// Pictures and models dropped on the Dock icon, or opened with the app from the Finder, start
    /// new designs. The system opens designs itself and does not ask here.
    func application(_ application: NSApplication, open files: [URL]) {
        do {
            for group in DesignWindowController.newDesigns(from: files) {
                let new = try NSDocumentController.shared.openUntitledDocumentAndDisplay(true) as? Document
                new?.designWindow?.take(group)
            }
        } catch {
            application.presentError(error)
        }
    }

    func showSettings(_ sender: Any?) { settings.show() }

    /// The system's About window, with the commit a released app was built from after its version.
    /// scripts/release-build.sh writes it; any other build shows its build number there.
    func showAbout(_ sender: Any?) {
        let commit = Bundle.main.object(forInfoDictionaryKey: "ThreeDPOCommit") as? String
        NSApp.orderFrontStandardAboutPanel(options: commit.map { [.version: $0] } ?? [:])
    }

    func checkForUpdates(_ sender: Any?) { Updates.check(sender) }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action == #selector(checkForUpdates(_:)) ? Updates.canCheck : true
    }

    /// Windows come back as they were, documents included. The app keeps no state that is not
    /// its own, so the secure form is right.
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
}

/// The document commands at the top of the File and Edit menus. They are the system's own: the
/// document and its controller answer them, and the system fills in Revert To and names Undo.
@MainActor
enum FileMenu {
    static func documentItems() -> [NSMenuItem] {
        [
            item("New", #selector(NSDocumentController.newDocument(_:)), "n"),
            item("Open…", #selector(NSDocumentController.openDocument(_:)), "o"),
            .separator(),
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
            item("Save…", #selector(NSDocument.save(_:)), "s"),
            item("Duplicate", #selector(NSDocument.duplicate(_:)), "S"),
            item("Rename…", #selector(NSDocument.rename(_:))),
            item("Move To…", #selector(NSDocument.move(_:))),
            item("Revert to Saved", #selector(NSDocument.revertToSaved(_:))),
            .separator(),
            item("Export Model…", #selector(Document.exportModel(_:))),
            item("Export Without History…", #selector(Document.exportWithoutHistory(_:))),
        ]
    }

    static func undoItems() -> [NSMenuItem] {
        [item("Undo", Selector(("undo:")), "z"), item("Redo", Selector(("redo:")), "Z")]
    }

    private static func item(_ title: String, _ action: Selector, _ key: String = "") -> NSMenuItem {
        NSMenuItem(title: title, action: action, keyEquivalent: key)
    }
}
