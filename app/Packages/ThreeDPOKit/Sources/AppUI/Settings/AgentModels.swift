import Core
import Observation
import SwiftUI

/// The models each agent offers, asked of its program once in a run of the app, and the ones the
/// person chose for new designs. The app names no model by itself.
@MainActor @Observable
public final class AgentModels {
    enum Listing: Equatable {
        case notAsked, asking
        case found([AgentModel])
        case failed(String)
    }

    private(set) var listings: [AgentKind: Listing] = [:]
    private(set) var forNewDesigns: [AgentKind: String]
    private(set) var effort: AgentEffort?
    @ObservationIgnored private let settings: AgentModelSettings
    @ObservationIgnored private let ask: @Sendable (AgentKind) async throws -> [AgentModel]
    /// Counts the lists dropped, so that an answer for the account before is not kept.
    @ObservationIgnored private var dropped: [AgentKind: Int] = [:]

    public init(_ settings: AgentModelSettings, ask: @escaping @Sendable (AgentKind) async throws -> [AgentModel]) {
        self.settings = settings
        self.ask = ask
        forNewDesigns = settings.all
        effort = settings.effort
    }

    func listing(of agent: AgentKind) -> Listing { listings[agent] ?? .notAsked }

    /// Asks for an agent's models, unless they are known or being asked for.
    func load(_ agent: AgentKind) async {
        guard listing(of: agent) == .notAsked else { return }
        listings[agent] = .asking
        let asked = dropped[agent]
        let answer: Listing
        do { answer = .found(try await ask(agent)) } catch {
            answer = .failed((error as? AgentFailure)?.message ?? error.localizedDescription)
        }
        guard asked == dropped[agent] else { return }
        listings[agent] = answer
    }

    /// Forgets an agent's list: the account may be another one now, or it is to be asked again.
    func drop(_ agent: AgentKind) {
        dropped[agent, default: 0] += 1
        listings[agent] = .notAsked
    }

    /// The models to choose from. The one in use and the one for new designs are always among them,
    /// whatever the list says: a program can take a model before it lists it.
    func choices(for agent: AgentKind, chosen: String?) -> [AgentModel] {
        var choices: [AgentModel] = if case .found(let models) = listing(of: agent) { models } else { [] }
        for id in [chosen, forNewDesigns[agent]].compactMap(\.self) where !choices.contains(where: { $0.id == id }) {
            choices.append(AgentModel(id: id, name: AgentKind.shownModel(id)))
        }
        return choices
    }

    func chooseForNewDesigns(_ model: String?, for agent: AgentKind) {
        settings.choose(model, for: agent)
        forNewDesigns[agent] = model
    }

    /// Takes a model by the identifier its maker gives it. False if it cannot be one.
    func addForNewDesigns(_ typed: String, for agent: AgentKind) -> Bool {
        let id = typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard id.wholeMatch(of: /[a-z][a-z0-9.\-]*(\[[a-z0-9]+\])?/) != nil else { return false }
        chooseForNewDesigns(id, for: agent)
        return true
    }

    func choose(effort: AgentEffort?) {
        settings.choose(effort: effort)
        self.effort = effort
    }
}

/// "Default" and the agent's models.
struct ModelChoices: View {
    let models: [AgentModel]
    var body: some View {
        Text("Default").tag(String?.none)
        ForEach(models) { Text($0.name).tag(String?.some($0.id)) }
    }
}

extension AgentEffort {
    var shown: String {
        switch self {
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        case .xhigh: "Extra high"
        case .max: "Maximum"
        }
    }
}

/// The model one agent starts new designs with, in Settings.
struct AgentModelView: View {
    let agent: AgentKind
    let models: AgentModels
    let access: AgentAccessModel?
    @State private var typed = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Model for new designs", selection: Binding { models.forNewDesigns[agent] } set: { models.chooseForNewDesigns($0, for: agent) }) {
                ModelChoices(models: models.choices(for: agent, chosen: models.forNewDesigns[agent]))
            }
            .accessibilityLabel("Model for new designs with \(agent.tool.name)")
            // One line in place of the other, so that nothing moves when the answer comes.
            Note(models.listing(of: agent) == .asking ? "Asking \(agent.tool.name) which models there are…" : "A larger model may use more of your own plan.")
            if case .failed(let why) = models.listing(of: agent) {
                HStack(alignment: .firstTextBaseline) {
                    Note("The list of models could not be loaded. \(why)")
                    Spacer(minLength: 8)
                    Button("Try Again") { again() }.accessibilityLabel("Load the Models of \(agent.tool.name) Again")
                }
            }
        }
        .task { await models.load(agent) }
        // Another account may have other models.
        .onChange(of: access?.access[agent]) { again() }
        .onChange(of: access?.isSaved[agent]) { before, _ in if before != nil { again() } }
        // Codex turns down a model it does not list, and is asked for no effort.
        if agent == .claude {
            VStack(alignment: .leading, spacing: 6) {
                TextField("Another model", text: $typed, prompt: Text(verbatim: "claude-opus-5-6"))
                    .onSubmit { if models.addForNewDesigns(typed, for: agent) { typed = "" } }
                Note("For a model that is not in the list yet. Type its identifier and press Return.")
            }
            VStack(alignment: .leading, spacing: 6) {
                Picker("Effort", selection: Binding { models.effort } set: { models.choose(effort: $0) }) {
                    Text("Default").tag(AgentEffort?.none)
                    ForEach(AgentEffort.allCases, id: \.self) { Text($0.shown).tag(AgentEffort?.some($0)) }
                }
                Note("More effort can give a better design. It takes longer and uses more of your own plan. It applies to every design from your next request.")
            }
        }
    }

    private func again() {
        models.drop(agent)
        Task { await models.load(agent) }
    }
}
