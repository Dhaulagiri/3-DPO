@testable import AgentKit
import Core
import Foundation
import TestSupport
import Testing

/// One recorded case: what the agent wrote, and what the host wrote and when.
struct RecordedCase {
    var agent: AgentKind
    var name: String
    var lines: [Data]
    /// Each message the host sent, with how many of the agent's lines had arrived by then.
    var sent: [(after: Int, message: JSONValue)]

    init(_ agent: AgentKind, _ name: String) throws {
        self.agent = agent
        self.name = name
        lines = try Fixtures.rawStream(agent, name).map { Data($0.utf8) }
        sent = try Fixtures.rawStream(agent, "\(name).sent").map { line in
            let entry = try JSONValue(data: Data(line.utf8))
            return (try #require(entry["after"]?.intValue), try #require(entry["sent"]))
        }
    }

    /// The same case as if it had been recorded in `folder`: a real session needs a working
    /// folder that exists.
    func moved(to folder: URL) -> RecordedCase {
        var moved = self
        let recordedIn = Replay.folder(agent).path
        moved.lines = lines.map { Data(String(decoding: $0, as: UTF8.self).replacing(recordedIn, with: folder.path).utf8) }
        return moved
    }
}

/// A message the host sent in a recording, next to what the wire wrote in its place.
struct Written {
    var recorded: JSONValue
    var wire: JSONValue?
    /// How many of the case's events had come out by then.
    var eventsBefore: Int
}

/// What the host did when it sent a message that the wire does not write by itself.
enum HostAction: Equatable {
    case open
    case prompt(String)
    case cancel
    case answer(String, PermissionAnswer)
}

/// What came of playing a case through a wire.
struct Played {
    var events: [AgentEvent] = []
    /// Each message the host sent in the recording, next to what the wire wrote in its place.
    var written: [Written] = []
    /// Anything the wire wrote that the recording has no place for.
    var unexpected: [JSONValue] = []
    var start: WireStep.Start?

    /// The messages where the wire did not write what the recording has.
    var differences: [Written] { written.filter { $0.recorded != $0.wire } }
}

/// The workings of a replay: the recording says what the host did, and the wire is made to do it.
enum Replay {
    /// The working folder in the recordings.
    static func folder(_ agent: AgentKind) -> URL { URL(filePath: "/recording/\(agent.rawValue)/work") }

    /// Plays the agent's lines through the wire in order. Where the recording shows the host
    /// writing something, the wire is told to do the same thing, unless it has already written
    /// something by itself, and what it writes is set beside what was recorded.
    static func play<Wire: AgentWire>(_ recorded: RecordedCase, through wire: inout Wire) -> Played {
        var played = Played()
        var pending: [JSONValue] = []

        func take(_ step: WireStep) {
            played.events += step.events
            pending += step.messages
            played.start = step.start ?? played.start
        }

        for arrived in 0...recorded.lines.count {
            for (after, message) in recorded.sent where after == arrived {
                let eventsBefore = played.events.count
                if pending.isEmpty, let step = act(message, on: &wire) { take(step) }
                played.written.append(Written(recorded: message, wire: pending.isEmpty ? nil : pending.removeFirst(), eventsBefore: eventsBefore))
            }
            played.unexpected += pending
            pending = []
            if arrived < recorded.lines.count { take(wire.receive(recorded.lines[arrived])) }
        }
        return played
    }

    /// What the host did when it sent `message`. `nil` for a message the wire is expected to
    /// write without being asked.
    static func action(of message: JSONValue) -> HostAction? {
        // Claude
        switch message["type"]?.stringValue {
        case "user":
            return .prompt(message["message"]?["content"]?.arrayValue?.first?["text"]?.stringValue ?? "")
        case "control_request":
            return message["request"]?["subtype"] == "interrupt" ? .cancel : .open
        case "control_response":
            let response = message["response"]
            return .answer(response?["request_id"]?.stringValue ?? "", response?["response"]?["behavior"] == "allow" ? .allow : .deny)
        default:
            break
        }
        // Codex
        switch message["method"]?.stringValue {
        case "initialize": return .open
        case "turn/start": return .prompt(message["params"]?["input"]?.arrayValue?.first?["text"]?.stringValue ?? "")
        case "turn/interrupt": return .cancel
        default: break
        }
        if let decision = message["result"]?["decision"]?.stringValue, let id = message["id"]?.idText {
            return .answer("codex-\(id)", decision == "accept" ? .allow : .deny)
        }
        return nil
    }

    /// Does to the wire what the host did when it sent `message`.
    static func act<Wire: AgentWire>(_ message: JSONValue, on wire: inout Wire) -> WireStep? {
        switch action(of: message) {
        case .open: wire.open()
        case .prompt(let text): wire.prompt(text)
        case .cancel: wire.cancel()
        case .answer(let id, let answer): wire.answer(id, with: answer)
        case nil: nil
        }
    }

    /// The events of one turn of a scripted session, without its other steps.
    static func events(of session: String, turn: Int) throws -> [AgentEvent] {
        try Fixtures.scriptedSession(session).turns[turn - 1].steps.compactMap { step in
            if case .event(let event) = step { event } else { nil }
        }
    }

    /// A turn in a few words, with each run of text as one entry, for the cases that are in no
    /// scripted session.
    static func outline(_ events: [AgentEvent]) -> [String] {
        var out: [String] = []
        for event in events {
            let entry: String
            switch event {
            case .sessionStarted: entry = "session"
            case .textDelta, .message: entry = "text"
            case .thinking: entry = "thinking"
            case .toolStarted(_, let name, _): entry = "start \(name)"
            case .toolFinished(_, let ok, _): entry = ok ? "finish" : "finish failed"
            case .permission(let request): entry = "ask \(request.tool): \(request.summary)"
            case .permissionWithdrawn: entry = "withdrawn"
            case .turnFinished(let result): entry = "end \(result.status.rawValue)"
            case .modelSwitched(let from, let to): entry = "switched \(from) to \(to)"
            case .error(let failure): entry = "error \(failure.message)"
            }
            if entry != "text" || out.last != "text" { out.append(entry) }
        }
        return out
    }

    static func text(_ events: [AgentEvent]) -> String {
        events.map { if case .textDelta(let text) = $0 { text } else { "" } }.joined()
    }
}
