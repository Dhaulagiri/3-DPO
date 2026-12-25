import Foundation
import Synchronization

/// A record of everything that passes between the app and an agent in one session, with times:
/// what is needed to find out what an agent really does when the app is the one that starts it.
///
/// Nothing is recorded unless the environment variable `THREEDPO_AGENT_TRAFFIC` names a folder,
/// and the folder may not be inside a repository: what is recorded is the conversation, the
/// user's paths and whatever the agent says about their account. A recording is scrubbed with
/// `scripts/redact_recording.py` before any of it is kept as a fixture.
///
/// Each session writes one file there, `<agent>-<date>-<time>-<process id>.jsonl`, one line per
/// message:
///
///     {"t":0.000,"from":"capture","line":{"agent":"codex","arguments":["app-server"],…}}
///     {"t":0.012,"from":"app","line":{"id":1,"method":"initialize",…}}
///     {"t":0.431,"from":"agent","line":{"id":1,"result":{…}}}
///     {"t":61.202,"from":"capture","line":{"ended":{"status":0},"stderr":""}}
///
/// `t` is seconds since the file was opened, and `line` is the message exactly as it was sent.
final class TrafficLog: Sendable {
    static let variable = "THREEDPO_AGENT_TRAFFIC"

    enum Source: String {
        case app, agent, capture
    }

    let file: URL
    private let handle: Mutex<FileHandle?>
    private let began = ContinuousClock.now

    /// `nil` unless the environment asks for a recording, in a folder that can take one.
    init?(environment: [String: String], agent: String, program: URL, arguments: [String], workingFolder: URL, childEnvironment: [String: String]) {
        guard let named = environment[Self.variable], !named.isEmpty else { return nil }
        let folder = URL(filePath: (named as NSString).expandingTildeInPath).standardizedFileURL
        guard !Self.isInsideARepository(folder) else { return nil }
        let stamp = Date.now.formatted(.iso8601).filter { $0.isNumber || $0 == "T" }.replacing("T", with: "-")
        file = folder.appending(path: "\(agent)-\(stamp)-\(getpid()).jsonl")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { return nil }
            handle = Mutex(try FileHandle(forWritingTo: file))
        } catch {
            return nil
        }
        // The names of the agent's variables and not their values, which can hold secrets.
        let start: [String: Any] = [
            "agent": agent, "program": program.path, "arguments": arguments, "workingFolder": workingFolder.path,
            "started": Date.now.formatted(.iso8601), "environment": childEnvironment.keys.sorted(),
            "path": childEnvironment["PATH"] ?? "",
        ]
        note(.capture, (try? JSONSerialization.data(withJSONObject: start, options: [.sortedKeys])) ?? Data("{}".utf8))
    }

    /// Adds one message. Anything that is not JSON is kept as text.
    func note(_ source: Source, _ line: Data) {
        let elapsed = ContinuousClock.now - began
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        var entry = Data(String(format: #"{"t":%.3f,"from":"%@","line":"#, seconds, source.rawValue).utf8)
        if (try? JSONSerialization.jsonObject(with: line, options: [.fragmentsAllowed])) != nil {
            entry.append(line)
        } else {
            entry.append((try? JSONEncoder().encode(String(decoding: line, as: UTF8.self))) ?? Data(#""""#.utf8))
        }
        entry.append(contentsOf: Data("}\n".utf8))
        handle.withLock { try? $0?.write(contentsOf: entry) }
    }

    /// The agent's process is gone: how it left and the last of what it wrote to standard error.
    func end(status: Int32?, signal: Int32?, errorTail: String) {
        var ended: [String: Any] = [:]
        ended["status"] = status.map { Int($0) }
        ended["signal"] = signal.map { Int($0) }
        let last: [String: Any] = ["ended": ended, "stderr": errorTail]
        note(.capture, (try? JSONSerialization.data(withJSONObject: last, options: [.sortedKeys])) ?? Data("{}".utf8))
        handle.withLock { handle in
            try? handle?.close()
            handle = nil
        }
    }

    /// Whether `folder`, or any folder above it, is a git checkout.
    static func isInsideARepository(_ folder: URL) -> Bool {
        var folder = folder.standardizedFileURL
        while folder.pathComponents.count > 1 {
            if FileManager.default.fileExists(atPath: folder.appending(path: ".git").path) { return true }
            folder.deleteLastPathComponent()
        }
        return false
    }
}
