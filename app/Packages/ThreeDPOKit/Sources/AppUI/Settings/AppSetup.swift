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
    /// The presets in Bambu Studio, once they have been asked for and read.
    public var catalogue: PrinterCatalogue?
    /// Reads them, unless that has been done. The app target sets it.
    @ObservationIgnored public var readCatalogue: () -> Void = {}
    /// Looks for the programs again. The app target sets it.
    @ObservationIgnored public var lookAgain: () -> Void = {}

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
    }

    /// The filaments a printer can be sliced for. None until the presets have been read.
    func filaments(for printer: PrinterSettings) -> [String] { catalogue?.presets[printer.machine]?.filaments ?? [] }

    func isMissing(_ tool: ExternalTool) -> Bool { report.missing.contains(tool) }

    /// Everything missing, with what stops the app from building first.
    var missing: [ExternalTool] { report.missing.filter(\.isNeededToBuild) + report.missing.filter { !$0.isNeededToBuild } }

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
        return "\(names) \(needed.count == 1 ? "was" : "were") not found on this Mac. 3-DPO needs \(needed.count == 1 ? "it" : "them") to build a part. Open Settings and choose Tools to see how to get \(needed.count == 1 ? "it" : "them")."
    }

    // MARK: first run

    /// Whether to open the window that says what is missing. What stops building is said at every
    /// launch; anything else once, because a person may well want only one agent.
    ///
    /// - Parameter told: The programs the user has been told about before.
    public func needsSaying(told: Set<ExternalTool>) -> Bool {
        whyNothingBuilds != nil || !Set(report.missing).subtracting(told).isEmpty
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
        case .claude: "Designs parts from what you describe. You need only one of Claude Code and Codex."
        case .codex: "Designs parts from what you describe. You need only one of Codex and Claude Code."
        }
    }

    /// `AppSetup` has another answer for the Python of a released app.
    var howToGet: String {
        switch self {
        case .bambuStudio: "Download it from Bambu Lab and put it in the Applications folder."
        case .python: "Install uv, then in Terminal go to the 3-DPO folder and run “uv sync”."
        case .bambuConnect: "Download it from Bambu Lab, put it in the Applications folder and sign in."
        case .claude: "Install it from Anthropic, then run “claude” in Terminal once to sign in."
        case .codex: "Install it from OpenAI, then run “codex login” in Terminal to sign in."
        }
    }

    var pageTitle: String {
        switch self {
        case .python: "Get uv"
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
