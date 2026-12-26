import AppKit
import AppUI
import Core
import EngineBridge
import TestSupport

/// Shows the setup window on a Mac that has none of the programs, and installs made-up ones, by
/// the buttons a person would press. With `THREEDPO_SCRIPTED` set, and this as well:
///
///     THREEDPO_SCRIPTED_INSTALL   where to write the report, as JSON; pictures of the setup window
///                                 are written beside it
///
/// Nothing is downloaded and nothing on this Mac is looked at or changed: the programs are looked
/// for, and put, in folders beside the report, and the downloads are generated here.
@MainActor
enum ScriptedInstall {
    private static let report: URL? = {
        let environment = ProcessInfo.processInfo.environment
        guard environment[AppEnvironment.scriptedVariable]?.isEmpty == false, let path = environment["THREEDPO_SCRIPTED_INSTALL"], !path.isEmpty else { return nil }
        return URL(filePath: path)
    }()
    private static var folder: URL? { report?.deletingLastPathComponent().appending(component: "stand-in-mac") }

    /// Where the programs are looked for in such a launch, and nowhere else.
    static var configuration: EngineConfiguration? {
        guard let folder else { return nil }
        var configuration = EngineConfiguration.standard()
        configuration.bambuStudio = folder.appending(path: "Applications/BambuStudio.app")
        configuration.bambuConnect = folder.appending(path: "Applications/Bambu Connect.app")
        (configuration.claude, configuration.codex) = (nil, nil)
        configuration.commandFolders = [folder.appending(path: "home/.local/bin")]
        return configuration
    }

    private static let choices = "io.github.dhaulagiri.3dpo.scripted.install.\(ProcessInfo.processInfo.processIdentifier)"

    static let installer: ProgramInstaller? = {
        guard let folder else { return nil }
        let studio = "https://github.com/bambulab/BambuStudio/releases/download/v0.0.0/Bambu_Studio_stand-in.dmg"
        do {
            let applications = folder.appending(component: "Applications"), home = folder.appending(component: "home")
            for place in [applications, home] { try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true) }
            let image = try StandInPrograms.diskImage(app: "BambuStudio.app", identifier: "com.bambulab.bambu-studio")
            return ProgramInstaller(
                places: .init(applications: applications, home: home, scratch: folder),
                downloader: StandInDownloader([
                    "https://api.github.com/repos/bambulab/BambuStudio/releases/latest": StandInPrograms.release(image: image, address: studio, sha256: nil),
                    studio: image, "https://chatgpt.com/codex/install.sh": StandInPrograms.installer(of: "codex"),
                ], pace: .milliseconds(100)),
                signatures: StandInSignatures(),
                unchecked: UncheckedPrograms(defaults: UserDefaults(suiteName: choices)!))
        } catch {
            return nil
        }
    }()

    static func startIfAsked() {
        guard AppEnvironment.shared.isScripted, let report else { return }
        Task {
            let seen = await run(picturesBeside: report)
            let data = try? JSONSerialization.data(withJSONObject: seen, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try? data?.write(to: report)
        }
    }

    private static func run(picturesBeside report: URL) async -> [String: Any] {
        var window: NSWindow? { NSApp.windows.first { $0.windowController is SetupWindowController } }
        guard await WindowDriver.wait(.seconds(20), for: { window?.isVisible == true }), let window else { return ["error": "no setup window appeared"] }
        let driver = WindowDriver(window: window)
        var seen: [String: Any] = [:]
        func missing() -> [String] { AppSetup.shared.report.missing.map(\.rawValue) }
        func picture(_ name: String) async {
            guard let image = try? await (window.windowController as? SetupWindowController)?.pictureOffScreen(dark: false) else { return }
            try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: report.appendingPathExtension("\(name).png"))
        }
        seen["missingAtTheStart"] = missing()
        seen["setupSaysAtTheStart"] = driver.words
        await picture("1-setup")

        for tool in ["Bambu Studio", "Codex"] {
            let name = tool.replacing(" ", with: "")
            seen["\(name)InstallWasPressed"] = driver.press("Install \(tool)…")
            _ = await WindowDriver.wait { driver.control(named: "Download and Install \(tool)") != nil }
            seen["\(name)Question"] = driver.words
            await picture("2-\(name)-question")
            seen["\(name)AgreeWasPressed"] = driver.press("Download and Install \(tool)")
            seen["\(name)ShowedProgress"] = await WindowDriver.wait(.seconds(5)) { driver.words.contains { $0.hasPrefix("Downloading: ") } }
            await picture("3-\(name)-progress")
            seen["\(name)IsInstalled"] = await WindowDriver.wait(.seconds(30)) { driver.words.contains { $0.contains("\(tool) is installed") } }
        }
        await picture("4-installed")
        seen["missingAtTheEnd"] = missing()

        _ = NSApp.sendAction(#selector(SettingsPresenting.showSettings(_:)), to: nil, from: nil)
        if let settings = NSApp.windows.first(where: { $0.windowController is SettingsWindowController }) {
            let driver = WindowDriver(window: settings)
            driver.press("Agents")
            try? await Task.sleep(for: .seconds(1))
            seen["settingsAgentsSays"] = driver.words
        }
        UserDefaults.standard.removePersistentDomain(forName: choices)
        return seen
    }
}
