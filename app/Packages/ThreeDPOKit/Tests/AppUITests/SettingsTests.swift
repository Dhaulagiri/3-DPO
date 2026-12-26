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
        let defaults = UserDefaults(suiteName: "io.github.dhaulagiri.3dpo.tests.\(UUID().uuidString)")!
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

    /// A window that is still being laid out may keep a height it needed for only a moment.
    @Test func askingForTheModelsDoesNotMoveAnything() async throws {
        let (answers, answer) = AsyncStream.makeStream(of: Void.self)
        let setup = SetupFixtures.setup(models: { _ in
            for await _ in answers { break }
            return SetupFixtures.standInModels
        })
        let panel = await panel(model(setup).0, .agents)
        #expect(Controls.words(in: panel.window).contains("Asking Claude Code which models there are…"))
        let whileAsking = panel.window.frame
        answer.finish()
        await panel.settle()
        #expect(!Controls.words(in: panel.window).contains("Asking"))
        #expect(Controls.words(in: panel.window).contains("A larger model may use more of your own plan."))
        #expect(panel.window.frame == whileAsking)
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

    // MARK: Notes

    @Test func aNoteIsChangedAndDeletedWhereTheyAreListed() async {
        let setup = withNotes()
        let panel = await panel(model(setup).0, .notes)
        let words = Controls.words(in: panel.window)
        #expect(words.contains("“Lid too tight”") && words.contains("Snack Box · ") && words.contains("Lid clearance 0.008 in"))
        #expect(words.contains("It came out well. “One leg is a little rough”") && words.contains("They leave this Mac only in what Claude or Codex is told"))

        #expect(Controls.press("Edit the Note on Doll Stool", in: panel.window))
        await panel.settle()
        #expect(Controls.press("It came out well", in: panel.window))
        await panel.settle()
        #expect(Controls.press("Save", in: panel.window))
        await panel.settle()
        #expect(setup.printNotes.notes.contains { $0.text == "One leg is a little rough" && !$0.cameOutWell })
        #expect(Controls.press("Delete the Note on Doll Stool", in: panel.window))
        await panel.settle()
        #expect(setup.printNotes.notes.count == 2 && !Controls.words(in: panel.window).contains("Doll Stool"))
    }

    /// More of them than there is room for scroll, and the window stays a size that fits a screen.
    @Test func manyNotesDoNotMakeTheWindowTaller() async {
        let setup = withNotes()
        let one = setup.printNotes.notes[0].print
        for number in 0..<40 { setup.printNotes.keep(PrintNote(print: one, text: "Note \(number)")) }
        #expect(await panel(model(setup).0, .notes).window.frame.height < 700)
    }

    // MARK: what is missing

    /// Each program in turn hidden from the app: the tab that lists it says so, the first-run
    /// message names it, and both say what it is for and how to get it.
    @Test(arguments: ExternalTool.allCases)
    func aMissingProgramIsExplained(tool: ExternalTool) async {
        let isAgent = AgentKind.allCases.map(\.tool).contains(tool)
        // One agent is enough, so the setup window speaks of agents only when there is none.
        let setup = SetupFixtures.setup(missing: isAgent ? [.claude, .codex] : [tool])
        let tab: SettingsTab = isAgent ? .agents : .tools
        let settings = Controls.words(in: await panel(model(setup).0, tab).window)
        let firstRun = Controls.words(in: await TestPanel(SetupWindowController(setup: setup)).window)
        for words in [settings, firstRun] {
            #expect(words.contains(tool.purpose) && words.contains(tool.howToGet) && words.contains(tool.pageTitle))
        }
        #expect(firstRun.contains(tool.name))
        // What the app installs can be installed from both places, and both say where from first.
        #expect(settings.contains("Install \(tool.name)…") == (tool.source != nil) && firstRun.contains("Install \(tool.name)…") == (tool.source != nil))
        if let source = tool.source { #expect(settings.contains(source) && firstRun.contains(source)) }
        #expect(firstRun.contains("no part can be built") == tool.isNeededToBuild)

        #expect(setup.needsSaying(told: []))
        #expect(setup.needsSaying(told: Set(setup.report.missing)) == tool.isNeededToBuild, "only what stops building is said at every launch")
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
        #expect(known.contains("Signed in") && known.contains("Sign-in not known") && known.contains("counts against your plan"))
        let out = Controls.words(in: await panel(model(SetupFixtures.setup(codex: .notSignedIn)).0, .agents).window)
        #expect(out.contains("Not signed in") && out.contains(AgentKind.codex.signInCommand))
    }

    @Test func aProgramsPageIsOpenedByItsButton() async {
        let links = FakeLinkOpener()
        let panel = await TestPanel(SetupWindowController(setup: SetupFixtures.setup(missing: [.bambuStudio], links: links)))
        #expect(links.opened.isEmpty)
        #expect(Controls.press("Get Bambu Studio", in: panel.window))
        #expect(links.opened == [ExternalTool.bambuStudio.page])
    }

    /// Through the opener every page goes through, and never with a link for Bambu Connect itself.
    @Test func bambuConnectIsGotFromItsMakersPage() async {
        let links = FakeLinkOpener()
        let setup = SetupFixtures.setup(missing: [.bambuConnect], links: links)
        let windows = [await panel(model(setup).0, .tools), await TestPanel(SetupWindowController(setup: setup))]
        for panel in windows {
            #expect(!Controls.words(in: panel.window).contains("Install Bambu Connect"))
            #expect(Controls.press("Open Bambu Lab’s Page", in: panel.window))
        }
        #expect(links.opened.map(\.absoluteString) == Array(repeating: "https://wiki.bambulab.com/en/software/bambu-connect", count: 2))
    }

    /// When the person comes back to the app, and without a button to press.
    @Test func aProgramInstalledElsewhereIsNoticed() async {
        let setup = SetupFixtures.setup(missing: [.bambuConnect, .codex], installer: PretendInstaller(waits: true))
        var there: Set<ExternalTool> = [], looks = 0
        func report() -> EnvironmentReport { SetupFixtures.report(missing: Set([.bambuConnect, .codex]).subtracting(there)) }
        setup.glance = { report() }
        setup.lookAgain = { [unowned setup] in (looks, setup.report) = (looks + 1, report()) }
        let panel = await panel(model(setup).0, .tools)
        setup.noticeWhatAppeared()
        #expect(looks == 0, "nothing has appeared")

        there = [.bambuConnect]
        setup.noticeWhatAppeared()
        await panel.settle()
        #expect(looks == 1 && !Controls.words(in: panel.window).contains("Bambu Connect was not found"))

        // One the app is installing is not taken for ready before its check.
        setup.installs.ask(for: .codex)
        await setup.installs.settle(.codex)
        setup.installs.agree(to: SetupFixtures.offer(.codex))
        there.insert(.codex)
        setup.noticeWhatAppeared()
        #expect(looks == 1 && setup.isMissing(.codex))
        setup.installs.cancel(.codex)
        await setup.installs.settle(.codex)
    }

    // MARK: installing

    @Test func theOtherAgentIsNotSomethingToSetUp() async {
        for (missing, there) in [(ExternalTool.claude, "Claude Code"), (.codex, "Codex")] {
            let setup = SetupFixtures.setup(missing: [missing])
            #expect(!setup.needsSaying(told: []) && setup.toSetUp == [])
            #expect(Controls.words(in: await panel(model(setup).0, .agents).window).contains("Install \(there)…"), "it is still offered in Settings")
        }
    }

    /// Through the window's own buttons: the question comes first, and then the row says it is there.
    @Test(arguments: [ExternalTool.bambuStudio, .claude, .codex])
    func aProgramIsInstalledOnceThePersonAgrees(tool: ExternalTool) async throws {
        final class Mac { var missing: Set<ExternalTool>; init(_ missing: Set<ExternalTool>) { self.missing = missing } }
        let mac = Mac([.bambuStudio, .bambuConnect, .claude, .codex])
        let setup = SetupFixtures.setup(missing: mac.missing, installer: PretendInstaller(finish: { mac.missing.remove(tool) }))
        setup.lookAgain = { [unowned setup] in setup.report = SetupFixtures.report(missing: mac.missing) }
        let panel = await TestPanel(SetupWindowController(setup: setup))
        #expect(Controls.press("Install \(tool.name)…", in: panel.window))
        await setup.installs.settle(tool)
        await panel.settle()
        let offer = SetupFixtures.offer(tool), question = Controls.words(in: panel.window)
        #expect(question.contains("\(tool.maker!), at \(offer.address.absoluteString)"))
        if offer.command != nil { #expect(question.contains("/bin/bash install.sh")) } else { #expect(question.contains("255 MB")) }
        #expect(setup.isMissing(tool), "nothing is installed before the person agrees")

        #expect(Controls.press("Download and Install \(tool.name)", in: panel.window))
        await setup.installs.settle(tool)
        await panel.settle()
        let words = Controls.words(in: panel.window)
        #expect(!setup.isMissing(tool) && words.contains("\(tool.name) is installed"))
        if let other = [ExternalTool.claude: ExternalTool.codex, .codex: .claude][tool] {
            #expect(setup.installs.state(other) == .idle && !words.contains("Install \(other.name)…"), "the one that was not picked is left out")
        }
    }

    @Test func anInstallThatFailsSaysSoAndLeavesTheOtherWay() async {
        let links = FakeLinkOpener()
        let setup = SetupFixtures.setup(missing: [.bambuStudio], links: links, installer: PretendInstaller(problem: .init("What was downloaded is not signed by Bambu Lab.")))
        setup.installs.ask(for: .bambuStudio)
        await setup.installs.settle(.bambuStudio)
        setup.installs.agree(to: SetupFixtures.offer(.bambuStudio))
        await setup.installs.settle(.bambuStudio)
        let panel = await TestPanel(SetupWindowController(setup: setup))
        let words = Controls.words(in: panel.window)
        #expect(words.contains("Bambu Studio was not installed") && words.contains("not signed by Bambu Lab") && words.contains(ExternalTool.bambuStudio.howToGet))
        #expect(Controls.press("Get Bambu Studio", in: panel.window) && links.opened == [ExternalTool.bambuStudio.page])
        #expect(Controls.press("Try Again to Install Bambu Studio", in: panel.window))
    }

    @Test func sayingNoOrStoppingLeavesThingsAsTheyWere() async {
        let setup = SetupFixtures.setup(missing: [.bambuStudio], installer: PretendInstaller(waits: true))
        let installs = setup.installs, offer = SetupFixtures.offer(.bambuStudio)
        installs.agree(to: offer)
        #expect(installs.state(.bambuStudio) == .idle, "nothing was offered yet")
        installs.ask(for: .bambuStudio)
        await installs.settle(.bambuStudio)
        installs.cancel(.bambuStudio)
        #expect(installs.state(.bambuStudio) == .idle)
        installs.ask(for: .bambuStudio)
        await installs.settle(.bambuStudio)
        installs.agree(to: offer)
        installs.cancel(.bambuStudio)
        await installs.settle(.bambuStudio)
        #expect(installs.state(.bambuStudio) == .idle && setup.isMissing(.bambuStudio))
    }

    @Test func withoutAnInstallerOnlyTheMakersPageIsOffered() async {
        let words = Controls.words(in: await TestPanel(SetupWindowController(setup: SetupFixtures.setup(missing: [.bambuStudio], installer: nil))).window)
        #expect(!words.contains("Install Bambu Studio…") && words.contains("Get Bambu Studio"))
    }

    // MARK: API keys

    @Test func aSavedKeyIsNeverShownAgain() async throws {
        let text = "sk-test-0123456789abcdefghijklmnop", store = MemoryKeyStore()
        let setup = SetupFixtures.setup(keys: store), access = try #require(setup.access)
        #expect(AgentKind.allCases.allSatisfy { access.access[$0] == .signIn }, "the person's own sign-in unless they choose otherwise")
        access.choose(.apiKey, for: .claude)
        #expect(!access.save("not a key", for: .claude) && access.problems[.claude] != nil)
        #expect(access.save(" \(text)\n", for: .claude))
        #expect(try store.key(for: .claude) == APIKey(text))
        #expect(try store.key(for: .codex) == nil)
        let panel = await panel(model(setup).0, .agents)
        let words = Controls.words(in: panel.window)
        #expect(words.contains("An API key is saved") && !words.contains("sk-") && !words.contains("mnop"))
        #expect(Controls.press("Remove the API Key for Claude Code", in: panel.window))
        #expect(try store.key(for: .claude) == nil && access.isSaved[.claude] == false)
    }

    @Test func aKeychainThatRefusesIsReported() async {
        let setup = SetupFixtures.setup(keys: MemoryKeyStore(refusal: .init("The user name or passphrase is not correct.")))
        setup.access?.choose(.apiKey, for: .codex)
        #expect(Controls.words(in: await panel(model(setup).0, .agents).window).contains("The Keychain did not allow it"))
    }

    // MARK: pictures

    enum Scene: String, CaseIterable {
        case settingsGeneral, settingsPrinter, settingsAgents, settingsSignIn, settingsTools, toolsMissing, setupNeeded, setupOptional
        case setupAsking, setupInstalling, setupInstalled, setupFailed, settingsKeys, settingsModels, settingsNotes, settingsNotesNone
    }

    private func withNotes() -> AppSetup {
        let setup = SetupFixtures.setup()
        let day = Date(timeIntervalSince1970: 1_767_225_600 + 43_200)
        let box = SentPrint(date: day, design: "Snack Box", printer: "Bambu Lab P2S", nozzle: "0.4", filament: "Bambu PLA Basic", clearances: ["LID_CLEARANCE": 0.2])
        let stool = SentPrint(date: day, design: "Doll Stool", printer: "Bambu Lab P2S", nozzle: "0.4", filament: "Bambu PETG HF")
        setup.printNotes.keep(PrintNote(date: day, print: box, text: "Lid too tight"))
        setup.printNotes.keep(PrintNote(date: day + 86_400, print: stool, text: "One leg is a little rough", cameOutWell: true))
        setup.printNotes.record(FitResult(.fits, clearance: 0.3), of: box, at: day + 172_800)
        return setup
    }

    /// Claude Code with a model chosen, and Codex, whose list could not be loaded.
    private func withModels() async -> AppSetup {
        let setup = SetupFixtures.setup(models: {
            if $0 == .codex { throw AgentFailure(message: "Codex did not start within 90 seconds.") }
            return SetupFixtures.standInModels
        })
        setup.models!.chooseForNewDesigns("large", for: .claude)
        for agent in AgentKind.allCases { await setup.models!.load(agent) }
        return setup
    }

    /// The moments of installing Bambu Studio and Claude Code.
    private func installing(_ scene: Scene) -> AppSetup {
        let studio = ExternalTool.bambuStudio
        let missing: Set<ExternalTool> = scene == .setupInstalled ? [.bambuConnect, .codex] : [studio, .bambuConnect, .claude, .codex]
        let setup = SetupFixtures.setup(missing: missing)
        switch scene {
        case .setupAsking:
            setup.installs.show(.asking(SetupFixtures.offer(studio)), for: studio)
            setup.installs.show(.asking(SetupFixtures.offer(.claude)), for: .claude)
        case .setupInstalling:
            setup.installs.show(.working(.downloading(received: 120_000_000, total: 255_390_572)), for: studio)
        case .setupInstalled:
            for tool in [studio, .claude] { setup.installs.show(.installed, for: tool) }
        default: setup.installs.show(.failed("What was downloaded is not signed by Bambu Lab. It has been deleted."), for: studio)
        }
        return setup
    }

    private func withKeys() throws -> AppSetup {
        let setup = SetupFixtures.setup(codex: .notSignedIn, keys: MemoryKeyStore([.claude: APIKey("sk-test-0123456789abcdefghijklmnop")!]))
        setup.access?.choose(.apiKey, for: .claude)
        setup.access?.choose(.apiKey, for: .codex)
        return setup
    }

    @Test(arguments: Scene.allCases, [false, true])
    func matchesItsReference(scene: Scene, dark: Bool) async throws {
        let panel = switch scene {
        case .settingsGeneral: await panel(model().0, .general, dark: dark)
        case .settingsPrinter: await panel(model().0, .printer, dark: dark)
        case .settingsAgents: await panel(model().0, .agents, dark: dark)
        case .settingsSignIn: await panel(model(SetupFixtures.setup(codex: .notSignedIn)).0, .agents, dark: dark)
        case .settingsTools: await panel(model().0, .tools, dark: dark)
        case .toolsMissing: await panel(model(SetupFixtures.setup(missing: [.bambuStudio, .bambuConnect])).0, .tools, dark: dark)
        case .setupNeeded: await TestPanel(SetupWindowController(setup: SetupFixtures.setup(missing: Set(ExternalTool.allCases)), tallest: 2000), dark: dark)
        case .setupOptional: await TestPanel(SetupWindowController(setup: SetupFixtures.setup(missing: [.bambuConnect])), dark: dark)
        case .setupAsking, .setupInstalling, .setupInstalled, .setupFailed:
            await TestPanel(SetupWindowController(setup: installing(scene), tallest: 2000), dark: dark)
        case .settingsModels: await panel(model(await withModels()).0, .agents, dark: dark)
        case .settingsNotes: await panel(model(withNotes()).0, .notes, dark: dark)
        case .settingsNotesNone: await panel(model().0, .notes, dark: dark)
        case .settingsKeys: await panel(model(try withKeys()).0, .agents, dark: dark)
        }
        try await expectReference("\(scene.rawValue)-\(dark ? "dark" : "light")", settle: panel.settle, picture: panel.picture)
    }

    @Test(arguments: [false, true])
    func theBlockedPartAreaMatchesItsReference(dark: Bool) async throws {
        let window = await blockedWindow(DesignFixtures.empty(), missing: [.bambuStudio], dark: dark)
        try await expectReference("cannotBuild-\(dark ? "dark" : "light")", settle: window.settle, picture: window.picture)
    }
}

/// The Bambu account in Settings, with an account that answers at once.
@MainActor @Suite(.serialized) struct BambuAccountTests {
    private func panel(_ account: FakeBambuAccount) async -> (TestPanel, BambuAccountModel) {
        let setup = SetupFixtures.setup()
        let bambu = BambuAccountModel(account)
        setup.bambu = bambu
        let model = SettingsModel(setup: setup, defaults: UserDefaults(suiteName: "io.github.dhaulagiri.3dpo.tests.\(UUID().uuidString)")!) { _ in }
        model.printer = .init(design: "Parts Tray", settings: .usual)
        let controller = SettingsWindowController(model: model)
        controller.select(.printer)
        let panel = await TestPanel(controller)
        await panel.settle()
        return (panel, bambu)
    }

    @Test func signingInAsksForTheEmailedCodeAndThenShowsThePrinter() async throws {
        let account = FakeBambuAccount(signedIn: false)
        let (panel, model) = await panel(account)
        #expect(Controls.words(in: panel.window).contains("Sign In to Bambu"))
        #expect(model.filaments == .standard(BambuAccountModel.signedOutReason))
        model.signIn(email: "someone@example.com", password: "pw")
        await panel.settle()
        #expect(Controls.words(in: panel.window).contains("Bambu emailed a code to someone@example.com. Type it here."))
        model.finish(code: "123456")
        await panel.settle()
        #expect(account.codes == ["123456"])
        #expect(Controls.words(in: panel.window).contains("Workshop P2S: 3 filaments loaded"))
        #expect(model.filaments.isFromPrinter && model.filaments.filaments.map(\.label) == ["PLA · slot 1", "Empty · slot 2", "PLA · slot 3", "PETG · slot 4"])
        model.signOut()
        await panel.settle()
        #expect(Controls.words(in: panel.window).contains("Sign In to Bambu"))
    }

    @Test func anExpiredSignInIsSaidPlainly() async {
        let account = FakeBambuAccount()
        let (panel, model) = await panel(account)
        await account.say(.expired)
        await panel.settle()
        #expect(Controls.words(in: panel.window).contains("Your Bambu sign-in has expired"))
        guard case .standard(let reason) = model.filaments.source else { return #expect(Bool(false)) }
        #expect(reason.contains("expired"))
    }

    @Test func aRefusalIsShownAsBambuSaidIt() async {
        let account = FakeBambuAccount(signedIn: false)
        account.problem = BambuProblem("Bambu refused: Incorrect password.")
        let (panel, model) = await panel(account)
        model.signIn(email: "someone@example.com", password: "wrong")
        await panel.settle()
        #expect(Controls.words(in: panel.window).contains("Bambu refused: Incorrect password."))
    }
}
