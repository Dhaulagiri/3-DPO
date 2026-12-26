import Core
import Foundation

/// What a design needs, beyond its history and conversation, to carry on where it left off:
/// which agent it was talking to and under which session id, and where it was being worked on.
/// The document saves it beside the package's own files as `Session.json`.
public struct SessionRecord: Codable, Equatable, Sendable {
    /// Names the working folder. An agent picks a conversation up only from the folder it
    /// started in, so a reopened document has to come back to the same path.
    public var workingFolder: UUID
    /// The design's folder name under `designs/` in the working folder.
    public var designName: String
    public var agent: AgentKind
    /// The session to resume for each agent, from its `.sessionStarted` event.
    public var agentSessions: [AgentKind: String]
    /// The model chosen for this design, for each agent that is not to use its default.
    public var models: [AgentKind: String]
    /// The model each of those sessions was last asked to use. None for the agent's default.
    public var sessionModels: [AgentKind: String]
    /// The user has changed parameters since an agent last wrote the code.
    public var tweaked: Bool
    /// What happened in the app since the agent's last turn, to tell it with the next prompt.
    public var notesForAgent: [String]
    /// A plan was asked for and is waiting for the user to say go ahead.
    public var planIsWaiting: Bool
    /// Whose print settings the user chose for an imported project. `nil` if they have not.
    public var projectSettings: ProjectSettings?
    /// What the user chose for each filament slot of an imported project, by slot, for when it is
    /// printed with its designer's settings.
    public var projectSlots: [Int: BodyChoice]
    /// How many of the design are printed at once.
    public var copies: Int
    /// The user chose the print quality, so the agent leaves it. The quality itself is in `printer.toml`.
    public var qualityIsTheUsers: Bool
    /// How the window was arranged. The window's own type lives in AppUI, which this module
    /// may not import, so it is kept as the JSON the app target made of it.
    public var window: JSONValue?

    public init(
        workingFolder: UUID = UUID(), designName: String, agent: AgentKind = .claude,
        agentSessions: [AgentKind: String] = [:],
        models: [AgentKind: String] = [:], sessionModels: [AgentKind: String] = [:], tweaked: Bool = false, notesForAgent: [String] = [],
        planIsWaiting: Bool = false, projectSettings: ProjectSettings? = nil, projectSlots: [Int: BodyChoice] = [:],
        copies: Int = 1, qualityIsTheUsers: Bool = false, window: JSONValue? = nil
    ) {
        self.workingFolder = workingFolder
        self.designName = designName
        self.agent = agent
        self.agentSessions = agentSessions
        self.models = models
        self.sessionModels = sessionModels
        self.tweaked = tweaked
        self.notesForAgent = notesForAgent
        self.planIsWaiting = planIsWaiting
        self.projectSettings = projectSettings
        self.projectSlots = projectSlots
        self.copies = copies
        self.qualityIsTheUsers = qualityIsTheUsers
        self.window = window
    }

    private enum CodingKeys: String, CodingKey {
        case workingFolder, designName, agent, agentSessions, models, sessionModels, tweaked, notesForAgent, planIsWaiting, projectSettings, projectSlots, copies, qualityIsTheUsers, window
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        workingFolder = try container.decode(UUID.self, forKey: .workingFolder)
        designName = try container.decode(String.self, forKey: .designName)
        agent = try container.decodeIfPresent(AgentKind.self, forKey: .agent) ?? .claude
        // Keyed by the agent's name, so that the file reads as an object and not as a list.
        func byAgent(_ key: CodingKeys) throws -> [AgentKind: String] {
            let named = try container.decodeIfPresent([String: String].self, forKey: key) ?? [:]
            return Dictionary(uniqueKeysWithValues: named.compactMap { name, value in AgentKind(rawValue: name).map { ($0, value) } })
        }
        agentSessions = try byAgent(.agentSessions)
        // Not in documents from before a model could be chosen.
        models = try byAgent(.models)
        sessionModels = try byAgent(.sessionModels)
        tweaked = try container.decodeIfPresent(Bool.self, forKey: .tweaked) ?? false
        notesForAgent = try container.decodeIfPresent([String].self, forKey: .notesForAgent) ?? []
        planIsWaiting = try container.decodeIfPresent(Bool.self, forKey: .planIsWaiting) ?? false
        projectSettings = try container.decodeIfPresent(ProjectSettings.self, forKey: .projectSettings)
        // Not in documents from before the slots could be changed. Choices that cannot be read are
        // lost, and not the rest of the record with them.
        projectSlots = (try? container.decodeIfPresent([Int: BodyChoice].self, forKey: .projectSlots)) ?? [:]
        // Not in documents from before there could be more than one.
        copies = min(max(try container.decodeIfPresent(Int.self, forKey: .copies) ?? 1, 1), CopyPlacement.most)
        qualityIsTheUsers = try container.decodeIfPresent(Bool.self, forKey: .qualityIsTheUsers) ?? false
        window = try container.decodeIfPresent(JSONValue.self, forKey: .window)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(workingFolder, forKey: .workingFolder)
        try container.encode(designName, forKey: .designName)
        try container.encode(agent, forKey: .agent)
        func encode(_ byAgent: [AgentKind: String], _ key: CodingKeys) throws {
            try container.encode(Dictionary(uniqueKeysWithValues: byAgent.map { ($0.key.rawValue, $0.value) }), forKey: key)
        }
        try encode(agentSessions, .agentSessions)
        try encode(models, .models)
        try encode(sessionModels, .sessionModels)
        try container.encode(tweaked, forKey: .tweaked)
        try container.encode(notesForAgent, forKey: .notesForAgent)
        try container.encode(planIsWaiting, forKey: .planIsWaiting)
        try container.encodeIfPresent(projectSettings, forKey: .projectSettings)
        if !projectSlots.isEmpty { try container.encode(projectSlots, forKey: .projectSlots) }
        if copies != 1 { try container.encode(copies, forKey: .copies) }
        if qualityIsTheUsers { try container.encode(true, forKey: .qualityIsTheUsers) }
        try container.encodeIfPresent(window, forKey: .window)
    }
}
