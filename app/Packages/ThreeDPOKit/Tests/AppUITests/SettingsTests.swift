import AppKit
@testable import AppUI
import Core
import Foundation
import TestSupport
import Testing

/// The Settings window, and what the app says when something it uses is not on this Mac.
@MainActor @Suite(.serialized) struct SettingsTests {
    private final class Chosen { var printers: [PrinterSettings] = [] }

    private func model(
        _ setup: AppSetup = SetupFixtures.setup(), catalogue: PrinterCatalogue? = SetupFixtures.catalogue, chosen: Chosen = Chosen()
    ) -> (SettingsModel, UserDefaults) {
        let defaults = UserDefaults(suiteName: "local.3dpo.tests.\(UUID().uuidString)")!
        let model = SettingsModel(setup: setup, defaults: defaults) { chosen.printers.append($0) }
        model.catalogue = catalogue
        model.printer = .init(design: "Parts Tray", settings: .usual)
        return (model, defaults)
    }

    private func panel(_ model: SettingsModel, _ tab: SettingsTab, dark: Bool = false) async -> TestPanel {
        let controller = SettingsWindowController(model: model)
        controller.select(tab)
        return await TestPanel(controller, dark: dark)
    }

    @Test func theWindowIsNamedForTheTabShown() {
        let controller = SettingsWindowController(model: model().0)
        #expect(controller.window?.title == "General")
        controller.select(.tools)
        #expect(controller.window?.title == "Tools")
    }

    // MARK: General

    @Test func theUnitsAreImperialUntilChosenAndAreSavedAtOnce() {
        let (model, defaults) = model()
        #expect(model.units == .imperial)
        model.choose(.metric)
        #expect(model.units == .metric && DisplayUnits.saved(in: defaults) == .metric)
        #expect(SettingsModel(setup: model.setup, defaults: defaults) { _ in }.units == .metric)
    }

    /// A design's window on a Mac without some of the programs.
    private func blockedWindow(_ state: DesignState, missing: Set<ExternalTool>, dark: Bool = false) async -> TestWindow {
        let window = await TestWindow(state, dark: dark)
        window.model.setup = SetupFixtures.setup(missing: missing)
        await window.settle()
        return window
    }

    // MARK: Printer

    @Test func aChoiceGoesToTheFrontDesign() {
        let chosen = Chosen()
        let (model, _) = model(chosen: chosen)
        model.choose("Bambu PETG HF", for: \.filament)
        #expect(chosen.printers.map(\.filament) == ["Bambu PETG HF"])
        #expect(model.printer?.settings?.filament == "Bambu PETG HF")
        model.choose("Bambu PETG HF", for: \.filament)
        #expect(chosen.printers.count == 1, "nothing changed")
        model.choose(.tree)
        #expect(chosen.printers.last?.supports == .tree && model.printer?.settings?.supports == .tree)
        model.choose(.off)
        model.choose(amsSlots: 0)
        #expect(chosen.printers.last?.amsSlots == 0 && model.printer?.settings?.amsSlots == 0)
        model.choose(amsSlots: 0)
        #expect(chosen.printers.count == 4, "nothing changed")
        model.choose(amsSlots: 4)
        // The A1 has neither that filament nor that plate.
        model.choose("Bambu Lab A1", for: \.model)
        #expect(chosen.printers.last == PrinterSettings(
            model: "Bambu Lab A1", nozzle: "0.4", plate: "Cool Plate", process: "0.20mm Standard", filament: "Bambu PLA Basic"))
    }

    @Test func theNumberOfSlotsIsShownWhateverItIs() async {
        let (model, _) = model()
        #expect(await panel(model, .printer).popUps.contains("4"))
        model.printer?.settings?.amsSlots = 0
        #expect(await panel(model, .printer).popUps.contains("None"))
        model.printer?.settings?.amsSlots = 5
        #expect(await panel(model, .printer).popUps.contains("5"))
    }

    @Test func thePrinterIsLeftAloneWhileAnAgentWorks() {
        let chosen = Chosen()
        let (model, _) = model(chosen: chosen)
        model.printer?.isBusy = true
        model.choose("Bambu PETG HF", for: \.filament)
        model.choose(amsSlots: 0)
        model.useUsualPrinter()
        model.printer = nil
        model.choose("Bambu PETG HF", for: \.filament)
        #expect(chosen.printers.isEmpty)
    }

    @Test func thePrinterTabHasSomethingToSayInEveryState() async {
        let (model, _) = model()
        model.printer = nil
        #expect(Controls.words(in: await panel(model, .printer).window).contains("No design is open."))
        model.printer = .init(design: "Old Tray", settings: nil)
        #expect(Controls.words(in: await panel(model, .printer).window).contains("saved with “Old Tray” are not complete"))
        model.printer = .init(design: "Parts Tray", settings: .usual)
        model.catalogue = nil
        #expect(Controls.words(in: await panel(model, .printer).window).contains("Bambu Studio, which was not found"))
    }

    // MARK: what is missing

    /// Each program in turn hidden from the app: the tab that lists it says so, the first-run
    /// message names it, and both say what it is for and how to get it.
    @Test(arguments: ExternalTool.allCases)
    func aMissingProgramIsExplained(tool: ExternalTool) async {
        let setup = SetupFixtures.setup(missing: [tool])
        let tab: SettingsTab = AgentKind.allCases.map(\.tool).contains(tool) ? .agents : .tools
        let settings = Controls.words(in: await panel(model(setup).0, tab).window)
        let firstRun = Controls.words(in: await TestPanel(SetupWindowController(setup: setup)).window)
        for words in [settings, firstRun] {
            #expect(words.contains(tool.purpose) && words.contains(tool.howToGet) && words.contains(tool.pageTitle))
        }
        #expect(firstRun.contains(tool.name))
        #expect(firstRun.contains("no part can be built") == tool.isNeededToBuild)

        #expect(setup.needsSaying(told: []))
        #expect(setup.needsSaying(told: [tool]) == tool.isNeededToBuild, "only what stops building is said at every launch")
    }

    /// Someone with the released app has no use for the tools its Python is made with.
    @Test(arguments: [true, false])
    func aMissingPythonIsMadeByHandOrTheAppIsDownloadedAgain(isDevelopmentBuild: Bool) async throws {
        let links = FakeLinkOpener()
        let setup = SetupFixtures.setup(missing: [.python], links: links)
        setup.isDevelopmentBuild = isDevelopmentBuild
        let settings = Controls.words(in: await panel(model(setup).0, .tools).window)
        let firstRun = Controls.words(in: await TestPanel(SetupWindowController(setup: setup)).window)
        let window = await TestWindow(DesignFixtures.empty())
        window.model.setup = setup
        await window.settle()
        for words in [settings, firstRun, Controls.words(in: window.window)] {
            #expect(words.contains("Download 3-DPO again") == !isDevelopmentBuild)
            if !isDevelopmentBuild { #expect(words.contains("damaged") && !words.contains(/\buv\b/)) }
        }
        for words in [settings, firstRun] { #expect(words.contains("uv sync") == isDevelopmentBuild) }
        setup.openPage(of: .python)
        #expect(links.opened.map { $0.host() } == [isDevelopmentBuild ? "docs.astral.sh" : "3dpo.brianrunnells.com"])
    }

    @Test func nothingMissingIsNothingToSay() {
        #expect(!SetupFixtures.setup().needsSaying(told: []))
        #expect(SetupFixtures.setup().whyNothingBuilds == nil)
        let broken = SetupFixtures.setup()
        broken.problem = "The toolkit did not answer."
        #expect(broken.needsSaying(told: Set(ExternalTool.allCases)) && broken.whyNothingBuilds == "The toolkit did not answer.")
    }

    /// Where the part would be, while an agent is at work too: nobody should wait for a part
    /// that cannot come.
    @Test(arguments: [ExternalTool.bambuStudio, .python])
    func thePartAreaSaysWhyNoPartWillCome(tool: ExternalTool) async {
        for state in [DesignFixtures.empty(), DesignState(isTurnRunning: true)] {
            #expect(Controls.words(in: await blockedWindow(state, missing: [tool]).window).contains("Parts Cannot Be Built Yet"))
        }
        // A design that has a part is still there to be looked at.
        #expect(!Controls.words(in: await blockedWindow(DesignFixtures.tray(), missing: [tool]).window).contains("Parts Cannot Be Built Yet"))
    }

    @Test(arguments: [ExternalTool.bambuConnect, .claude, .codex])
    func whatIsNotNeededToBuildDoesNotStopIt(tool: ExternalTool) {
        #expect(SetupFixtures.setup(missing: [tool]).whyNothingBuilds == nil)
    }

    @Test func aSignInIsSaidAsFarAsItIsKnown() async {
        let known = Controls.words(in: await panel(model().0, .agents).window)
        #expect(known.contains("Signed in") && known.contains("Sign-in not known"))
        let out = Controls.words(in: await panel(model(SetupFixtures.setup(codex: .notSignedIn)).0, .agents).window)
        #expect(out.contains("Not signed in") && out.contains("codex login"))
    }

    @Test func aProgramsPageIsOpenedByItsButton() async {
        let links = FakeLinkOpener()
        let panel = await TestPanel(SetupWindowController(setup: SetupFixtures.setup(missing: [.bambuStudio], links: links)))
        #expect(links.opened.isEmpty)
        #expect(Controls.press("Get Bambu Studio", in: panel.window))
        #expect(links.opened == [ExternalTool.bambuStudio.page])
    }

    // MARK: pictures

    enum Scene: String, CaseIterable { case settingsGeneral, settingsPrinter, settingsAgents, settingsTools, toolsMissing, setupNeeded, setupOptional }

    @Test(arguments: Scene.allCases, [false, true])
    func matchesItsReference(scene: Scene, dark: Bool) async throws {
        let panel = switch scene {
        case .settingsGeneral: await panel(model().0, .general, dark: dark)
        case .settingsPrinter: await panel(model().0, .printer, dark: dark)
        case .settingsAgents: await panel(model().0, .agents, dark: dark)
        case .settingsTools: await panel(model().0, .tools, dark: dark)
        case .toolsMissing: await panel(model(SetupFixtures.setup(missing: [.bambuStudio, .bambuConnect])).0, .tools, dark: dark)
        case .setupNeeded: await TestPanel(SetupWindowController(setup: SetupFixtures.setup(missing: Set(ExternalTool.allCases))), dark: dark)
        case .setupOptional: await TestPanel(SetupWindowController(setup: SetupFixtures.setup(missing: [.codex])), dark: dark)
        }
        try await expectReference("\(scene.rawValue)-\(dark ? "dark" : "light")", settle: panel.settle, picture: panel.picture)
    }

    @Test(arguments: [false, true])
    func theBlockedPartAreaMatchesItsReference(dark: Bool) async throws {
        let window = await blockedWindow(DesignFixtures.empty(), missing: [.bambuStudio], dark: dark)
        try await expectReference("cannotBuild-\(dark ? "dark" : "light")", settle: window.settle, picture: window.picture)
    }
}
