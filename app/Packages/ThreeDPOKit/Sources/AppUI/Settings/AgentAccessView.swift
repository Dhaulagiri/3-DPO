import AppKit
import Core
import Observation
import SwiftUI

/// For each agent, whether it uses the person's sign-in or their API key, and whether a key is
/// saved. The key itself is only ever on its way from the field to the store: it is not kept here
/// and not shown again.
@MainActor @Observable
public final class AgentAccessModel {
    private(set) var access: [AgentKind: AgentAccess] = [:]
    private(set) var isSaved: [AgentKind: Bool] = [:]
    private(set) var problems: [AgentKind: String] = [:]
    @ObservationIgnored private let settings: AgentAccessSettings

    public init(_ settings: AgentAccessSettings) {
        self.settings = settings
        for agent in AgentKind.allCases { access[agent] = settings.access(of: agent) }
    }

    /// Looks whether there is a key, only once somebody wants to know.
    func lookForKey(of agent: AgentKind) {
        attempt(agent) { isSaved[agent] = try settings.keys.hasKey(for: agent) }
    }

    func choose(_ choice: AgentAccess, for agent: AgentKind) {
        settings.choose(choice, for: agent)
        access[agent] = choice
        problems[agent] = nil
        if choice == .apiKey { lookForKey(of: agent) }
    }

    /// True if what was typed was a key and is now saved.
    func save(_ typed: String, for agent: AgentKind) -> Bool {
        guard let key = APIKey(typed) else {
            problems[agent] = "That does not look like an API key. Copy the whole key and paste it again."
            return false
        }
        return attempt(agent) {
            try settings.keys.save(key, for: agent)
            isSaved[agent] = true
        }
    }

    func remove(for agent: AgentKind) {
        attempt(agent) {
            try settings.keys.remove(for: agent)
            isSaved[agent] = false
        }
    }

    @discardableResult private func attempt(_ agent: AgentKind, _ work: () throws -> Void) -> Bool {
        problems[agent] = nil
        do { try work() } catch {
            problems[agent] = "The Keychain did not allow it: \(error.localizedDescription)"
            return false
        }
        return true
    }
}

/// How one agent gets at its maker's service, in Settings.
struct AgentAccessView: View {
    let agent: AgentKind
    let setup: AppSetup
    let model: AgentAccessModel
    @State private var typed = ""

    var body: some View {
        Picker("Account", selection: Binding { model.access[agent] ?? .signIn } set: { model.choose($0, for: agent) }) {
            Text("Use my sign-in").tag(AgentAccess.signIn)
            Text("Use an API key").tag(AgentAccess.apiKey)
        }
        .pickerStyle(.radioGroup)
        .accessibilityLabel("Account for \(agent.tool.name)")
        if model.access[agent] == .apiKey { key } else { signIn }
        if let problem = model.problems[agent] {
            StatusRow(symbol: "exclamationmark.triangle.fill", colour: \.attention, title: "The key was not changed", detail: problem)
        }
    }

    @ViewBuilder private var key: some View {
        Group {
            if model.isSaved[agent] == true {
                HStack {
                    StatusRow(symbol: "checkmark.circle.fill", colour: \.passed, title: "An API key is saved", detail: "It is in your Keychain. 3-DPO hands it only to \(agent.tool.name).")
                    Spacer(minLength: 8)
                    Button("Remove") { model.remove(for: agent) }.accessibilityLabel("Remove the API Key for \(agent.tool.name)")
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        SecureField("API key", text: $typed, prompt: Text("Paste a key from your \(agent.company) account")).labelsHidden()
                            .accessibilityLabel("API Key for \(agent.tool.name)")
                            .onSubmit(save)
                        Button("Save", action: save).disabled(typed.isEmpty).accessibilityLabel("Save the API Key for \(agent.tool.name)")
                    }
                    Note("The key is kept in your Keychain and handed only to \(agent.tool.name). \(agent.company) bills what it is used for to the account it belongs to.")
                }
            }
        }
        .onAppear { model.lookForKey(of: agent) }
    }

    private func save() {
        if model.save(typed, for: agent) { typed = "" }
    }

    @ViewBuilder private var signIn: some View {
        switch setup.signIn[agent] ?? .unknown {
        case .signedIn:
            StatusRow(symbol: "checkmark.circle.fill", colour: \.passed, title: "Signed in", detail: "Whether the sign-in still works shows when you send the first message.")
        case .notSignedIn:
            VStack(alignment: .leading, spacing: 6) {
                StatusRow(symbol: "exclamationmark.triangle.fill", colour: \.attention, title: "Not signed in for 3-DPO",
                          detail: "Codex works for 3-DPO in a folder of its own, apart from your other Codex settings, and signs in once for each folder. Run this in Terminal, then choose Check Again:")
                VStack(alignment: .leading, spacing: 6) {
                    Text(agent.signInCommand).font(.caption.monospaced()).textSelection(.enabled)
                    HStack {
                        Button("Copy Command") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(agent.signInCommand, forType: .string)
                        }
                        Button("Check Again") { setup.lookAgain() }
                    }
                }
                .padding(.leading, StatusRow.indent)
            }
        case .unknown:
            StatusRow(symbol: "questionmark.circle", colour: nil, title: "Sign-in not known",
                      detail: "\(agent.tool.name) keeps its sign-in to itself, so 3-DPO finds out when you send the first message. To sign in, run “\(agent.signInCommand)” in Terminal.")
        }
    }
}
