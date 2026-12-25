import Core
import Foundation

/// A recorded agent session that can be played back above the adapter.
///
/// A recorded stream alone cannot drive such a test, because in a live session the agent's own
/// process edits files and calls tools. So a scripted session holds, turn by turn, the events to
/// emit, the files the agent wrote and the tool calls it made. `ScriptedAgent` plays one back:
/// it emits the events, writes the files into the working folder and calls the tools through
/// `AgentLaunch.tools`, the same handler a live agent reaches through the relay.
///
/// On disk a scripted session is a folder:
///
///     tray-claude/
///       session.json     the manifest below
///       turn-01.jsonl    one step per line, in order
///       turn-02.jsonl
///       files/…          what the agent wrote, named however the steps name them
///
/// `session.json`:
///
///     { "format": 1, "agent": "claude", "recordedWith": "claude 2.1.352",
///       "description": "A new tray, then a follow-up.", "design": "tray",
///       "turns": [ { "prompt": "A small-parts tray…", "steps": "turn-01.jsonl" } ] }
///
/// A step is an object with exactly one of these members:
///
///     {"event": {"type": "textDelta", "text": "Here is the tray."}}
///     {"write": {"path": "designs/tray/part.py", "from": "files/turn-01-part.py"}}
///     {"tool": {"name": "3dpo_build", "arguments": {}}}
///     {"awaitPermission": {"id": "p1", "recorded": "allow"}}
///     {"awaitCancel": {}}
///
/// `write` copies a file into the working folder; both paths are relative and may not climb out
/// of their folder. `awaitPermission` pauses until the test answers that request, and
/// `awaitCancel` until the test cancels the turn; the steps after it are what the agent did next
/// in the recording. `recorded` is the answer given when the session was recorded: a different
/// answer on playback cannot change what a recording does, so the player only notes the mismatch.
///
/// A tool call that was still running when the turn was cancelled is marked, and is followed by
/// the `awaitCancel` that stopped it:
///
///     {"tool": {"name": "3dpo_slice", "arguments": {}, "interrupted": true}}
///     {"awaitCancel": {}}
///
/// The player starts such a call without waiting for it, and stops it when the turn is cancelled.
///
/// Recordings are scrubbed before they are committed: no home-folder paths, account names or
/// lists of the owner's own skills, plugins and servers.
public struct ScriptedSession: Sendable, Equatable {
    public static let formatVersion = 1
    public static let manifestName = "session.json"

    public struct Manifest: Codable, Sendable, Equatable {
        public struct TurnEntry: Codable, Sendable, Equatable {
            public var prompt: String
            /// The steps file, relative to the session folder.
            public var steps: String

            public init(prompt: String, steps: String) {
                self.prompt = prompt
                self.steps = steps
            }
        }

        public var format: Int
        public var agent: AgentKind
        /// The agent program and version the recording was made with, such as `claude 2.1.352`.
        public var recordedWith: String
        public var description: String
        /// The design's folder name under `designs/` in the working folder.
        public var design: String
        public var turns: [TurnEntry]

        public init(format: Int = ScriptedSession.formatVersion, agent: AgentKind, recordedWith: String, description: String, design: String, turns: [TurnEntry]) {
            self.format = format
            self.agent = agent
            self.recordedWith = recordedWith
            self.description = description
            self.design = design
            self.turns = turns
        }
    }

    public struct Turn: Sendable, Equatable {
        public var prompt: String
        public var steps: [Step]

        public init(prompt: String, steps: [Step]) {
            self.prompt = prompt
            self.steps = steps
        }
    }

    public enum Step: Sendable, Equatable {
        case event(AgentEvent)
        case write(FileWrite)
        case tool(ToolCall)
        case awaitPermission(id: String, recorded: PermissionAnswer?)
        case awaitCancel
    }

    public struct FileWrite: Codable, Sendable, Equatable {
        /// Where the agent wrote, relative to the working folder.
        public var path: String
        /// The recorded content, relative to the session folder.
        public var from: String

        public init(path: String, from: String) {
            self.path = path
            self.from = from
        }
    }

    public struct ToolCall: Codable, Sendable, Equatable {
        /// The bare tool name, such as `3dpo_build`.
        public var name: String
        public var arguments: JSONValue
        /// True when the turn was cancelled while this call was running. Absent otherwise.
        public var interrupted: Bool?

        public init(name: String, arguments: JSONValue = .object([:]), interrupted: Bool? = nil) {
            self.name = name
            self.arguments = arguments
            self.interrupted = interrupted
        }
    }

    public enum LoadError: Error, Equatable {
        case newerFormat(Int)
        case badStep(file: String, line: Int, reason: String)
        case pathEscapes(String)
    }

    public var folder: URL
    public var manifest: Manifest
    public var turns: [Turn]

    /// Reads a session folder, checking every step and every path it names.
    public init(folder: URL) throws {
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: folder.appending(component: Self.manifestName)))
        guard manifest.format <= Self.formatVersion else { throw LoadError.newerFormat(manifest.format) }
        var turns: [Turn] = []
        for entry in manifest.turns {
            try Self.checkRelative(entry.steps)
            let text = try String(contentsOf: folder.appending(path: entry.steps), encoding: .utf8)
            var steps: [Step] = []
            for (number, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                guard !line.allSatisfy(\.isWhitespace) else { continue }
                do {
                    let step = try JSONDecoder().decode(Step.self, from: Data(line.utf8))
                    if case .write(let write) = step {
                        try Self.checkRelative(write.path)
                        try Self.checkRelative(write.from)
                    }
                    steps.append(step)
                } catch let error as LoadError {
                    throw error
                } catch {
                    throw LoadError.badStep(file: entry.steps, line: number + 1, reason: "\(error)")
                }
            }
            turns.append(Turn(prompt: entry.prompt, steps: steps))
        }
        self.folder = folder
        self.manifest = manifest
        self.turns = turns
    }

    /// The recorded content for a `write` step.
    public func content(of write: FileWrite) throws -> Data {
        try Data(contentsOf: folder.appending(path: write.from))
    }

    private static func checkRelative(_ path: String) throws {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        if path.isEmpty || path.hasPrefix("/") || path.hasPrefix("~") || parts.contains("..") {
            throw LoadError.pathEscapes(path)
        }
    }
}

extension ScriptedSession.Step: Codable {
    private enum Key: String, CodingKey {
        case event, write, tool, awaitPermission, awaitCancel
    }

    private struct Awaited: Codable {
        var id: String
        var recorded: PermissionAnswer?
    }

    private struct Empty: Codable {}

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        guard container.allKeys.count == 1, let key = container.allKeys.first else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "a step has exactly one of: event, write, tool, awaitPermission, awaitCancel"))
        }
        switch key {
        case .event: self = .event(try container.decode(AgentEvent.self, forKey: .event))
        case .write: self = .write(try container.decode(ScriptedSession.FileWrite.self, forKey: .write))
        case .tool: self = .tool(try container.decode(ScriptedSession.ToolCall.self, forKey: .tool))
        case .awaitPermission:
            let awaited = try container.decode(Awaited.self, forKey: .awaitPermission)
            self = .awaitPermission(id: awaited.id, recorded: awaited.recorded)
        case .awaitCancel: self = .awaitCancel
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        switch self {
        case .event(let event): try container.encode(event, forKey: .event)
        case .write(let write): try container.encode(write, forKey: .write)
        case .tool(let call): try container.encode(call, forKey: .tool)
        case .awaitPermission(let id, let recorded): try container.encode(Awaited(id: id, recorded: recorded), forKey: .awaitPermission)
        case .awaitCancel: try container.encode(Empty(), forKey: .awaitCancel)
        }
    }
}
