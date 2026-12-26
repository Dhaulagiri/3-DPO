import Core
import SwiftUI

/// The toolbar's status: what is happening now, or the latest print figures. When the agent is
/// waiting for an answer it is a button that brings the request into view.
struct ActivityView: View {
    @Environment(\.look) private var look
    let model: WindowModel
    private var activity: Activity { model.state.activity }

    var body: some View {
        Group {
            if activity.phase == .waitingForUser {
                Button { model.showConversation() } label: { content }
                    .buttonStyle(.plain)
                    .help("Show the request")
            } else {
                content
            }
        }
        .frame(width: 300)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Status: \(activity.line(in: model.state.units))")
        .accessibilityIdentifier("activity")
    }

    private var content: some View {
        HStack(spacing: 8) {
            switch activity.phase {
            case .agentWorking, .rebuilding, .building, .slicing: ProgressView().controlSize(.small)
            case .waitingForUser: Image(systemName: "hand.raised.fill").foregroundStyle(look.colours.attention)
            case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(look.colours.failed)
            case .idle:
                if model.state.checksFailed || model.state.buildError != nil {
                    Image(systemName: "xmark.octagon.fill").foregroundStyle(look.colours.failed)
                }
            }
            Group {
                if let figures = activity.figures, activity.phase == .idle {
                    FigureLine(slice: figures, units: model.state.units)
                } else {
                    Text(activity.line(in: model.state.units)).truncationMode(.tail)
                }
            }
            .font(look.type.status).monospacedDigit().lineLimit(1)
            .minimumScaleFactor(0.75) // so that "with supports" at its end is not cut off
            if let clock = model.state.turnClock {
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    Text(WorkClock.count(clock.worked(at: timeline.date)))
                }
                .font(look.type.status).monospacedDigit().foregroundStyle(.secondary).fixedSize()
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
    }
}

/// The print's figures in cells, as a drawing's title block has them.
private struct FigureLine: View {
    let slice: SliceSummary
    let units: DisplayUnits

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(words.enumerated()), id: \.offset) { index, word in
                if index > 0 { Rectangle().fill(.secondary.opacity(0.5)).frame(width: 1, height: 14).padding(.horizontal, 10) }
                Text(word)
            }
        }
    }

    private var words: [String] {
        [slice.timeText, slice.gramsText, units.filamentLengthText(metres: slice.metres)] + [slice.copiesText, slice.hasSupports ? "with supports" : nil].compactMap(\.self)
    }
}
