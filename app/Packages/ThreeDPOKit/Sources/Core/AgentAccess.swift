import Foundation

// How an agent's program gets at its maker's service: with the sign-in the person made in that
// program, or with an API key of theirs that the app keeps in the Keychain and hands to it.

/// A person's API key. It does not print, encode or describe itself: only `reveal` gives it up,
/// and that is called where the key is stored and where it is handed to the agent's program.
public struct APIKey: Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    /// What stands in its place wherever text that held it is kept.
    public static let placeholder = "<API key>"

    private let text: String

    /// `nil` for what cannot be a key. Spaces and line ends around it, as pasting leaves, are dropped.
    public init?(_ typed: String) {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        // Only characters that are written the same way in JSON, so that `removed(from:)` finds it there.
        guard (16...1000).contains(text.utf8.count), text.utf8.allSatisfy({ (0x21...0x7E).contains($0) && !#""\/"#.utf8.contains($0) }) else { return nil }
        self.text = text
    }

    public func reveal() -> String { text }

    public var description: String { Self.placeholder }
    public var debugDescription: String { Self.placeholder }
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    /// The text without the key, and without a key of which a service shows only the ends
    /// (`sk-ab****yz`), as it does when it refuses one.
    public func removed(from line: String) -> String {
        line.replacing(text, with: Self.placeholder).replacing(/sk-[A-Za-z0-9_\-]*[*•.]{3,}[A-Za-z0-9_\-]*/, with: Self.placeholder)
    }

    public func removed(from line: Data) -> Data {
        guard let read = String(data: line, encoding: .utf8) else { return line.replacing(Data(text.utf8), with: Data(Self.placeholder.utf8)) }
        let clean = removed(from: read)
        return clean == read ? line : Data(clean.utf8)
    }
}

/// Where keys are kept. The app target makes the one that is the Keychain; tests get one in memory.
public protocol APIKeyStore: Sendable {
    /// Whether there is one, found out without reading it.
    func hasKey(for agent: AgentKind) throws -> Bool
    func key(for agent: AgentKind) throws -> APIKey?
    func save(_ key: APIKey, for agent: AgentKind) throws
    func remove(for agent: AgentKind) throws
}

public enum AgentAccess: String, Sendable, CaseIterable {
    case signIn, apiKey
}

/// What the person chose for each agent, and the key that goes with it.
public struct AgentAccessSettings: @unchecked Sendable {
    // `UserDefaults` may be used from any thread, though it is not marked so.
    private let defaults: UserDefaults
    public let keys: any APIKeyStore

    public init(defaults: UserDefaults, keys: any APIKeyStore) {
        self.defaults = defaults
        self.keys = keys
    }

    private static func name(_ agent: AgentKind) -> String { "agentAccess.\(agent.rawValue)" }

    public func access(of agent: AgentKind) -> AgentAccess {
        defaults.string(forKey: Self.name(agent)).flatMap(AgentAccess.init) ?? .signIn
    }

    public func choose(_ access: AgentAccess, for agent: AgentKind) { defaults.set(access.rawValue, forKey: Self.name(agent)) }

    /// The key to hand to an agent that is about to start, or `nil` for the person's own sign-in.
    /// A key that was asked for and is not there is a failure: falling back to the sign-in would
    /// spend something else than what the person chose.
    public func keyToUse(for agent: AgentKind) throws(AgentFailure) -> APIKey? {
        guard access(of: agent) == .apiKey else { return nil }
        let found: APIKey?
        do { found = try keys.key(for: agent) } catch {
            throw AgentFailure(message: "Your API key could not be read from the Keychain: \(error.localizedDescription)", sessionEnded: true)
        }
        guard let found else {
            throw AgentFailure(message: "\(agent.displayName) is set to use an API key, and none is saved. Save one in Settings, under Agents, or choose your sign-in there.", sessionEnded: true)
        }
        return found
    }
}

extension AgentKind {
    /// Codex's home for the app, from the person's home folder. Codex keeps a sign-in for each of
    /// its homes, so the person signs in once for this one (docs/release.md, “The Codex folder”).
    public static let codexHome = "Library/Application Support/3-DPO/Codex"

    /// What the person types in Terminal to sign in with the agent's own program.
    public var signInCommand: String {
        switch self {
        case .claude: "claude"
        case .codex: "CODEX_HOME=\"$HOME/\(Self.codexHome)\" codex login"
        }
    }
}
