import AppKit
import Core

/// Works out what VoiceOver should say on its own when the design changes: what someone looking
/// at the window would notice without having moved to it. Progress along the way is not said; it
/// is in the status for whoever asks.
@MainActor
struct Announcer {
    struct Announcement: Equatable {
        var text: String
        /// Said at once, over anything else.
        var isUrgent = false
    }

    private struct Seen: Equatable {
        var isTurnRunning: Bool
        var permission: String?
        var activity: Activity
        var selection: String?
        var copies: Int
        /// What else is on the bed, and why something was not added to it.
        var added: [String]
        var addProblem: String?
        var isMakingFitTest: Bool
        /// What an object in pieces comes to, and why it cannot be cut.
        var isSplit: Bool
        var pieces: String?
        var splitProblem: String?
    }

    private var seen: Seen?

    /// What has happened since the last call. The first has nothing to compare with.
    mutating func news(in model: WindowModel) -> [Announcement] {
        let state = model.state
        let now = Seen(isTurnRunning: state.isTurnRunning, permission: model.pendingPermission?.id, activity: state.activity,
                       selection: state.selection.map(model.spokenName), copies: state.copies,
                       added: state.added.map(\.countText), addProblem: state.addProblem, isMakingFitTest: state.isMakingFitTest,
                       isSplit: state.split != nil, pieces: state.splitLayout.map { "Cut into \($0.pieces.count) pieces, on \($0.beds) \($0.beds == 1 ? "bed" : "beds")" },
                       splitProblem: state.splitProblem)
        defer { seen = now }
        guard let before = seen, now != before else { return [] }
        var news: [Announcement] = []
        if let card = model.pendingPermission, card.id != before.permission {
            news.append(Announcement(text: "\(state.agent.displayName) is asking for permission: \(card.question)", isUrgent: true))
        }
        if before.isTurnRunning, !now.isTurnRunning {
            news.append(Announcement(text: "\(state.agent.displayName) has finished."))
        }
        if now.copies != before.copies {
            news.append(Announcement(text: now.copies == 1 ? "1 copy" : "\(now.copies) copies"))
        }
        if now.added != before.added {
            news.append(Announcement(text: now.added.isEmpty ? "Nothing else is printed with this design" : "Printed with this design: \(now.added.formatted(.list(type: .and)))"))
        }
        if let problem = now.addProblem, problem != before.addProblem {
            news.append(Announcement(text: "Not added. \(problem)"))
        }
        if let pieces = now.pieces, pieces != before.pieces { news.append(Announcement(text: pieces)) }
        if before.isSplit, !now.isSplit { news.append(Announcement(text: "Printed in one piece")) }
        if let problem = now.splitProblem, problem != before.splitProblem { news.append(Announcement(text: model.spoken(problem))) }
        if before.isMakingFitTest, !now.isMakingFitTest {
            if state.fitTest != nil {
                news.append(Announcement(text: "The fit test piece is ready."))
            } else if state.fitTestProblem != nil {
                news.append(Announcement(text: "The fit test piece could not be made."))
            }
        }
        if now.activity != before.activity {
            switch now.activity.phase {
            case .failed: news.append(Announcement(text: now.activity.text))
            case .idle where now.activity.figures != nil:
                news.append(Announcement(text: now.activity.line(in: state.units).replacing(" · ", with: ", ")))
            default: break
            }
        }
        if let selection = now.selection, selection != before.selection {
            news.append(Announcement(text: "Selected: \(selection)"))
        }
        return news
    }
}
