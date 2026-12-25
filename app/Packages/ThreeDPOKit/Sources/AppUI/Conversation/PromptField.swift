import Core
import SwiftUI

/// The prompt and what goes with it. Return sends and Shift-Return adds a line; Stop takes the
/// place of Send while the agent works.
struct PromptField: View {
    @Environment(\.look) private var look
    @Bindable var model: WindowModel
    private var state: DesignState { model.state }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let selection = state.selection {
                Chip(model.name(of: selection), symbol: "scope", spoken: model.spokenName(of: selection), isOwn: true) {
                    model.perform(.clearSelection)
                }
            }
            RequestPins(model: model)
            ForEach(model.attachments, id: \.self) { file in
                Chip(file.lastPathComponent, symbol: "paperclip") { model.attachments.removeAll { $0 == file } }
            }
            PromptTextView(model: model)
                .overlay(alignment: .topLeading) {
                    if model.draft.isEmpty {
                        Text(placeholder)
                            .foregroundStyle(.placeholder).allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
            HStack(spacing: 5) {
                Menu("Attach", systemImage: "paperclip") {
                    Button(Command.attach.title) { model.perform(.attach) }
                    Button(Command.importModel.title) { model.perform(.importModel) }
                        .disabled(!model.isEnabled(.importModel))
                }
                .labelStyle(.iconOnly).menuIndicator(.hidden).fixedSize()
                .help("Attach pictures or files, or import a model")
                // On while a click on the part places a pin.
                Toggle("Place Pins", systemImage: "mappin", isOn: Binding(get: { model.pins.placing == .new }, set: { _ in model.togglePlacing() }))
                    .toggleStyle(.button).labelStyle(.iconOnly)
                    .disabled(model.pins.placing == nil && !model.canAddPin)
                    .help("Put numbered pins on the part, each at one spot and with a note of its own. Without this, a click on the part selects a whole face.")
                    .accessibilityIdentifier("place-pins")
                Picker("Agent", selection: Binding(get: { state.agent }, set: { model.actions.selectAgent($0) })) {
                    ForEach(AgentKind.allCases) { Text($0.displayName).tag($0) }
                }
                .labelsHidden().fixedSize()
                .disabled(state.isTurnRunning)
                .help("The agent the next message goes to. Changing it starts a new conversation with that agent.")
                ModelMenu(model: model)
                Toggle("Plan", isOn: $model.planFirst)
                    .toggleStyle(.button)
                    .accessibilityLabel("Plan first")
                    .help("The agent says what it would do and changes nothing until you tell it to go ahead")
                Spacer(minLength: 0)
                if state.isTurnRunning {
                    Button("Stop", systemImage: "stop.fill") { model.perform(.stop) }
                        .labelStyle(.iconOnly).help("Stop")
                        .accessibilityIdentifier("stop")
                } else {
                    Button { model.send() } label: {
                        Label("Send", systemImage: "arrow.up").labelStyle(.iconOnly).fontWeight(.bold)
                            .foregroundStyle(model.canSend ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                    }
                    .buttonStyle(.borderedProminent).buttonBorderShape(.circle).controlSize(.regular)
                    // The user's accent colour once there is something to send.
                    .tint(model.canSend ? nil : .gray.opacity(0.35))
                    .help("Send")
                    .disabled(!model.canSend)
                    .accessibilityIdentifier("send")
                }
            }
            .controlSize(.small)
        }
        .padding(10)
        .background(look.colours.prompt, in: .rect(cornerRadius: look.shape.prompt))
        .overlay { RoundedRectangle(cornerRadius: look.shape.prompt).strokeBorder(look.colours.promptBorder) }
        .dropDestination(for: URL.self) { files, _ in
            model.attach(files)
            return !files.isEmpty
        }
    }

    private var placeholder: String {
        if model.pins.list.contains(where: { !$0.line.isEmpty }) { return "Anything else? Notes can go alone." }
        return state.hasPart ? "Ask for a change…" : "Describe a part…"
    }
}
