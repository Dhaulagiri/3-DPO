import AppKit
import Core
import SwiftUI

/// The sidebar: every iteration, newest first. Choosing one shows it without changing the design.
struct IterationList: View {
    let model: WindowModel
    private var state: DesignState { model.state }

    var body: some View {
        List(selection: Binding(get: { state.previewing ?? state.head }, set: { if let id = $0 { model.show(id) } })) {
            Section("Iterations") {
                ForEach(Array(state.iterations.enumerated().reversed()), id: \.element.id) { index, iteration in
                    IterationRow(iteration: iteration, number: index + 1, isCurrent: iteration.id == state.head,
                                 awaitsSlice: iteration.id == state.head && model.awaitsSlice,
                                 previous: iteration.parent.flatMap { id in state.iterations.first { $0.id == id } },
                                 state: state)
                        .contextMenu { IterationMenu(model: model, iteration: iteration) }
                }
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if state.iterations.isEmpty {
                ContentUnavailableView("No Iterations", systemImage: "clock", description: Text("Each change to the part is kept here."))
            }
        }
        .accessibilityLabel("Iterations")
        .accessibilityIdentifier("iterations")
    }
}

struct IterationMenu: View {
    let model: WindowModel
    let iteration: Iteration
    var body: some View {
        Button("Show") { model.show(iteration.id) }
        Button("Restore") { model.restore(iteration.id) }.disabled(!model.canRestore(iteration.id))
        Divider()
        Button(iteration.kept ? "Stop Keeping" : "Keep") { model.actions.setKept(!iteration.kept, for: iteration.id) }
    }
}

private struct IterationRow: View {
    @Environment(\.look) private var look
    let iteration: Iteration
    let number: Int
    let isCurrent: Bool
    /// Its figures are on their way.
    let awaitsSlice: Bool
    let previous: Iteration?
    let state: DesignState
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Group {
                if state.previews[iteration.id] != nil {
                    IterationPicture(state: state, iteration: iteration.id)
                } else {
                    Rectangle().fill(.quaternary).overlay { Image(systemName: kindSymbol).foregroundStyle(.secondary) }
                }
            }
            .frame(width: 46, height: 46).clipShape(.rect(cornerRadius: look.shape.picture))
            .overlay { RoundedRectangle(cornerRadius: look.shape.picture).strokeBorder(look.colours.cardBorder) }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text("\(number)").fontWeight(.semibold).monospacedDigit()
                    if isCurrent { Text("Current") }
                    if iteration.undone { Text("Undone") }
                    if iteration.kept { Image(systemName: "bookmark.fill").accessibilityLabel("Kept") }
                    Spacer(minLength: 0)
                    CheckSymbol(iteration: iteration)
                }
                .font(.caption)
                Text(summary).font(.callout).lineLimit(2)
                Text(iteration.outcome).monospacedDigit().font(.caption).foregroundStyle(.secondary).lineLimit(2)
                if let change { Text(change).monospacedDigit().font(.caption).foregroundStyle(.secondary) }
                // The line its change will be on, so that the rows below stay where they are.
                else if awaitsChange { Text(verbatim: " ").font(.caption).accessibilityHidden(true) }
            }
            // The word says it too, so nothing is lost with full contrast.
            .opacity(iteration.undone && contrast != .increased ? 0.6 : 1)
        }
        .padding(.vertical, 2)
        .help(summary)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(["Iteration \(number)", isCurrent ? "current" : nil, iteration.undone ? "undone" : nil,
                             iteration.kept ? "kept" : nil, summary, iteration.spokenOutcome, change]
            .compactMap { $0 }.joined(separator: ", "))
    }

    /// The user's prompt, a file's name, or a change with its unit in it. None of it is the
    /// toolkit's text, so none of it is converted.
    private var summary: String { iteration.summary }

    private var change: String? {
        guard let slice = iteration.metrics?.slice, let earlier = previous?.metrics?.slice else { return nil }
        return slice.change(from: earlier) ?? "Same time and filament"
    }

    private var awaitsChange: Bool { awaitsSlice && iteration.metrics?.slice == nil && previous?.metrics?.slice != nil }

    private var kindSymbol: String {
        switch iteration.kind {
        case .agent: "text.bubble"
        case .tweak: "slider.horizontal.3"
        case .restore: "arrow.uturn.backward"
        case .imported: "square.and.arrow.down"
        }
    }
}

extension Iteration {
    /// The print figures, or why there are none.
    var outcome: String {
        guard let metrics else { return "Did not build" }
        return metrics.slice?.figuresText ?? (metrics.checks.failOnlyOnSize ? "Too big for the printer" : checksFailed ? "Checks failed" : "Not sliced")
    }

    /// The same for VoiceOver, with what only the mark beside it shows.
    var spokenOutcome: String {
        let hasWarning = !checksFailed && metrics?.checks.contains { $0.status != .ok } == true
        return outcome + (hasWarning ? ", passed with a warning" : "")
    }
}

/// An iteration's small picture, as light or as dark as what is around it. An iteration made
/// before there were two has only the light one.
struct IterationPicture: View {
    let state: DesignState
    let iteration: Iteration.ID
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let data = scheme == .dark ? state.darkPreviews[iteration] ?? state.previews[iteration] : state.previews[iteration],
           let image = NSImage(data: data) {
            Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
        }
    }
}
