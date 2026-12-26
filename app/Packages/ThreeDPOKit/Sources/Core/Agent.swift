import Foundation

// The one seam between the app and an agent. AgentKit's adapters turn Claude's and Codex's wire
// formats into these events; TestSupport's ScriptedAgent plays recorded ones back.

/// A conversation with one agent in one working folder.
public protocol AgentSession: AnyObject, Sendable {
    /// Everything the agent does, in order. One consumer; the stream ends when the session closes.
    var events: AsyncStream<AgentEvent> { get }
    /// Launches the agent, or reattaches to the session named in `AgentLaunch.resumeSessionID`.
    func start() async throws
    /// Begins a turn. The turn's end arrives as `.turnFinished`.
    func send(_ prompt: String) async throws
    /// Answers a `.permission` event. Refusing lets the agent carry on without the tool.
    func answer(_ permissionID: String, with answer: PermissionAnswer) async
    /// Stops the running turn. The session stays usable.
    func cancel() async
    /// Ends the session and its child process.
    func close() async
}

public enum AgentEvent: Sendable, Equatable {
    /// `id` is what a later launch passes as `resumeSessionID`.
    case sessionStarted(id: String, model: String)
    case textDelta(String)
    /// A whole message, from an agent or a moment that does not stream.
    case message(String)
    case thinking(String)
    case toolStarted(id: String, name: String, input: JSONValue)
    case toolFinished(id: String, ok: Bool, detail: String)
    case permission(PermissionRequest)
    /// The agent stopped waiting for an answer, for instance because the turn was cancelled.
    case permissionWithdrawn(id: String)
    case turnFinished(TurnResult)
    /// The agent's maker had another model than the one asked for answer the request.
    case modelSwitched(from: String, to: String)
    case error(AgentFailure)
}

/// The agent wants to do something that needs the user's say.
public struct PermissionRequest: Codable, Equatable, Sendable {
    public var id: String
    /// The agent's own name for the tool, such as `Bash`.
    public var tool: String
    /// One line saying what it would do, such as the command.
    public var summary: String
    public var input: JSONValue?

    public init(id: String, tool: String, summary: String, input: JSONValue? = nil) {
        self.id = id
        self.tool = tool
        self.summary = summary
        self.input = input
    }
}

public enum PermissionAnswer: String, Codable, Sendable {
    case allow, deny
}

public enum TurnStatus: String, Codable, Sendable {
    case completed, cancelled, failed
}

public struct TurnResult: Codable, Equatable, Sendable {
    public var status: TurnStatus
    public var inputTokens: Int?
    public var outputTokens: Int?
    /// What this turn cost at list price, where the agent reports it. Codex does not.
    public var costUSD: Double?

    public init(status: TurnStatus, inputTokens: Int? = nil, outputTokens: Int? = nil, costUSD: Double? = nil) {
        self.status = status
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.costUSD = costUSD
    }
}

public struct AgentFailure: Codable, Equatable, Sendable, Error {
    public var message: String
    /// True when the agent's process is gone and a new session is needed.
    public var sessionEnded: Bool
    /// The model that was asked for, when that is what the agent did not take.
    public var rejectedModel: String?

    public init(message: String, sessionEnded: Bool = false, rejectedModel: String? = nil) {
        self.message = message
        self.sessionEnded = sessionEnded
        self.rejectedModel = rejectedModel
    }
}

// MARK: starting a session

/// What an adapter needs to start or resume an agent for one design.
public struct AgentLaunch: Sendable {
    public var kind: AgentKind
    /// The folder the agent works in. It is outside the document package: nothing writes into an
    /// open package except the document.
    public var workingFolder: URL
    /// The id from an earlier `.sessionStarted`, to pick a conversation up after a restart.
    public var resumeSessionID: String?
    /// A model name to ask for, or `nil` for the agent's default.
    public var model: String?
    /// The conversation being picked up was on a chosen model and is to go on with the default.
    /// An agent keeps a conversation's own model unless it is told otherwise.
    public var returnsToDefaultModel: Bool
    /// How hard to work, or `nil` for the agent's default. Only Claude takes it.
    public var effort: AgentEffort?
    /// How a live agent reaches the app's tools: the helper it launches as its tool server.
    public var toolRelay: ToolRelayCommand?
    /// Told the process id of a live agent the moment it has started, before it can call a tool.
    /// The tool server answers that process and what it starts, and nothing else.
    public var agentStarted: (@Sendable (Int32) -> Void)?
    /// The same tools in process, for the scripted agent, which has no child process.
    public var tools: (any AgentToolHandler)?

    public init(
        kind: AgentKind, workingFolder: URL, resumeSessionID: String? = nil, model: String? = nil,
        returnsToDefaultModel: Bool = false, effort: AgentEffort? = nil, toolRelay: ToolRelayCommand? = nil,
        agentStarted: (@Sendable (Int32) -> Void)? = nil, tools: (any AgentToolHandler)? = nil
    ) {
        self.kind = kind
        self.workingFolder = workingFolder
        self.resumeSessionID = resumeSessionID
        self.model = model
        self.returnsToDefaultModel = returnsToDefaultModel
        self.effort = effort
        self.toolRelay = toolRelay
        self.agentStarted = agentStarted
        self.tools = tools
    }
}

/// Makes agent sessions. The app passes the real one; tests pass one that plays a script.
public protocol AgentLauncher: Sendable {
    func makeSession(_ launch: AgentLaunch) throws -> any AgentSession
    /// The models the agent offers, asked of its program. No request is sent to a model.
    func models(of agent: AgentKind) async throws -> [AgentModel]
}

extension AgentLauncher {
    /// For stand-ins that have none to offer.
    public func models(of agent: AgentKind) async throws -> [AgentModel] { [] }
}

// MARK: events as JSON

/// Events are written one object per line with a `type` member, so a scripted session can be
/// read and scrubbed by hand:
///
///     {"type":"textDelta","text":"Here is the tray."}
///     {"type":"toolStarted","id":"t1","name":"mcp__3dpo__3dpo_build","input":{}}
///     {"type":"permission","id":"p1","tool":"Bash","summary":"ls designs"}
///     {"type":"turnFinished","status":"completed"}
extension AgentEvent: Codable {
    private enum Key: String, CodingKey {
        case type, id, model, text, name, input, ok, detail, from, to
    }

    private enum Name: String, Codable {
        case sessionStarted, textDelta, message, thinking, toolStarted, toolFinished
        case permission, permissionWithdrawn, turnFinished, modelSwitched, error
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        switch try container.decode(Name.self, forKey: .type) {
        case .sessionStarted:
            self = .sessionStarted(id: try container.decode(String.self, forKey: .id),
                                   model: try container.decodeIfPresent(String.self, forKey: .model) ?? "")
        case .textDelta: self = .textDelta(try container.decode(String.self, forKey: .text))
        case .message: self = .message(try container.decode(String.self, forKey: .text))
        case .thinking: self = .thinking(try container.decodeIfPresent(String.self, forKey: .text) ?? "")
        case .toolStarted:
            self = .toolStarted(id: try container.decode(String.self, forKey: .id),
                                name: try container.decode(String.self, forKey: .name),
                                input: try container.decodeIfPresent(JSONValue.self, forKey: .input) ?? .object([:]))
        case .toolFinished:
            self = .toolFinished(id: try container.decode(String.self, forKey: .id),
                                 ok: try container.decodeIfPresent(Bool.self, forKey: .ok) ?? true,
                                 detail: try container.decodeIfPresent(String.self, forKey: .detail) ?? "")
        case .permission: self = .permission(try PermissionRequest(from: decoder))
        case .permissionWithdrawn: self = .permissionWithdrawn(id: try container.decode(String.self, forKey: .id))
        case .turnFinished: self = .turnFinished(try TurnResult(from: decoder))
        case .modelSwitched:
            self = .modelSwitched(from: try container.decode(String.self, forKey: .from), to: try container.decode(String.self, forKey: .to))
        case .error: self = .error(try AgentFailure(from: decoder))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        switch self {
        case .sessionStarted(let id, let model):
            try container.encode(Name.sessionStarted, forKey: .type)
            try container.encode(id, forKey: .id)
            try container.encode(model, forKey: .model)
        case .textDelta(let text):
            try container.encode(Name.textDelta, forKey: .type)
            try container.encode(text, forKey: .text)
        case .message(let text):
            try container.encode(Name.message, forKey: .type)
            try container.encode(text, forKey: .text)
        case .thinking(let text):
            try container.encode(Name.thinking, forKey: .type)
            try container.encode(text, forKey: .text)
        case .toolStarted(let id, let name, let input):
            try container.encode(Name.toolStarted, forKey: .type)
            try container.encode(id, forKey: .id)
            try container.encode(name, forKey: .name)
            try container.encode(input, forKey: .input)
        case .toolFinished(let id, let ok, let detail):
            try container.encode(Name.toolFinished, forKey: .type)
            try container.encode(id, forKey: .id)
            try container.encode(ok, forKey: .ok)
            try container.encode(detail, forKey: .detail)
        case .permission(let request):
            try container.encode(Name.permission, forKey: .type)
            try request.encode(to: encoder)
        case .permissionWithdrawn(let id):
            try container.encode(Name.permissionWithdrawn, forKey: .type)
            try container.encode(id, forKey: .id)
        case .turnFinished(let result):
            try container.encode(Name.turnFinished, forKey: .type)
            try result.encode(to: encoder)
        case .modelSwitched(let from, let to):
            try container.encode(Name.modelSwitched, forKey: .type)
            try container.encode(from, forKey: .from)
            try container.encode(to, forKey: .to)
        case .error(let failure):
            try container.encode(Name.error, forKey: .type)
            try failure.encode(to: encoder)
        }
    }
}
