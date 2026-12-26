import Foundation

// The models an agent can work with. The app holds no list of its own: each agent's program says
// which there are (docs/release.md, "Which model an agent uses").

/// A model an agent's program offers for the account it works under.
public struct AgentModel: Hashable, Sendable, Identifiable {
    /// What the program takes: a name such as `opus`, or a full identifier.
    public var id: String
    /// What the program calls it when it speaks to people.
    public var name: String
    /// The one the program uses when it is asked for none.
    public var isDefault: Bool

    public init(id: String, name: String, isDefault: Bool = false) {
        self.id = id
        self.name = name
        self.isDefault = isDefault
    }
}

extension AgentKind {
    /// A model's name as people write it, from its identifier alone: "Sonnet 5.5" for
    /// "claude-sonnet-5-5", "GPT-5.2 Codex" for "gpt-5.2-codex". `nil` for one of some other kind.
    public static func modelName(from id: String) -> String? {
        if let match = id.lowercased().wholeMatch(of: /claude-([a-z]+)-(\d+)(?:-(\d{1,2}))?(?:-\d{8})?(?:\[.*\])?/) {
            return "\(match.output.1.capitalized) " + [match.output.2, match.output.3].compactMap { $0.map(String.init) }.joined(separator: ".")
        }
        guard id.lowercased().hasPrefix("gpt-") else { return nil }
        return "GPT-" + id.dropFirst(4).split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    /// A name to show for a model the program has not named: "Opus" for its short name "opus".
    public static func shownModel(_ id: String) -> String {
        modelName(from: id) ?? (id.wholeMatch(of: /[a-z]+/) == nil ? id : id.capitalized)
    }
}

extension AgentFailure {
    /// The agent did not take the model the person chose. The request went to no other.
    public static func rejected(model: String, by agent: AgentKind, sessionEnded: Bool = false) -> AgentFailure {
        AgentFailure(
            message: "\(agent.displayName) cannot use the model \(AgentKind.shownModel(model)) with your account. Your request was not answered, and it was not sent to another model.",
            sessionEnded: sessionEnded, rejectedModel: model)
    }
}

/// How much Claude thinks before it answers. More gives better designs, takes longer, and uses more
/// of the person's plan. The raw values are what Claude Code takes.
public enum AgentEffort: String, CaseIterable, Sendable {
    case low, medium, high, xhigh, max
}

/// The model the person chose for new designs, for each agent. No choice is the agent's default.
public struct AgentModelSettings: @unchecked Sendable {
    // `UserDefaults` may be used from any thread, though it is not marked so.
    private let defaults: UserDefaults

    public init(defaults: UserDefaults) { self.defaults = defaults }

    private static func name(_ agent: AgentKind) -> String { "agentModel.\(agent.rawValue)" }

    public func model(for agent: AgentKind) -> String? { defaults.string(forKey: Self.name(agent)) }
    public func choose(_ model: String?, for agent: AgentKind) { defaults.set(model, forKey: Self.name(agent)) }

    /// How hard Claude works on every design, from the next request. `nil` is Claude's own default.
    public var effort: AgentEffort? { defaults.string(forKey: Self.effortName).flatMap(AgentEffort.init) }
    public func choose(effort: AgentEffort?) { defaults.set(effort?.rawValue, forKey: Self.effortName) }
    private static let effortName = "agentEffort.claude"

    public var all: [AgentKind: String] {
        Dictionary(uniqueKeysWithValues: AgentKind.allCases.compactMap { agent in model(for: agent).map { (agent, $0) } })
    }
}
