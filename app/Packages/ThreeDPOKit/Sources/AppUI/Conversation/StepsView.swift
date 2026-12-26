import Core
import SwiftUI

/// The entries of a conversation, with what the agent did in a row taken together. A step that is
/// still running or did not work stays an entry of its own, with its reason.
enum TranscriptEntry: Identifiable {
    case item(TranscriptItem)
    case steps([Step])
    /// How long a turn took, after its last entry. `total` is the time of every turn so far, given
    /// with the latest one when there has been more than one.
    case time(after: UUID, worked: TimeInterval, total: TimeInterval?)

    struct Step: Identifiable {
        let id: UUID
        let activity: ToolActivity
    }

    struct ID: Hashable {
        let item: UUID
        var isTime = false
    }

    var id: ID {
        switch self {
        case .item(let item): ID(item: item.id)
        case .steps(let steps): ID(item: steps[0].id)
        case .time(let item, _, _): ID(item: item, isTime: true)
        }
    }

    static func entries(of items: [TranscriptItem]) -> [TranscriptEntry] {
        var entries: [TranscriptEntry] = []
        var total: TimeInterval = 0, turns = 0, latest: Int?
        for item in items {
            append(item, to: &entries)
            // A turn stopped before it began has nothing worth saying.
            guard let worked = item.worked, worked >= 1 else { continue }
            total += worked
            turns += 1
            latest = entries.count
            entries.append(.time(after: item.id, worked: worked, total: nil))
        }
        if turns > 1, let latest, case .time(let item, let worked, _) = entries[latest] {
            entries[latest] = .time(after: item, worked: worked, total: total)
        }
        return entries
    }

    private static func append(_ item: TranscriptItem, to entries: inout [TranscriptEntry]) {
        // The sidebar lists the iterations, so they are not shown a second time here.
        if case .iteration = item.kind { return }
        guard case .activity(let activity) = item.kind, activity.state == .ok else { return entries.append(.item(item)) }
        let step = Step(id: item.id, activity: activity)
        if case .steps(let before)? = entries.last {
            entries[entries.count - 1] = .steps(before + [step])
        } else {
            entries.append(.steps([step]))
        }
    }
}

/// What the agent did, one line for each step, on a line with marks as a ruler has them.
struct StepsView: View {
    let steps: [TranscriptEntry.Step]
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(steps) { step in
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Rectangle().fill(.secondary).frame(width: 7, height: 1.5).offset(y: -4).accessibilityHidden(true)
                    Text(step.activity.done)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.vertical, 2)
        .overlay(alignment: .leading) { Rectangle().fill(.secondary).frame(width: 1.5).accessibilityHidden(true) }
        .font(look.type.event).foregroundStyle(.secondary)
        .padding(.leading, 2)
    }
}
