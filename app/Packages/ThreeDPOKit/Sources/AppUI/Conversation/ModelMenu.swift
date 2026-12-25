import Core
import SwiftUI

/// The model this design's agent works with, beside the agent in the request field.
struct ModelMenu: View {
    let model: WindowModel
    private var state: DesignState { model.state }
    private var models: AgentModels? { model.setup.models }
    private var choices: [AgentModel] {
        models?.choices(for: state.agent, chosen: state.chosenModel)
            ?? state.chosenModel.map { [AgentModel(id: $0, name: AgentKind.shownModel($0))] } ?? []
    }
    private var shown: String { choices.first { $0.id == state.chosenModel }?.name ?? "Default" }

    /// Said in the menu, before anything is chosen.
    static let whatAChangeDoes = "A change applies from your next request. The conversation goes on."

    var body: some View {
        Menu {
            Section(Self.whatAChangeDoes) {
                Picker("Model", selection: Binding { state.chosenModel } set: { model.actions.selectModel($0) }) { ModelChoices(models: choices) }
                    .pickerStyle(.inline).labelsHidden()
            }
            switch models?.listing(of: state.agent) {
            case .asking: Text("Asking \(state.agent.tool.name) which models there are…")
            case .failed(let why):
                Section("The list of models could not be loaded. \(why)") {
                    Button("Try Again") {
                        models?.drop(state.agent)
                        load()
                    }
                }
            default: EmptyView()
            }
        } label: {
            Text(shown).lineLimit(1).truncationMode(.tail)
        }
        .disabled(state.isTurnRunning)
        .help("The model \(state.agent.displayName) uses for this design. \(Self.whatAChangeDoes)")
        .accessibilityLabel("Model").accessibilityValue(shown)
        .task(id: state.agent) {
            if !model.setup.isMissing(state.agent.tool) { await models?.load(state.agent) }
        }
    }

    private func load() { Task { await models?.load(state.agent) } }
}

/// What to do when the agent cannot use the chosen model. The conversation above says so already.
struct RejectedModelCard: View {
    @Environment(\.look) private var look
    let model: WindowModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Use the default model instead?", systemImage: "questionmark.circle").font(look.type.question).accessibilityAddTraits(.isHeader)
            Text("Your request goes back in the field, so that you can send it again. The design and the conversation stay as they are.")
                .font(look.type.event).foregroundStyle(.secondary)
            Button("Use Default") { model.useDefaultModel() }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(look.colours.card, in: .rect(cornerRadius: look.shape.card))
        .overlay { RoundedRectangle(cornerRadius: look.shape.card).strokeBorder(look.colours.cardBorder) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Model not available")
    }
}

extension WindowModel {
    /// Goes back to the agent's default and puts the request that was not answered back in the field.
    func useDefaultModel() {
        actions.selectModel(nil)
        // A request with pins is back in the field already.
        guard draft.isEmpty, pins.list.isEmpty else { return }
        for item in state.transcript.reversed() {
            guard case .user(let text, _, _) = item.kind else { continue }
            draft = text
            break
        }
        promptWantsFocus = true
    }
}
