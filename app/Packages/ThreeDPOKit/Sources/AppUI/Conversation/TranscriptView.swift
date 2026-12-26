import Core
import SwiftUI

/// The conversation: what was said, what the agent did in plain words, and what it asked. The
/// iterations that came of it are listed in the sidebar.
struct TranscriptView: View {
    @Environment(\.look) private var look
    let model: WindowModel
    @State private var position = ScrollPosition()
    /// True until the reader scrolls away from the end, and again once they return to it.
    @State private var followsEnd = true
    private var state: DesignState { model.state }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: look.space.transcript) {
                let entries = TranscriptEntry.entries(of: state.transcript)
                if entries.isEmpty { EmptyConversation(model: model) }
                ForEach(entries) { entry in
                    switch entry {
                    case .item(let item):
                        TranscriptRow(model: model, item: item, isArriving: state.isTurnRunning && item.id == state.transcript.last?.id)
                    case .steps(let steps): StepsView(steps: steps)
                    case .time(_, let worked, let total): TimeWorked(worked: worked, total: total)
                    }
                }
                if model.canGoAhead { PlanCard(model: model) }
                if state.rejectedModel != nil, !state.isTurnRunning { RejectedModelCard(model: model) }
            }
            .padding(.horizontal, look.space.transcriptMargin.width).padding(.vertical, look.space.transcriptMargin.height)
        }
        .scrollPosition($position)
        // Opens at the latest entry and keeps it in view as text arrives and the pane changes size.
        .onScrollGeometryChange(for: [CGFloat].self) { [$0.contentSize.height, $0.containerSize.height] } action: { _, _ in
            if followsEnd, !state.transcript.isEmpty { position.scrollTo(edge: .bottom) }
        }
        .onScrollPhaseChange { old, new, context in
            // Only the reader's own scrolling counts, not the idle report on appearing.
            guard new == .idle, old != .idle, old != .animating else { return }
            followsEnd = context.geometry.visibleRect.maxY >= context.geometry.contentSize.height - 20
        }
        .onChange(of: state.transcript.count) {
            // Sending something is a reason to go back to the end.
            if case .user = state.transcript.last?.kind { followsEnd = true }
        }
        .accessibilityLabel("Conversation")
        .accessibilityIdentifier("transcript")
    }
}

private struct TimeWorked: View {
    @Environment(\.look) private var look
    let worked: TimeInterval
    let total: TimeInterval?

    var body: some View {
        Text(["Took \(WorkClock.words(worked))", total.map { "\(WorkClock.words($0)) of work on this design" }]
            .compactMap { $0 }.joined(separator: " · "))
            .font(look.type.detail).foregroundStyle(.secondary)
    }
}

struct TranscriptRow: View {
    @Environment(\.look) private var look
    let model: WindowModel
    let item: TranscriptItem
    /// The agent may still be adding to it.
    let isArriving: Bool

    var body: some View {
        switch item.kind {
        case .user(let text, let label, let attachments):
            VStack(alignment: .trailing, spacing: 6) {
                message(text, about: label, attachments)
                if let pinned = item.pinned { pins(pinned) }
            }
            .padding(.leading, 30)
            .frame(maxWidth: .infinity, alignment: .trailing)
        case .assistant(let text):
            AgentMessage(text: text, isArriving: isArriving)
        case .activity(let activity):
            ActivityRow(model: model, activity: activity)
        case .permission(let card):
            PermissionCardView(model: model, card: card)
        case .note(let text):
            Label(model.shown(text), systemImage: "info.circle").font(look.type.event).foregroundStyle(.secondary)
                .accessibilityLabel(model.spoken(text))
        case .error(let text):
            Problem(model.shown(text), symbol: "exclamationmark.octagon.fill").font(look.type.event).textSelection(.enabled)
                .spoken("Problem: \(model.spoken(text))")
        case .iteration:
            EmptyView()
        }
    }

    private func message(_ text: String, about label: String?, _ attachments: [String]) -> some View {
        VStack(alignment: .trailing, spacing: 4) {
            if let label { Chip(model.shown(label), symbol: "scope", isOwn: true) }
            ForEach(Array(attachments.enumerated()), id: \.offset) { Chip($0.element, symbol: "paperclip") }
            Text(text).textSelection(.enabled)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .foregroundStyle(look.colours.messageText)
                .background(look.colours.message, in: .rect(cornerRadius: look.shape.message))
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(["You: \(text)", label.map { "About: \(model.spoken($0))" }, attachments.isEmpty ? nil : "Attached: \(attachments.joined(separator: ", "))"]
            .compactMap { $0 }.joined(separator: ". "))
    }

    /// The pins that went with a message. A press shows them on the part they were put on.
    private func pins(_ pinned: PinnedRequest) -> some View {
        let canShow = model.canShowPins(of: item), isShown = model.earlierRequest?.id == item.id
        return VStack(alignment: .trailing, spacing: 4) {
            ForEach(pinned.pins) { pin in
                PinChip(number: pin.number, note: pin.note, spoken: model.spokenName(of: pin), isSent: true,
                        isSelected: isShown && model.pins.selectedSent == pin.number,
                        select: canShow ? { model.showPins(of: item, selecting: pin.number) } : nil)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Pins sent with this message")
    }
}

private struct ActivityRow: View {
    @Environment(\.look) private var look
    let model: WindowModel
    let activity: ToolActivity
    /// The engine's message for a build that did not work, which the agent's tool gave as its answer.
    private var problem: BuildProblem? {
        activity.reason?.firstMatch(of: /(?s)^(?:error: )(.*)/).map { BuildProblem(String($0.output.1)) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    Text(text).lineLimit(2)
                    if let reason { Text(reason).font(look.type.detail).lineLimit(3).textSelection(.enabled) }
                }
                .help(reason ?? text)
            } icon: {
                switch activity.state {
                case .running: ProgressView().controlSize(.mini)
                case .ok: Image(systemName: "checkmark")
                case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(look.colours.attention)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([text, problem.map { model.spoken($0.sentence) } ?? activity.reason].compactMap { $0 }.joined(separator: ". "))
            if let problem { ProblemDetails(problem: problem, words: model.shown).padding(.leading, 20) }
        }
        .font(look.type.event).foregroundStyle(.secondary)
    }

    private var reason: String? { problem.map { model.shown($0.sentence) } ?? activity.reason }

    private var text: String {
        switch activity.state {
        case .running: "\(activity.running)…"
        case .ok: activity.done
        case .failed: "\(activity.running) did not work"
        }
    }
}

private struct PermissionCardView: View {
    @Environment(\.look) private var look
    let model: WindowModel
    let card: PermissionCard
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(card.state == .pending ? "Permission needed" : "Permission", systemImage: "hand.raised.fill")
                .font(look.type.question).accessibilityAddTraits(.isHeader)
            if let headline = card.headline {
                Text(headline).font(look.type.event.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                if let reason = card.reason {
                    Text("Why: \(reason)").font(look.type.event).fixedSize(horizontal: false, vertical: true)
                }
                if let note = card.note, card.state == .pending {
                    Text(note).font(look.type.detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            // What would really run, for whoever wants to check it.
            Text(card.summary).font((card.headline == nil ? look.type.event : look.type.detail).monospaced())
                .foregroundStyle(card.headline == nil ? .primary : .secondary).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            switch card.state {
            case .pending:
                // Neither is the default button: Return belongs to the prompt, and a stray one
                // must not allow anything.
                HStack {
                    Button("Deny") { model.actions.answer(permission: card.id, with: .deny) }
                    Button("Allow") { model.actions.answer(permission: card.id, with: .allow) }
                }
            case .allowed: outcome("Allowed")
            case .denied: outcome("Denied")
            case .withdrawn: outcome("No longer needed")
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(look.colours.card, in: .rect(cornerRadius: look.shape.card))
        .overlay { RoundedRectangle(cornerRadius: look.shape.card).strokeBorder(look.colours.cardBorder) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Permission request")
    }

    private func outcome(_ text: String) -> some View {
        Text(text).font(look.type.detail).foregroundStyle(.secondary)
    }
}

/// Plan mode's question once the agent has said what it would do.
private struct PlanCard: View {
    @Environment(\.look) private var look
    let model: WindowModel
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Carry out this plan?", systemImage: "list.bullet.clipboard").font(look.type.question).accessibilityAddTraits(.isHeader)
            Text("Nothing has been changed yet. Go ahead, or reply to change the plan.")
                .font(look.type.event).foregroundStyle(.secondary)
            Button("Go Ahead") { model.goAhead() }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(look.colours.card, in: .rect(cornerRadius: look.shape.card))
        .overlay { RoundedRectangle(cornerRadius: look.shape.card).strokeBorder(look.colours.cardBorder) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Plan")
    }
}

/// A small label for something attached to a message: the selected face, or a file.
struct Chip: View {
    @Environment(\.look) private var look
    let label: String
    let symbol: String
    let spoken: String
    /// Whether it is about the selected face, whose symbol has the face's colour.
    let isOwn: Bool
    var remove: (() -> Void)?

    /// - Parameter spoken: The label to be read aloud, where that is not the same.
    init(_ label: String, symbol: String, spoken: String? = nil, isOwn: Bool = false, remove: (() -> Void)? = nil) {
        self.isOwn = isOwn
        self.label = label
        self.spoken = spoken ?? label
        self.symbol = symbol
        self.remove = remove
    }

    var body: some View {
        HStack(spacing: 4) {
            Label { Text(label) } icon: { Image(systemName: symbol).foregroundStyle(isOwn ? AnyShapeStyle(look.colours.own) : AnyShapeStyle(.primary)) }.lineLimit(1).truncationMode(.middle).accessibilityLabel(spoken)
            if let remove {
                Button("Remove \(label)", systemImage: "xmark.circle.fill", action: remove)
                    // The cross is small, so a click beside it, within the chip, counts too.
                    .labelStyle(RemoveSymbol()).buttonStyle(.plain).foregroundStyle(.secondary)
                    .accessibilityLabel("Remove \(spoken)")
            }
        }
        .font(look.type.detail)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(look.colours.chip, in: .capsule)
        .accessibilityElement(children: .contain)
    }
}

struct RemoveSymbol: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.icon.padding(.vertical, 5).padding(.leading, 5).padding(.trailing, 8).contentShape(.rect)
            .padding(.vertical, -5).padding(.leading, -5).padding(.trailing, -8)
    }
}
