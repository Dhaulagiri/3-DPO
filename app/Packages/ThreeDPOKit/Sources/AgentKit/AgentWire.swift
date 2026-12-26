import Core
import Foundation

/// One agent's wire format, turned into `AgentEvent`s and back.
///
/// A wire holds no process and does no waiting: it is told what happened (a line arrived, the user
/// sent a prompt) and says what follows from it. That is what lets the recorded streams under
/// `Fixtures/raw` be played through it line by line in a test.
protocol AgentWire: Sendable {
    /// The agent's name in a message to the user.
    var agentName: String { get }
    var turnIsRunning: Bool { get }

    /// The process has just started.
    mutating func open() -> WireStep
    /// The agent wrote a line.
    mutating func receive(_ line: Data) -> WireStep
    mutating func prompt(_ text: String) -> WireStep
    mutating func answer(_ permissionID: String, with answer: PermissionAnswer) -> WireStep
    mutating func cancel() -> WireStep
    /// The process ended without being asked to.
    mutating func processEnded(_ message: String) -> WireStep
}

/// What follows from one thing a wire was told.
struct WireStep: Sendable {
    enum Start: Sendable, Equatable {
        case ready
        case failed(AgentFailure)
    }

    var events: [AgentEvent] = []
    /// Messages for the agent, each to be written as one line, in order.
    var messages: [JSONValue] = []
    /// Set once: the agent is ready for a prompt, or never will be.
    var start: Start?
}

/// The longest `toolFinished` detail. A tool can print a whole file.
let longestToolDetail = 2000

/// The working folder as an agent writes it, so that paths inside it can be shown from `./`.
struct FolderPaths: Sendable {
    /// With and without its symbolic links followed, longest first.
    let paths: [String]

    init(_ folder: URL) {
        var paths: Set<String> = [folder.standardizedFileURL.path(percentEncoded: false)]
        if let real = realpath(folder.path, nil) {
            paths.insert(String(cString: real))
            free(real)
        }
        self.paths = paths.map { $0.count > 1 && $0.hasSuffix("/") ? String($0.dropLast()) : $0 }.sorted { $0.count > $1.count }
    }

    /// Whether `path` is the folder or inside it. A relative path is taken as inside, since an
    /// agent's tools resolve it from the folder; one that climbs out with `..` is not.
    func contains(_ path: String) -> Bool {
        guard path.hasPrefix("/") || path.hasPrefix("~") else { return !path.split(separator: "/").contains("..") }
        let full = URL(filePath: (path as NSString).expandingTildeInPath).standardizedFileURL.path(percentEncoded: false)
        return paths.contains { full == $0 || full.hasPrefix($0 + "/") }
    }

    /// `text` with the working folder written as `.`, wherever it is a whole path or the start of one.
    func shortened(_ text: String) -> String {
        var text = text
        for path in paths where text.contains(path) {
            var out = ""
            var rest = text[...]
            while let found = rest.range(of: path) {
                out += rest[..<found.lowerBound]
                let next = found.upperBound == rest.endIndex ? nil : rest[found.upperBound]
                // `/work` must not match inside `/workshop`
                let partOfAName = next.map { $0.isLetter || $0.isNumber || "-_.".contains($0) } ?? false
                out += partOfAName ? path : "."
                rest = rest[found.upperBound...]
            }
            text = out + rest
        }
        return text
    }

    func shortened(_ value: JSONValue) -> JSONValue {
        switch value {
        case .string(let text): .string(shortened(text))
        case .array(let items): .array(items.map(shortened))
        case .object(let members): .object(members.mapValues(shortened))
        default: value
        }
    }
}

extension JSONValue {
    /// A request id as text: `2` for the number 2.
    var idText: String? {
        switch self {
        case .string(let text): text
        case .number: intValue.map(String.init)
        default: nil
        }
    }
}

/// What a turn has under way, which both agents can leave unfinished when the turn ends.
struct TurnProgress: Sendable {
    var isRunning = false
    /// Text has been sent since the last break between messages.
    var spoke = false
    /// Tools that have started and not finished, oldest first.
    var tools: [String] = []
    /// Permission requests nobody has answered, oldest first.
    var requests: [String] = []

    /// A message is beginning: the events that keep it apart from the one before.
    mutating func newMessage() -> [AgentEvent] {
        guard spoke else { return [] }
        spoke = false
        return [.textDelta("\n\n")]
    }

    mutating func text(_ delta: String) -> [AgentEvent] {
        guard !delta.isEmpty else { return [] }
        spoke = true
        return [.textDelta(delta)]
    }

    /// What is said of a tool the user stopped along with its turn.
    static let stopped = "Stopped."
    /// Of a tool still open when its turn came to its proper end: the agent went on to finish,
    /// so the tool did what the agent wanted of it, and only the report of that is missing.
    static let unreported = "The agent finished its turn without saying how this ended."
    /// Of a tool still open when its turn broke off.
    static let cutShort = "The turn ended before this finished."

    /// The turn is over. A tool that never reported is finished, and a request nobody answered
    /// is withdrawn, so that nothing is left open on screen. How the turn ended says how such a
    /// tool is marked: stopped only if the user stopped the turn, and not as a failure at all if
    /// the agent carried the turn through.
    mutating func end(_ status: TurnStatus) -> [AgentEvent] {
        let (ok, detail) = switch status {
        case .completed: (true, Self.unreported)
        case .cancelled: (false, Self.stopped)
        case .failed: (false, Self.cutShort)
        }
        let events = tools.map { AgentEvent.toolFinished(id: $0, ok: ok, detail: detail) }
            + requests.map { AgentEvent.permissionWithdrawn(id: $0) }
        self = TurnProgress()
        return events
    }
}
