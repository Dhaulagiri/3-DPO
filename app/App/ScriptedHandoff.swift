import AppKit
import AppUI
import Core

/// Prepares a print file and hands it off in a scripted launch, by the menu and the button a
/// person would use, and writes down what it saw. It goes on from `ScriptedRun`, which makes the
/// part. With `THREEDPO_SCRIPTED` and its prompt set, and this as well:
///
///     THREEDPO_SCRIPTED_HANDOFF   where to write the report, as JSON; a picture of the design's
///                                 window and one of Settings are written beside it
///
/// A scripted launch has no link opener that opens anything, and this does nothing without one.
@MainActor
enum ScriptedHandoff {
    static func startIfAsked() {
        guard AppEnvironment.shared.isScripted, AppEnvironment.shared.recordedLinks != nil,
              let path = ProcessInfo.processInfo.environment["THREEDPO_SCRIPTED_HANDOFF"], !path.isEmpty else { return }
        let report = URL(filePath: path)
        Task {
            let seen = await run(picturesBeside: report)
            let data = try? JSONSerialization.data(withJSONObject: seen, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try? data?.write(to: report)
        }
    }

    private static func run(picturesBeside report: URL) async -> [String: Any] {
        guard await WindowDriver.wait(for: { design.map { !ScriptedRun.isRunning && !$0.session.isBusy && $0.session.state.sliceIsCurrent } ?? false }),
              let document = design, let window = document.windowControllers.first?.window else { return ["error": "no sliced part appeared"] }
        let state = document.session.state
        var seen: [String: Any] = ["windowsAtTheStart": NSApp.windows.filter(\.isVisible).map(\.title)]

        let driver = WindowDriver(window: window)
        window.makeKeyAndOrderFront(nil)
        seen["menuItemWasPerformed"] = driver.choose("Prepare Print File")
        _ = await WindowDriver.wait { state.printFile != nil }
        guard let print = state.printFile else { return ["error": "no print file appeared"] }
        seen["printFileExists"] = FileManager.default.fileExists(atPath: print.file.path(percentEncoded: false))
        seen["printFileName"] = print.name
        seen["printSummary"] = print.summary.figures(in: state.units)
        seen["linksAfterPreparing"] = links

        _ = await WindowDriver.wait { driver.control(named: "Send to Bambu Connect") != nil }
        seen["buttonWasPressed"] = driver.press("Send to Bambu Connect")
        _ = await WindowDriver.wait { !links.isEmpty }
        // The views follow a moment later.
        try? await Task.sleep(for: .milliseconds(500))
        seen["linksAfterTheButton"] = links
        seen["windowSaysRecordedNotSent"] = driver.words.contains { $0.contains("was recorded, not sent") }
        try? await driver.picture()?.write(to: report.appendingPathExtension("design.png"))

        seen["settingsWereAskedFor"] = NSApp.sendAction(#selector(SettingsPresenting.showSettings(_:)), to: nil, from: nil)
        let settings = NSApp.windows.first { $0.windowController is SettingsWindowController }
        seen["settingsTabs"] = (settings?.windowController as? SettingsWindowController)?.tabTitles ?? []
        if let settings {
            let driver = WindowDriver(window: settings)
            driver.press("Printer")
            try? await Task.sleep(for: .seconds(1))
            seen["settingsTitle"] = settings.title
            seen["settingsPrinterTabSays"] = driver.words
            picture(of: settings, to: report.appendingPathExtension("settings.png"))
        }
        if var printer = document.session.printer {
            printer.filament = "Bambu PETG HF"
            document.session.setPrinter(printer)
            seen["fileIsWithdrawnWhenThePrinterChanges"] = state.printFile == nil
            _ = await WindowDriver.wait { !document.session.isBusy }
            seen["printerNow"] = document.session.package.printerSettings ?? ""
        }
        return seen
    }

    private static var design: Document? { NSDocumentController.shared.documents.first as? Document }
    private static var links: [String] { (AppEnvironment.shared.recordedLinks ?? []).map(\.absoluteString) }

    /// The window's own views, drawn by the app: not a picture of the screen.
    private static func picture(of window: NSWindow, to file: URL) {
        guard let view = window.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: file)
    }
}
