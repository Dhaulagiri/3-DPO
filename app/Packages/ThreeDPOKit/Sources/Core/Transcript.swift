import Foundation

/// One entry in the conversation as the window shows it and the document stores it. The
/// conversation is a log: entries are appended and never removed, so an undo adds a `note`
/// saying what was undone.
public struct TranscriptItem: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var date: Date
    public var kind: Kind
    /// The pins that went with what the user sent. `nil` for anything else, and in a document saved
    /// before there were pins.
    public var pinned: PinnedRequest?
    /// On the last entry of a turn, the seconds the agent worked on that turn.
    public var worked: TimeInterval?

    public init(id: UUID = UUID(), date: Date = .now, _ kind: Kind, pinned: PinnedRequest? = nil, worked: TimeInterval? = nil) {
        self.id = id
        self.date = date
        self.kind = kind
        self.pinned = pinned
        self.worked = worked
    }

    public enum Kind: Codable, Equatable, Sendable {
        /// What the user sent. `selection` is the label of the face that was selected, and
        /// `attachments` are file names, never full paths.
        case user(text: String, selection: String?, attachments: [String])
        /// The agent's words. While a turn streams, text is appended to the last such item.
        case assistant(text: String)
        case activity(ToolActivity)
        case permission(PermissionCard)
        /// Something the app did or the user did outside the conversation: "You changed WIDTH
        /// 20 → 24.", "Undid Agent Change.", "Stopped."
        case note(String)
        case error(String)
        /// The marker for an iteration, placed where it was made.
        case iteration(UUID)
    }
}

/// A tool call, worded for a person.
public struct ToolActivity: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case running, ok, failed }

    /// The agent's id for the call, which pairs `.toolStarted` with `.toolFinished`.
    public var toolID: String
    /// The agent's name for the tool, kept so the wording can change later.
    public var tool: String
    /// "Building the part", shown while it runs.
    public var running: String
    /// "Built the part", shown once it has finished.
    public var done: String
    public var state: State
    /// Why it failed, in one line: "3-DPO refused this command and did not run it: …". `nil` where
    /// nobody said, or where the user stopped it.
    public var reason: String?

    public init(toolID: String, tool: String, running: String, done: String, state: State = .running, reason: String? = nil) {
        self.toolID = toolID
        self.tool = tool
        self.running = running
        self.done = done
        self.state = state
        self.reason = reason
    }
}

/// A permission request as a card in the conversation.
public struct PermissionCard: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case pending, allowed, denied, withdrawn }

    public var id: String
    public var tool: String
    /// What would really run: the command, or the file.
    public var summary: String
    public var state: State
    /// The same in plain words, such as "Run a short Python script". Cards saved before there was
    /// one show `summary` alone.
    public var headline: String?
    /// The agent's own account of why. It is the agent's word, so the card shows `summary` too.
    public var reason: String?
    /// What the user should know before they allow it, if anything.
    public var note: String?

    public init(id: String, tool: String, summary: String, state: State = .pending, headline: String? = nil, reason: String? = nil, note: String? = nil) {
        self.id = id
        self.tool = tool
        self.summary = summary
        self.state = state
        self.headline = headline
        self.reason = reason
        self.note = note
    }

    /// What the card asks, in the plainest words there are.
    public var question: String { headline ?? summary }
}
