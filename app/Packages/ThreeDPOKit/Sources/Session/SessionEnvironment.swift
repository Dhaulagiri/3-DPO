import Core
import DesignDocument
import EngineBridge
import Foundation

/// What a session needs from outside itself. The app passes the real agents, engine and 3D
/// renderer; tests pass a scripted agent and the fake engine, so nothing here starts a process.
public struct SessionEnvironment: Sendable {
    public var agents: any AgentLauncher
    /// Makes the engine for a design. The working folder exists by the time this is called.
    public var makeEngine: @Sendable (DesignLocation) -> any Engine
    /// Opens the channel a live agent reaches the app's tools through. `nil` where the agent is
    /// scripted and calls the tools in process.
    public var makeToolServer: (@Sendable (any AgentToolHandler) throws -> ToolServer)?
    public var template: DesignTemplate
    /// The folder each design's working folder is made in. It is outside every document.
    public var workingFolders: URL
    /// Draws the small picture an iteration keeps. Session may not import the 3D view, so the
    /// app passes the renderer in. `nil` leaves iterations without pictures.
    public var picture: (@Sendable (ViewportMesh) async -> PreviewImage?)?
    /// The units the user reads sizes in, asked for at the start and whenever the setting changes.
    public var units: @Sendable () -> DisplayUnits
    /// The model each agent starts a new design with, where the user has chosen one.
    public var models: @Sendable () -> [AgentKind: String]
    /// How hard Claude is to work, asked for before each request.
    public var effort: @Sendable () -> AgentEffort?
    /// How long after the last parameter change the change becomes an iteration.
    public var tweakPause: Duration
    /// How long an agent has to end its turn once the user has pressed Stop. After that the app
    /// closes the agent and ends the turn itself.
    public var stopWait = Duration.seconds(10)
    /// The design's folder name under `designs/` in a new design's working folder.
    public var designName: String
    /// The filaments in the user's printer, asked for before each prompt. `nil` where there is no
    /// Bambu account.
    public var filaments: @MainActor @Sendable () -> LoadedFilaments?
    /// The user's notes on earlier prints from a printer, asked for before each prompt.
    public var printNotes: @MainActor @Sendable (PrinterSettings) -> [PrintNote]
    /// The time of day, which turns are timed by.
    public var now: @Sendable () -> Date
    /// Where the saved document of a design is now, by the design's own id, if the app knows of one.
    /// Asked for to tell whether a design that was added to another's print has changed since.
    public var findDesign: @MainActor @Sendable (UUID) -> URL?

    public init(
        agents: any AgentLauncher,
        makeEngine: @escaping @Sendable (DesignLocation) -> any Engine,
        makeToolServer: (@Sendable (any AgentToolHandler) throws -> ToolServer)? = nil,
        template: DesignTemplate,
        workingFolders: URL,
        picture: (@Sendable (ViewportMesh) async -> PreviewImage?)? = nil,
        units: @escaping @Sendable () -> DisplayUnits = { DisplayUnits.saved() },
        models: @escaping @Sendable () -> [AgentKind: String] = { [:] },
        effort: @escaping @Sendable () -> AgentEffort? = { nil },
        tweakPause: Duration = .milliseconds(900),
        designName: String = "part",
        filaments: @escaping @MainActor @Sendable () -> LoadedFilaments? = { nil },
        printNotes: @escaping @MainActor @Sendable (PrinterSettings) -> [PrintNote] = { _ in [] },
        now: @escaping @Sendable () -> Date = { .now },
        findDesign: @escaping @MainActor @Sendable (UUID) -> URL? = { _ in nil }
    ) {
        self.findDesign = findDesign
        self.agents = agents
        self.makeEngine = makeEngine
        self.makeToolServer = makeToolServer
        self.template = template
        self.workingFolders = workingFolders
        self.picture = picture
        self.units = units
        self.models = models
        self.effort = effort
        self.tweakPause = tweakPause
        self.designName = designName
        self.filaments = filaments
        self.printNotes = printNotes
        self.now = now
    }
}

/// What a new design starts from, and what its working folder is furnished with. In the app
/// these come from the toolkit (`python -I -m threedpo.template`), so there is one copy of each.
public struct DesignTemplate: Sendable, Equatable {
    /// The `part.py` a new design starts as, before the agent's first turn.
    public var code: String
    /// The `printer.toml` a new design is sliced for.
    public var printerSettings: String
    /// The agent's instructions for the working folder, for each unit system the user may read.
    public var instructions: [DisplayUnits: String]
    /// Guides beside the instructions, by file name, such as the one to designing in several
    /// colours. An agent reads one when the instructions say it needs it.
    public var guides: [String: String]
    /// The ready-made designs a new window offers.
    public var starters: [StarterDesign]

    public init(
        code: String, printerSettings: String, instructions: [DisplayUnits: String], guides: [String: String] = [:], starters: [StarterDesign] = []
    ) {
        self.code = code
        self.printerSettings = printerSettings
        self.instructions = instructions
        self.guides = guides
        self.starters = starters
    }
}
