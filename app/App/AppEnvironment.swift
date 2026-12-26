import AgentKit
import AppKit
import AppUI
import BambuCloud
import Core
import DesignDocument
import EngineBridge
import Session
import TestSupport
import Viewport

/// What every document in this run of the app works with: the agents, the engine, the templates,
/// what opens links, what installs programs and what keeps API keys. This file is the only place
/// that decides between the real ones and the stand-ins, and the only place that reads
/// `THREEDPO_SCRIPTED`, `THREEDPO_REHEARSAL` and `THREEDPO_FAKE_LINKS`.
@MainActor
struct AppEnvironment {
    /// Set to anything to run the app with the scripted agent and the fake engine: no agent is
    /// launched, no Python is started, and no link leaves the app.
    static let scriptedVariable = "THREEDPO_SCRIPTED"
    /// Set to anything as well to build and slice with the real engine in such a launch. The agent
    /// is still the scripted one, and links are still only recorded. It is for trying a released
    /// app's own Python (scripts/release-build.sh).
    static let scriptedEngineVariable = "THREEDPO_SCRIPTED_ENGINE"
    /// Set to a folder to run the app with its real engine and real slicing, and with a stand-in for
    /// the agent that edits the design as one would (`RehearsalAgent`). It is for rehearsing the
    /// acceptance run (`AcceptanceRun`) without the live agents, which it never starts. The folder
    /// holds `tray.py`, the design the stand-in "writes", and designs are worked on in it, so that
    /// they are there again when the app is started a second time.
    ///
    /// With `THREEDPO_SCRIPTED` as well, the same stand-in works with the fake engine: the UI tests
    /// use it to add a base, which no recorded session does.
    static let rehearsalVariable = "THREEDPO_REHEARSAL"
    /// Set to anything as well to rehearse things going wrong: the stand-in asks to run a command,
    /// and never finishes the change to a clicked face.
    static let troubleVariable = "THREEDPO_REHEARSAL_TROUBLE"
    /// Set to anything to run the app as it is, with real agents and the real engine, but with a
    /// link opener that opens nothing: Bambu Connect stays closed, and the window says that the
    /// link was recorded and not sent. For the milestone run (docs/architecture.md, step 7).
    static let fakeLinksVariable = "THREEDPO_FAKE_LINKS"
    /// The file each link asked for in such a launch is added to, one to a line. Naming one is
    /// asking for such a launch, so that a forgotten first variable never opens a link.
    static let fakeLinksFileVariable = "THREEDPO_FAKE_LINKS_FILE"

    var session: SessionEnvironment
    /// Opens links in other apps. This is how a print file reaches Bambu Connect; nothing in the
    /// app sends a job to the printer.
    var links: any LinkOpener
    var isScripted: Bool
    /// Installs what is missing. `nil` in a launch with stand-ins that is not about installing.
    var installer: ProgramInstaller?
    /// Whose account each agent works under.
    var access: AgentAccessSettings
    /// The model each agent starts a new design with.
    var models: AgentModelSettings
    /// Something other than a missing program that stops the app from building, to say at launch.
    var problem: String?
    /// Where the programs are looked for.
    var configuration = EngineConfiguration.standard()
    /// The user's Bambu account, which only reads what the printer reports. `nil` in a launch with
    /// stand-ins or a rehearsal, where the windows offer Bambu's standard colours.
    var bambu: (any BambuAccount)?

    private(set) static var shared: AppEnvironment = make()

    /// Once for the whole run: it shows what is under way while the programs are looked for again.
    private static func connect(_ environment: AppEnvironment) {
        let setup = AppSetup.shared
        guard setup.access == nil else { return }
        setup.access = AgentAccessModel(environment.access)
        // Through whatever starts the agents, so that a launch with stand-ins asks no real one.
        setup.models = AgentModels(environment.models) { try await shared.session.agents.models(of: $0) }
        // A launch for trying the app neither reads the person's own notes nor adds to them.
        if isOrdinary { setup.printNotes = PrintNotes(file: printNotesFile) }
        if let bambu = environment.bambu { setup.bambu = BambuAccountModel(bambu) }
        guard let installer = environment.installer else { return }
        setup.installs = Installs(installer)
        Task { await installer.finishChecks() }
    }

    /// Beside Codex's folder, in the app's own.
    private static var printNotesFile: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: AgentKind.codexHome).deletingLastPathComponent().appending(component: "Print notes.json")
    }

    private static func make() -> AppEnvironment {
        let environment = isAsked(scriptedVariable) ? scripted() : real()
        AppSetup.shared.links = environment.links
        AppSetup.shared.linksAreRecorded = recordsLinks || environment.isScripted
        AppSetup.shared.usesTools = !environment.isScripted
        AppSetup.shared.report = environment.configuration.environmentReport()
        let agents = LocatingAgents.configuration(environment.configuration)
        if !environment.isScripted {
            // The user signs in to Codex for this folder, so it is there before they are told how.
            if agents.codex != nil { try? agents.prepareForSignIn() }
            AppSetup.shared.signIn = Dictionary(uniqueKeysWithValues: AgentKind.allCases.map { ($0, agents.signIn(of: $0)) })
        } else {
            AppSetup.shared.signIn = [.claude: .unknown, .codex: .notSignedIn]
        }
        connect(environment)
        AppSetup.shared.problem = environment.problem
        return environment
    }

    /// Looks for the programs again, for Settings and the first-run message. Documents opened
    /// from now on get what was found.
    static func lookAgain() { shared = make() }

    private static var isReadingCatalogue = false

    /// Bambu Studio's presets are a few thousand files, read once and off the main thread.
    static func readCatalogue() {
        guard AppSetup.shared.catalogue == nil, !isReadingCatalogue, case .found(let studio, _) = AppSetup.shared.report.tools[.bambuStudio] else { return }
        isReadingCatalogue = true
        Task {
            AppSetup.shared.catalogue = await Task.detached { PresetReader.catalogue(bambuStudio: studio) }.value
            isReadingCatalogue = false
        }
    }

    private static func isAsked(_ variable: String) -> Bool { value(of: variable) != nil }

    private static func value(of variable: String) -> String? {
        ProcessInfo.processInfo.environment[variable].flatMap { $0.isEmpty ? nil : $0 }
    }

    /// One recorder for the whole run, however often the app looks for its programs again.
    private static let recorder = RecordingLinkOpener(
        file: value(of: fakeLinksFileVariable).map { URL(filePath: $0) } ?? AcceptanceRun.Request.folder?.appending(component: "links.txt"))

    /// Whether links are written down and never opened. A launch for an acceptance run or for a
    /// rehearsal always does that, whatever else is set and however its variables are spelled:
    /// any variable that begins as theirs do is enough.
    fileprivate static let recordsLinks: Bool = isAsked(fakeLinksVariable) || isAsked(fakeLinksFileVariable)
        || isNamed(AcceptanceRun.Request.variable) || isNamed(rehearsalVariable)

    /// An ordinary launch, by the user for their own designs. Only such a one tells the system
    /// about designs.
    static var isOrdinary: Bool { !isAsked(scriptedVariable) && !recordsLinks }

    /// The only place the real link opener is made.
    private static func realLinks() -> any LinkOpener { recordsLinks ? recorder : WorkspaceLinkOpener() }

    /// Whether any variable begins with this name, whatever it is set to.
    private static func isNamed(_ beginning: String) -> Bool {
        ProcessInfo.processInfo.environment.keys.contains { $0.hasPrefix(beginning) }
    }

    /// The agents of a launch that is not all stand-ins. A rehearsal, however badly it is asked
    /// for, never gets the live ones.
    private static func agents(_ configuration: EngineConfiguration, _ access: AgentAccessSettings) -> any AgentLauncher {
        isNamed(rehearsalVariable) ? rehearsalAgents() : LocatingAgents(engine: configuration, access: access, unchecked: unchecked)
    }

    /// Programs installed from here that the app will not use yet.
    private static let unchecked = UncheckedPrograms(defaults: .standard)

    private static func rehearsalAgents() -> RehearsalAgents {
        RehearsalAgents(folder: value(of: rehearsalVariable).map { URL(filePath: $0) }, trouble: isAsked(troubleVariable))
    }

    // MARK: the real thing

    private static func real() -> AppEnvironment {
        let configuration = EngineConfiguration.standard()
        let (template, problem) = template(configuration)
        // The only place the Keychain and the network are used from. A rehearsal has neither.
        let isRehearsal = isNamed(rehearsalVariable)
        let access = AgentAccessSettings(defaults: .standard, keys: isRehearsal ? MemoryKeyStore() : KeychainStore())
        let models = AgentModelSettings(defaults: .standard)
        let installer = isRehearsal ? nil : ProgramInstaller(
            places: .init(applications: URL(filePath: "/Applications"), home: FileManager.default.homeDirectoryForCurrentUser),
            downloader: WebDownloader(), signatures: MakerSignatures(), unchecked: unchecked)
        let session = SessionEnvironment(
            agents: agents(configuration, access),
            makeEngine: { engine(for: $0, configuration) },
            makeToolServer: { try ToolServer(handler: $0) },
            template: template,
            workingFolders: workingFolders(),
            picture: Pictures.preview,
            models: { models.all },
            effort: { models.effort },
            filaments: { AppSetup.shared.bambu?.filaments },
            printNotes: { AppSetup.shared.printNotes.relevant(to: $0) },
            findDesign: SavedDesigns.file)
        let bambu = isRehearsal ? nil : BambuCloud(passes: BambuKeychain(), transport: URLSessionTransport(), userAgent: "3-DPO/\(version)")
        return AppEnvironment(session: session, links: realLinks(), isScripted: false, installer: installer, access: access, models: models, problem: problem, configuration: configuration, bambu: bambu)
    }

    /// This copy's version, as Bambu's cloud is told it with the app's name.
    private static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    private nonisolated static func engine(for design: DesignLocation, _ configuration: EngineConfiguration) -> any Engine {
        let engine = WorkerEngine(design: design, configuration: configuration)
        // The workers take a few seconds to start, so they start before they are needed.
        Task.detached(priority: .utility) { try? await engine.warmUp() }
        return engine
    }

    /// Without the toolkit no part can be built, but a design can still be opened, and one that is
    /// started has a printer of its own to be sliced for later.
    private static func template(_ configuration: EngineConfiguration) -> (DesignTemplate, problem: String?) {
        let empty = DesignTemplate(code: "", printerSettings: usualPrinter, instructions: [:])
        guard case .found = configuration.status(of: .python) else { return (empty, nil) }
        do {
            return (try Templates.fromToolkit(configuration), nil)
        } catch {
            return (empty, error.localizedDescription)
        }
    }

    /// The `printer.toml` of a design started where the toolkit has none, as in a released app, or
    /// could not be asked. The toolkit
    /// asks for the two applications as well, and uses the ones the app names instead.
    fileprivate nonisolated static let usualPrinter = PrinterSettings.usual.written(into: """
        [apps]
        bambu_studio = "/Applications/BambuStudio.app"
        bambu_connect = "/Applications/Bambu Connect.app"

        """)

    /// Each design is worked on in a folder here, named by an id its document keeps. Everything
    /// in one can be made again from its document. The path has no spaces: it is handed to
    /// command-line programs.
    static func workingFolders() -> URL {
        if let folder = value(of: rehearsalVariable) { return URL(filePath: folder).appending(component: "Designs") }
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appending(components: Bundle.main.bundleIdentifier ?? "io.github.dhaulagiri.3dpo", "Designs")
    }

    // MARK: the stand-ins

    private static let scriptedLinks = FakeLinkOpener()

    /// What a launch without the real link opener was asked to open. `nil` in an ordinary launch.
    var recordedLinks: [URL]? { (links as? RecordingLinkOpener)?.asked ?? (links as? FakeLinkOpener)?.opened }

    /// Keys saved in a scripted launch are gone with it, and so is what was chosen.
    private static let scriptedDefaults = UserDefaults(suiteName: "io.github.dhaulagiri.3dpo.scripted.\(ProcessInfo.processInfo.processIdentifier)") ?? .standard
    private static let scriptedAccess = AgentAccessSettings(defaults: scriptedDefaults, keys: MemoryKeyStore())
    private static let scriptedModels = AgentModelSettings(defaults: scriptedDefaults)

    private static func scripted() -> AppEnvironment {
        let configuration = ScriptedInstall.configuration ?? EngineConfiguration.standard()
        let usesRealEngine = isAsked(scriptedEngineVariable)
        let standIn = DesignTemplate(
            code: "\"\"\"block: describe what the part is for and how it is used.\"\"\"\n\nLENGTH = 40\nWIDTH = 20\nHEIGHT = 10\n",
            printerSettings: usualPrinter,
            instructions: [.imperial: "A scripted run: no agent reads this.", .metric: "A scripted run: no agent reads this."])
        let (template, problem) = usesRealEngine ? template(configuration) : (standIn, nil)
        let session = SessionEnvironment(
            agents: isNamed(rehearsalVariable) ? rehearsalAgents() : RecordedAgents(),
            makeEngine: { usesRealEngine ? engine(for: $0, configuration) : FakeEngine(design: $0) },
            template: template,
            // Not among the user's own designs, and gone when the system clears its temporary files.
            workingFolders: FileManager.default.temporaryDirectory.appending(component: "3dpo-scripted-\(UUID().uuidString)"),
            picture: Pictures.preview,
            models: { [scriptedModels] in scriptedModels.all },
            effort: { [scriptedModels] in scriptedModels.effort },
            // The recordings were made in a design folder of this name.
            designName: "block")
        return AppEnvironment(session: session, links: recordsLinks ? recorder : scriptedLinks, isScripted: true, installer: ScriptedInstall.installer, access: scriptedAccess, models: scriptedModels, problem: problem, configuration: configuration)
    }
}

/// Plays the recorded block sessions: a new conversation gets the recording of one, and a
/// conversation that is picked up again gets the recording of that.
private struct RecordedAgents: AgentLauncher {
    func makeSession(_ launch: AgentLaunch) throws -> any AgentSession {
        let name = "block-\(launch.kind.rawValue)" + (launch.resumeSessionID == nil ? "" : "-resumed")
        // Slowed down enough to watch.
        return ScriptedAgent(try Fixtures.scriptedSession(name), launch: launch, pace: .milliseconds(30))
    }

    func models(of agent: AgentKind) async throws -> [AgentModel] {
        [AgentModel(id: "stand-in-large", name: "Stand-in Large"), AgentModel(id: "stand-in-small", name: "Stand-in Small")]
    }
}

/// The real agents, looked for each time one is started, so that one installed while the app is
/// open can be used at once.
private struct LocatingAgents: AgentLauncher {
    var engine: EngineConfiguration
    var access: AgentAccessSettings
    var unchecked: UncheckedPrograms

    static func configuration(_ engine: EngineConfiguration) -> LiveAgentLauncher.Configuration {
        .init(claude: try? engine.locate(.claude), codex: try? engine.locate(.codex))
    }

    func makeSession(_ launch: AgentLaunch) throws -> any AgentSession { try launcher(for: launch.kind).makeSession(launch) }
    func models(of agent: AgentKind) async throws -> [AgentModel] { try await launcher(for: agent).models(of: agent) }

    private func launcher(for agent: AgentKind) throws -> LiveAgentLauncher {
        let program: ExternalTool = agent == .claude ? .claude : .codex
        guard !unchecked.tools.contains(program) else {
            throw AgentFailure(
                message: "3-DPO has not been able to confirm who made the \(program.displayName) it installed, so it does not use it. If it is still being installed, wait until that is done. Otherwise remove it and install it again.",
                sessionEnded: true)
        }
        var configuration = Self.configuration(engine)
        let access = access
        configuration.key = { try access.keyToUse(for: $0) }
        return LiveAgentLauncher(configuration)
    }
}

/// Opens nothing. Keeps each link it is asked for, and adds it to a file if it was given one.
@MainActor
final class RecordingLinkOpener: LinkOpener {
    private(set) var asked: [URL] = []
    private let file: URL?

    init(file: URL?) { self.file = file }

    /// False if the link could not be written down.
    func open(_ link: URL) -> Bool {
        asked.append(link)
        guard let file else { return true }
        do {
            let before = (try? Data(contentsOf: file)) ?? Data()
            try (before + Data("\(link.absoluteString)\n".utf8)).write(to: file, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}

/// Opens a link with whatever app the system has for it. The only real `LinkOpener`.
@MainActor
private final class WorkspaceLinkOpener: LinkOpener {
    func open(_ link: URL) -> Bool {
        // `realLinks` makes none of these where links are recorded. This is in case that is changed.
        guard !AppEnvironment.recordsLinks else { return false }
        guard link.scheme == BambuConnectLink.scheme, let app = NSWorkspace.shared.urlForApplication(toOpen: link),
              !Self.isRunning(app) else { return NSWorkspace.shared.open(link) }
        // Bambu Connect loses a link that reaches it while it is starting: its window is not yet
        // listening, so it opens without the file. Start it, and send the link once its window is up.
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration()) { running, _ in
            let id = running?.processIdentifier
            Task { @MainActor in
                if let id { await Self.waitForWindow(of: id) }
                NSWorkspace.shared.open(link)
            }
        }
        return true
    }

    private static func isRunning(_ app: URL) -> Bool {
        guard let id = Bundle(url: app)?.bundleIdentifier else { return false }
        return NSRunningApplication.runningApplications(withBundleIdentifier: id).contains { !$0.isTerminated }
    }

    /// Until the process shows a window and has had a moment to load what is in it, or for half a
    /// minute at most. Which windows are on screen, and whose, needs no permission to ask.
    private static func waitForWindow(of process: pid_t) async {
        for _ in 0..<120 {
            if hasWindow(process) {
                try? await Task.sleep(for: .seconds(2))
                return
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    private static func hasWindow(_ process: pid_t) -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[CFString: Any]] ?? []
        return windows.contains { ($0[kCGWindowOwnerPID] as? pid_t) == process && ($0[kCGWindowLayer] as? Int) == 0 }
    }
}

/// The small pictures each iteration keeps, in light and in dark. `Session` may not import the 3D view, so the renderer
/// is passed to it from here.
enum Pictures {
    static let side = PreviewImage.maximumSide

    static let preview: @Sendable (ViewportMesh) async -> PreviewImage? = { mesh in
        await Task.detached(priority: .userInitiated) {
            func image(_ appearance: ViewportAppearance) -> CGImage? { try? ViewportImage.render(mesh, width: side, height: side, appearance: appearance) }
            return image(.light).flatMap { PreviewImage($0, dark: image(.dark)) }
        }.value
    }
}

/// The new design's code, the agent's instructions and the printer's settings. The toolkit has
/// the one copy of each and prints them on request.
enum Templates {
    struct Missing: LocalizedError {
        var errorDescription: String?
    }

    private struct Printed: Decodable {
        var part: String
        var instructions: [String: String]
        var guides: [String: String]
        var starters: [StarterDesign]
        var printer: String?
    }

    static func fromToolkit(_ configuration: EngineConfiguration) throws -> DesignTemplate {
        let python = try configuration.locate(.python)
        let process = Process()
        process.executableURL = python
        // With the worker's flags: nothing in the current folder can stand in for the toolkit.
        process.arguments = configuration.pythonFlags + ["-m", "threedpo.template", "part"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let printed = try? JSONDecoder().decode(Printed.self, from: data) else {
            throw Missing(errorDescription: "The 3-DPO Python environment did not give the app its templates. New designs cannot be started until it does.")
        }
        var instructions: [DisplayUnits: String] = [:]
        for units in DisplayUnits.allCases { instructions[units] = printed.instructions[units.rawValue] }
        return DesignTemplate(code: printed.part, printerSettings: printed.printer ?? AppEnvironment.usualPrinter, instructions: instructions, guides: printed.guides, starters: printed.starters)
    }
}

/// Where a design's saved document is, for a design that another one is printed with: among the
/// documents that are open, and those opened lately. Only its own record is read, to tell which
/// design a file is.
@MainActor
enum SavedDesigns {
    private struct Record: Decodable { var workingFolder: UUID }
    /// Which design each file was last found to be, so that the files are not read each time.
    private static var known: [URL: (saved: Date?, design: UUID?)] = [:]

    static func file(of design: UUID) -> URL? {
        let open = NSDocumentController.shared.documents.compactMap { $0 as? Document }
        if let file = open.first(where: { $0.session.record.workingFolder == design })?.fileURL { return file }
        return NSDocumentController.shared.recentDocumentURLs.first { self.design(in: $0) == design }
    }

    private static func design(in file: URL) -> UUID? {
        let saved = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        if let known = known[file], known.saved == saved { return known.design }
        let record = (try? Data(contentsOf: file.appending(path: PackageLayout.session))).flatMap { try? JSONDecoder().decode(Record.self, from: $0) }
        known[file] = (saved, record?.workingFolder)
        return record?.workingFolder
    }
}
