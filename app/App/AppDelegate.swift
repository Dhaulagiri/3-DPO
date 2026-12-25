import AppKit
import AppUI
import Core
import UniformTypeIdentifiers

// The app target stays thin: the app delegate, the document's window, and the one place that
// decides what a document works with (`AppEnvironment`). Everything else is in the package.

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, SettingsPresenting {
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
        AppSetup.shared.readCatalogue = { AppEnvironment.readCatalogue() }
        if AcceptanceRun.startIfAsked() { return }
        ScriptedFiles.makeIfAsked()
        setup.showIfNeeded()
        DesignIndex.tidy()
        ScriptedRun.startIfAsked()
        ScriptedHandoff.startIfAsked()
        ScriptedIntents.startIfAsked()
    }

    /// An acceptance run makes its designs itself, with the menu.
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { !AcceptanceRun.Request.isAsked }

    /// Pictures dropped on the Dock icon, or opened with the app from the Finder, start one new
    /// design with all of them attached. The system opens designs itself and does not ask here.
    func application(_ application: NSApplication, open files: [URL]) {
        let pictures = files.filter(\.isPicture)
        guard !pictures.isEmpty else { return }
        do {
            let new = try NSDocumentController.shared.openUntitledDocumentAndDisplay(true) as? Document
            new?.designWindow?.startPrompt(attaching: pictures)
        } catch {
            application.presentError(error)
        }
    }

    func showSettings(_ sender: Any?) { settings.show() }

    /// Windows come back as they were, documents included. The app keeps no state that is not
    /// its own, so the secure form is right.
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
}

private extension URL {
    /// By its name, as the file may be anything.
    var isPicture: Bool { isFileURL && UTType(filenameExtension: pathExtension)?.conforms(to: .image) == true }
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
