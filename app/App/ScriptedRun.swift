import AppKit
import Core
import Session

/// Lets a scripted launch be checked without clicking in the app and without a picture of the
/// screen, neither of which a test may ask permission for.
///
/// With `THREEDPO_SCRIPTED` set, and a report asked for as well, the app waits for its first
/// document's window, sends the prompt if there is one, waits until the design has settled, and
/// writes what it then sees:
///
///     THREEDPO_SCRIPTED_PROMPT   the prompt to send; without one the document is only looked at
///     THREEDPO_SCRIPTED_SAVE     where to save the document at the end, as Save As would
///     THREEDPO_SCRIPTED_REPORT   where to write the report, as JSON; a picture of the window,
///                                with the part as the 3D view shows it, is written beside it
///                                with `.png` added
///
/// With `THREEDPO_SCRIPTED_ENGINE` as well the part is really built, by the Python it reports.
///
/// It does nothing in an ordinary launch.
@MainActor
enum ScriptedRun {
    /// True until the report is written. The window's views are away while its picture is drawn.
    private(set) static var isRunning = false

    static func startIfAsked() {
        let environment = ProcessInfo.processInfo.environment
        guard AppEnvironment.shared.isScripted, let path = environment["THREEDPO_SCRIPTED_REPORT"] else { return }
        let report = URL(filePath: path)
        isRunning = true
        Task {
            defer { isRunning = false }
            var seen: [String: Any] = ["processID": ProcessInfo.processInfo.processIdentifier]
            guard let document = await firstDocument() else {
                return write(["error": "no document window appeared"], to: report)
            }
            seen["atLaunch"] = describe(document)
            if let prompt = environment["THREEDPO_SCRIPTED_PROMPT"] {
                document.session.send(Prompt(prompt))
                seen["whileTheTurnRuns"] = describe(document)
            }
            // The first start of the real engine on a Mac can take a minute or more.
            let usesRealEngine = environment[AppEnvironment.scriptedEngineVariable] != nil
            let start = ContinuousClock.now
            let deadline = start + .seconds(usesRealEngine ? 600 : 60)
            while document.session.isBusy, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
            if usesRealEngine {
                seen["python"] = AppEnvironment.shared.configuration.python?.path ?? ""
                seen["secondsUntilSettled"] = (ContinuousClock.now - start) / .seconds(1)
            }
            // The views follow the state a moment later.
            try? await Task.sleep(for: .milliseconds(500))
            seen["afterTheTurn"] = describe(document)
            do {
                try await document.windowControllers.first?.window.map(WindowDriver.init)?.picture()?.write(to: report.appendingPathExtension("png"))
            } catch {
                seen["pictureError"] = String(describing: error)
            }
            if let file = environment["THREEDPO_SCRIPTED_SAVE"] {
                seen["saveError"] = await save(document, to: URL(filePath: file)).map { String(describing: $0) }
            }
            write(seen, to: report)
        }
    }

    private static func save(_ document: Document, to file: URL) async -> (any Error)? {
        await withCheckedContinuation { done in
            document.save(to: file, ofType: DocumentType.typeIdentifier, for: .saveAsOperation) { done.resume(returning: $0) }
        }
    }

    private static func firstDocument() async -> Document? {
        for _ in 0..<200 {
            if let document = NSDocumentController.shared.documents.first as? Document,
               document.windowControllers.first?.window?.isVisible == true {
                return document
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return nil
    }

    private static func describe(_ document: Document) -> [String: Any] {
        let state = document.session.state
        let window = document.windowControllers.first?.window
        var views = 0
        func count(_ view: NSView?) {
            guard let view else { return }
            views += 1
            view.subviews.forEach(count)
        }
        count(window?.contentView)
        return [
            "windows": NSApp.windows.filter(\.isVisible).map(\.title),
            "windowTitle": window?.title ?? "",
            "windowIsVisible": window?.isVisible ?? false,
            "windowSize": window.map { [$0.frame.width, $0.frame.height] } ?? [],
            "windowController": window?.windowController.map { String(describing: type(of: $0)) } ?? "",
            "viewsInWindow": views,
            "toolbarItems": window?.toolbar?.items.count ?? 0,
            // As the system leaves them: it adds commands of its own.
            "fileMenu": titles(in: "File"), "editMenu": titles(in: "Edit"), "viewMenu": titles(in: "View"), "windowMenu": titles(in: "Window"),
            // A second Share menu would be the system's, which asks nothing before it shares.
            "shareMenu": NSApp.mainMenu?.item(withTitle: "File")?.submenu?.items.filter { $0.title == "Share" }.map { $0.submenu?.items.map(\.title) ?? [] } ?? [],
            "documents": NSDocumentController.shared.documents.map { $0.displayName ?? "" },
            "documentName": document.displayName ?? "",
            "documentIsEdited": document.isDocumentEdited,
            "iterations": state.iterations.map { "\($0.kind.rawValue): \($0.summary)" },
            "headIsLast": state.head == state.iterations.last?.id,
            "previews": state.previews.count,
            "transcriptItems": state.transcript.count,
            "hasPart": state.hasPart,
            "sizeInMillimetres": state.size ?? [],
            "parameters": state.parameters.map(\.name),
            "isTurnRunning": state.isTurnRunning,
            "status": state.activity.line(in: state.units),
            "undo": document.undoManager?.canUndo == true ? document.undoManager?.undoMenuItemTitle ?? "" : "",
        ]
    }

    private static func titles(in menu: String) -> [String] {
        NSApp.mainMenu?.item(withTitle: menu)?.submenu?.items.filter { !$0.isHidden && !$0.isSeparatorItem }.map(\.title) ?? []
    }

    private static func write(_ report: [String: Any], to file: URL) {
        let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        try? data?.write(to: file)
    }
}
