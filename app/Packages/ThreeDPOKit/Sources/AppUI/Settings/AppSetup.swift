import Core
import Foundation
import Observation

/// What the app has to work with on this Mac: which programs were found, and what opens links in
/// other apps. The app target fills in the one that every window reads; a test makes its own.
@MainActor @Observable
public final class AppSetup {
    public static let shared = AppSetup()

    public var report: EnvironmentReport
    public var signIn: [AgentKind: AgentSignIn]
    /// Something wrong that is not a missing program, such as a toolkit that does not answer.
    public var problem: String?
    /// False in a launch with stand-ins, where parts are built without any of the programs.
    public var usesTools: Bool
    /// True when `links` opens nothing and only notes what it was asked for. Whatever the user
    /// asks for is then said to have been recorded, never to have been sent.
    public var linksAreRecorded: Bool
    /// Whether the app runs from a checkout, whose Python is made by hand. A released app has its
    /// own inside it, so that without it the copy is damaged. As in `EngineConfiguration`.
    @ObservationIgnored var isDevelopmentBuild = AppSetup.wasBuiltForDevelopment
    #if DEBUG
    private static let wasBuiltForDevelopment = true
    #else
    private static let wasBuiltForDevelopment = false
    #endif
    @ObservationIgnored public var links: (any LinkOpener)?
    /// Installing what is missing. The app target gives it what does the installing.
    @ObservationIgnored public var installs = Installs() { didSet { connectInstalls() } }
    /// Whose account each agent works under. The app target gives it the Keychain; until then, no
    /// key can be given.
    @ObservationIgnored public var access: AgentAccessModel?
    /// The models each agent offers, and the ones chosen for new designs. The app target gives it
    /// the agents to ask; until then there is only each agent's default.
    public var models: AgentModels?
    /// The user's Bambu account, and the filaments in their printer. The app target gives it the
    /// account; without one the windows offer Bambu's standard colours.
    public var bambu: BambuAccountModel?
    /// The user's notes on their prints. The app target gives it the ones on disk; until then they are
    /// kept in memory.
    public var printNotes = PrintNotes()
    /// The presets in Bambu Studio, once they have been asked for and read.
    public var catalogue: PrinterCatalogue?
    /// Reads them, unless that has been done. The app target sets it.
    @ObservationIgnored public var readCatalogue: () -> Void = {}
    /// Looks for the programs again. The app target sets it.
    @ObservationIgnored public var lookAgain: () -> Void = {}
    /// Only sees which programs are there now, and changes nothing. The app target sets it.
    @ObservationIgnored public var glance: () -> EnvironmentReport? = { nil }

    public init(
        report: EnvironmentReport = EnvironmentReport(), signIn: [AgentKind: AgentSignIn] = [:], problem: String? = nil,
        usesTools: Bool = true, links: (any LinkOpener)? = nil, linksAreRecorded: Bool = false
    ) {
        self.report = report
        self.signIn = signIn
        self.problem = problem
        self.usesTools = usesTools
        self.links = links
        self.linksAreRecorded = linksAreRecorded
        connectInstalls()
    }

    /// What was installed is found the way everything is, without starting the app again.
    private func connectInstalls() {
        installs.isFound = { [weak self] tool in
            self?.lookAgain()
            return self?.isMissing(tool) == false
        }
    }

    /// The person is back from another app, where they may have installed what was missing. Looking
    /// again takes a while, so it is done only when something has appeared. A program the app is
    /// installing has its own check to pass first.
    public func noticeWhatAppeared() {
        guard !report.missing.isEmpty, !installs.isWorking, let now = glance(), !Set(report.missing).isSubset(of: now.missing) else { return }
        lookAgain()
    }

    /// The filaments a printer can be sliced for. None until the presets have been read.
    func filaments(for printer: PrinterSettings) -> [String] { catalogue?.presets[printer.machine]?.filaments ?? [] }

    func isMissing(_ tool: ExternalTool) -> Bool { report.missing.contains(tool) }

    /// Everything missing, with what stops the app from building first.
    var missing: [ExternalTool] { report.missing.filter(\.isNeededToBuild) + report.missing.filter { !$0.isNeededToBuild } }

    /// What there is to set up: everything missing, except the second agent. One is enough, and
    /// which one is the person's choice.
    var toSetUp: [ExternalTool] {
        let agents = AgentKind.allCases.map(\.tool)
        let hasAgent = agents.contains { !isMissing($0) }
        return missing.filter { !hasAgent || !agents.contains($0) }
    }

    /// What the setup window lists: what there is to set up, and anything being installed from it
    /// or installed since the app was opened.
    var listedInSetup: [ExternalTool] {
        let needed = toSetUp
        let order: [ExternalTool] = [.bambuStudio, .python, .bambuConnect, .claude, .codex]
        return order.filter { needed.contains($0) || installs.state($0) != .idle }
    }

    /// Part of the app itself is not there. Nothing on this Mac can be installed to mend that.
    var appIsDamaged: Bool { !isDevelopmentBuild && isMissing(.python) }

    func name(_ tool: ExternalTool) -> String { tool == .python && !isDevelopmentBuild ? "3-DPO’s own Python" : tool.name }

    func howToGet(_ tool: ExternalTool) -> String {
        tool == .python && !isDevelopmentBuild
            ? "It is part of 3-DPO, so this copy of the app is damaged. Download 3-DPO again and put it in Applications in place of this one."
            : tool.howToGet
    }

    func pageTitle(_ tool: ExternalTool) -> String { tool == .python && !isDevelopmentBuild ? "Download 3-DPO" : tool.pageTitle }

    // MARK: building

    /// Why no part can be built, for the place where the part would be. `nil` when one can.
    var whyNothingBuilds: String? {
        guard usesTools else { return nil }
        let needed = missing.filter(\.isNeededToBuild)
        if needed.isEmpty { return problem }
        if appIsDamaged { return "This copy of 3-DPO is damaged: a piece of it is missing. Download 3-DPO again and put it in Applications in place of this one." }
        let names = needed.map(\.name).formatted(.list(type: .and))
        return "\(names) \(needed.count == 1 ? "was" : "were") not found on this Mac. 3-DPO needs \(needed.count == 1 ? "it" : "them") to build a part. Open Settings and choose Tools to install \(needed.count == 1 ? "it" : "them")."
    }

    // MARK: first run

    /// Whether to open the window that says what is missing. What stops building is said at every
    /// launch; anything else once, because a person may well want to do without it.
    ///
    /// - Parameter told: The programs the user has been told about before.
    public func needsSaying(told: Set<ExternalTool>) -> Bool {
        whyNothingBuilds != nil || !Set(toSetUp).subtracting(told).isEmpty
    }

    // MARK: links

    enum Outcome: Equatable {
        case opened
        /// Noted down by a stand-in, and not opened.
        case recorded
        case notOpened
        /// Asked for in a test launch, and the record could not be written.
        case notRecorded
        case fileIsGone
    }

    /// Bambu Connect is there to be opened, or the links are only being recorded.
    var canHandOff: Bool { linksAreRecorded || !isMissing(.bambuConnect) }

    /// Opens Bambu Connect with a print file. Called when the user presses the button and at no
    /// other time. Whether it prints is decided there: nothing here reaches a printer.
    @discardableResult
    func handOff(_ print: PrintFile) -> Outcome {
        guard FileManager.default.fileExists(atPath: print.file.path(percentEncoded: false)) else { return .fileIsGone }
        guard let link = BambuConnectLink.importing(print.file, named: print.name), let links, links.open(link) else {
            return linksAreRecorded ? .notRecorded : .notOpened
        }
        return linksAreRecorded ? .recorded : .opened
    }

    /// Opens a web page that says how to get a program.
    func openPage(of tool: ExternalTool) {
        _ = links?.open(tool == .python && !isDevelopmentBuild ? Self.ownPage : tool.page)
    }

    private static let ownPage = URL(string: "https://3dpo.brianrunnells.com")!
}

/// What each program is for and how to get it, in the user's terms.
extension ExternalTool {
    var name: String { self == .python ? "3-DPO’s Python environment" : displayName }

    var isNeededToBuild: Bool { self == .bambuStudio || self == .python }

    var purpose: String {
        switch self {
        case .bambuStudio: "Works out how to print a part, and how long it takes. It runs in the background and its window never opens."
        case .python: "Turns a design into a solid part and checks it."
        case .bambuConnect: "Sends a finished print file to your printer. You can design without it."
        case .claude: "Designs parts from what you describe, under your own account with Anthropic."
        case .codex: "Designs parts from what you describe, under your own account with OpenAI."
        }
    }

    /// `AppSetup` has another answer for the Python of a released app.
    var howToGet: String {
        switch self {
        case .bambuStudio: "To do it yourself, download it from Bambu Lab and put it in the Applications folder."
        case .python: "Install uv, then in Terminal go to the 3-DPO folder and run “uv sync”."
        case .bambuConnect: "The button opens Bambu Lab’s own page in your browser. Download Bambu Connect there, put it in the Applications folder and open it once to sign in. 3-DPO finds it when you come back."
        case .claude: "To do it yourself, follow Anthropic’s page, then run “claude” in Terminal once to sign in."
        case .codex: "To do it yourself, follow OpenAI’s page. How to sign in is then shown in Settings, under Agents."
        }
    }

    var pageTitle: String {
        switch self {
        case .python: "Get uv"
        case .bambuConnect: "Open Bambu Lab’s Page"
        default: "Get \(name)"
        }
    }

    var page: URL {
        let address = switch self {
        case .bambuStudio: "https://bambulab.com/en/download/studio"
        case .python: "https://docs.astral.sh/uv/"
        case .bambuConnect: "https://wiki.bambulab.com/en/software/bambu-connect"
        case .claude: "https://code.claude.com/docs/en/setup"
        case .codex: "https://developers.openai.com/codex/cli"
        }
        return URL(string: address)!
    }
}
