import AppKit
@testable import AppUI
import Core
import Foundation
import TestSupport
import Testing

/// A window other than a design's, laid out but never put on screen, and drawn like one.
@MainActor
final class TestPanel {
    let controller: NSWindowController
    var window: NSWindow { controller.window! }

    init(_ controller: NSWindowController, dark: Bool = false) async {
        self.controller = controller
        _ = NSApplication.shared
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        await TestWindow.finishOpening(window)
    }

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

    func picture() throws -> Picture { try TestWindow.picture(of: window) }

    /// What each pop-up menu is set to.
    var popUps: [String] {
        Controls.all(in: window).filter { ($0.element.value(forKey: "accessibilityRole") as? String) == "AXPopUpButton" }.map(\.name)
    }
}

/// Compares a window with a committed picture, or makes the picture when `THREEDPO_RECORD_IMAGES`
/// is set. The rules are `ReferenceImageTests`'.
@MainActor
func expectReference(_ name: String, settle: () async -> Void, picture: () throws -> Picture) async throws {
    let reference = ReferenceImageTests.folder.appending(component: "\(name).png")
    let isRecording = ProcessInfo.processInfo.environment["THREEDPO_RECORD_IMAGES"] != nil
    let expected = isRecording ? nil : try Picture(contentsOf: reference)
    let deadline = ContinuousClock.now + .seconds(5)
    var drawn = try picture()
    while ContinuousClock.now < deadline {
        let before = drawn
        if let expected, drawn.pixelsDiffering(from: expected, by: ReferenceImageTests.threshold) <= ReferenceImageTests.allowance { break }
        await settle()
        drawn = try picture()
        if isRecording, drawn.pixelsDiffering(from: before, by: ReferenceImageTests.threshold) == 0 { break }
    }
    try #require(!drawn.isBlank)
    guard let expected else { return try drawn.write(to: reference) }
    let differing = drawn.pixelsDiffering(from: expected, by: ReferenceImageTests.threshold)
    guard differing > ReferenceImageTests.allowance else { return }
    let actual = FileManager.default.temporaryDirectory.appending(component: "3dpo-\(name).png")
    try drawn.write(to: actual)
    Issue.record("\(name): \(differing) pixels differ, within \(drawn.area(differingFrom: expected, by: ReferenceImageTests.threshold)); what was drawn is in \(actual.path(percentEncoded: false))")
}

/// The controls of a window as assistive programs see them, read and pressed from inside the
/// process, which needs no permission.
@MainActor
enum Controls {
    static func all(in window: NSWindow) -> [(name: String, element: NSObject)] {
        func ask(_ object: NSObject, _ message: String) -> Any? {
            let selector = Selector((message))
            return object.responds(to: selector) ? object.perform(selector)?.takeUnretainedValue() : nil
        }
        var found: [(String, NSObject)] = []
        func visit(_ object: Any, _ depth: Int) {
            guard depth < 60, let element = object as? NSObject else { return }
            let name = ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"].lazy
                .map { message in (ask(element, message) as? String) ?? (ask(element, message) as? NSAttributedString)?.string }
                .compactMap { $0 }.first { !$0.isEmpty }
            if let name { found.append((name, element)) }
            for child in ask(element, "accessibilityChildren") as? [Any] ?? [] { visit(child, depth + 1) }
        }
        NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        visit(window.contentView!, 0)
        return found
    }

    static func words(in window: NSWindow) -> String { all(in: window).map(\.name).joined(separator: "\n") }

    /// Presses the button of this name. False if there is none.
    static func press(_ name: String, in window: NSWindow) -> Bool {
        let press = Selector(("accessibilityPerformPress"))
        guard let button = all(in: window).first(where: { $0.name == name && $0.element.responds(to: press) })?.element else { return false }
        _ = button.perform(press)
        return true
    }
}

/// What the tests' pictures show in place of this Mac: made-up places and nobody's home folder.
@MainActor
enum SetupFixtures {
    static func report(missing: Set<ExternalTool> = []) -> EnvironmentReport {
        let found: [ExternalTool: ToolStatus] = [
            .python: .found(at: URL(filePath: "/Toolkit/.venv/bin/python"), detail: "3.12.9"),
            .bambuStudio: .found(at: URL(filePath: "/Applications/BambuStudio.app"), detail: "02.09.02.62"),
            .bambuConnect: .found(at: URL(filePath: "/Applications/Bambu Connect.app"), detail: "2.7.1"),
            .claude: .found(at: URL(filePath: "/opt/homebrew/bin/claude"), detail: nil),
            .codex: .found(at: URL(filePath: "/opt/homebrew/bin/codex"), detail: nil),
        ]
        let lookedIn: [ExternalTool: String] = [
            .python: "/Toolkit/.venv/bin/python", .bambuStudio: "/Applications/BambuStudio.app",
            .bambuConnect: "/Applications/Bambu Connect.app",
        ]
        return EnvironmentReport(tools: found.reduce(into: [:]) { tools, tool in
            tools[tool.key] = missing.contains(tool.key) ? .missing(lookedIn: lookedIn[tool.key] ?? "~/.local/bin, /opt/homebrew/bin, /usr/local/bin") : tool.value
        })
    }

    static func setup(
        missing: Set<ExternalTool> = [], codex: AgentSignIn = .signedIn, links: FakeLinkOpener = FakeLinkOpener(), recorded: Bool = false,
        installer: (any ToolInstaller)? = PretendInstaller(), keys: MemoryKeyStore = MemoryKeyStore(),
        models: @escaping @Sendable (AgentKind) async throws -> [AgentModel] = { _ in standInModels }
    ) -> AppSetup {
        let setup = AppSetup(report: report(missing: missing), signIn: [.claude: .unknown, .codex: codex], links: links, linksAreRecorded: recorded)
        setup.installs = Installs(installer)
        let defaults = UserDefaults(suiteName: "io.github.dhaulagiri.3dpo.tests.\(UUID().uuidString)")!
        setup.access = AgentAccessModel(AgentAccessSettings(defaults: defaults, keys: keys))
        setup.models = AgentModels(AgentModelSettings(defaults: defaults), ask: models)
        return setup
    }

    /// Made up: what the agents offer is theirs to say.
    nonisolated static let standInModels = [AgentModel(id: "large", name: "Large 9.1"), AgentModel(id: "small", name: "Small 9.1")]

    static func offer(_ tool: ExternalTool) -> InstallOffer {
        tool == .claude || tool == .codex
            ? InstallOffer(tool: tool, address: URL(string: "https://claude.ai/install.sh")!, destination: "your home folder", command: "/bin/bash install.sh")
            : InstallOffer(tool: tool, address: URL(string: "https://github.com/bambulab/BambuStudio/releases/download/v1/Bambu_Studio_v1.dmg")!,
                           bytes: 255_390_572, destination: "the Applications folder")
    }

    static let catalogue = PrinterCatalogue(
        models: [
            .init(name: "Bambu Lab A1", nozzles: ["0.4"], plates: ["Cool Plate"], defaultPlate: "Cool Plate"),
            .init(name: "Bambu Lab P2S", nozzles: ["0.2", "0.4"], plates: ["Textured PEI Plate", "Engineering Plate"], defaultPlate: "Textured PEI Plate"),
        ],
        presets: [
            "Bambu Lab P2S 0.4 nozzle": .init(processes: ["0.20mm Standard @BBL P2S", "0.16mm Standard @BBL P2S"],
                                              filaments: ["Bambu PLA Basic @BBL P2S", "Bambu PETG HF @BBL P2S 0.4 nozzle"]),
            "Bambu Lab A1 0.4 nozzle": .init(processes: ["0.20mm Standard @BBL A1"], filaments: ["Bambu PLA Basic @BBL A1"]),
        ])

    /// A design with a print file made of nothing, which stands on disk until the test removes it.
    static func printReady(named name: String = "Parts Tray") throws -> (state: DesignState, folder: URL) {
        let folder = try Fixtures.temporaryFolder("handoff")
        let file = folder.appending(component: "part.gcode.3mf")
        try Data("fake sliced file".utf8).write(to: file)
        let state = DesignFixtures.tray()
        state.title = name
        state.printFile = PrintFile(file: file, name: name, summary: state.sliceSummary!)
        return (state, folder)
    }

    /// The tray in two colours.
    static func twoColours(_ state: DesignState) {
        var summary = state.sliceSummary!
        summary.filaments = [
            FilamentUsage(slot: 1, name: "Bambu PLA Basic @BBL P2S", grams: 30.1, metres: 9.92, colour: "#00AE42"),
            FilamentUsage(slot: 3, name: "Bambu PLA Matte @BBL P2S", grams: 6.1, metres: 2.01, colour: "#FF6A13"),
        ]
        state.sliceSummary = summary
        state.printFile?.summary = summary
    }
}

/// Goes through an install's steps and installs nothing.
struct PretendInstaller: ToolInstaller {
    var problem: InstallProblem?
    /// Called at the end, where a real one has put the program in place.
    var finish: @MainActor @Sendable () -> Void = {}
    var waits = false

    func offer(for tool: ExternalTool) async throws -> InstallOffer { await SetupFixtures.offer(tool) }
    func install(_ offer: InstallOffer, report: @escaping @Sendable (InstallStep) -> Void) async throws {
        report(.downloading(received: 100_000_000, total: offer.bytes))
        if waits { try await Task.sleep(for: .seconds(600)) }
        if let problem { throw problem }
        await finish()
    }
}
