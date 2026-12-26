import Core
import DesignDocument
import Foundation

extension Session {
    /// Makes a ready-made design the first iteration of this one. No agent has a part in it. It is
    /// recorded as a change made with the app's controls: a kind of its own would keep version
    /// 0.1.0 from opening the document.
    public func openStarter(_ id: StarterDesign.ID) {
        guard let starter = state.starters.first(where: { $0.id == id }), !isClosed, !state.isTurnRunning,
              package.head == nil, state.activity.phase != .building else { return }
        // At once: the geometry engine of a new window may still be starting.
        state.activity = Activity(.building, "Opening \(starter.name)…")
        work.add { [self] ticket in
            await prepare()
            guard isPrepared, ticket.isCurrent, package.head == nil else { return rest() }
            do {
                try folder.write(code: starter.code)
            } catch {
                return fail("\(starter.name) could not be opened: \(error.localizedDescription)", status: "The design could not be opened")
            }
            record.tweaked = false
            guard case .built = await build(renderPreview: false, showingWhole: true) else {
                let reason = state.buildError
                try? folder.write(code: package.code)
                // There is no part of the user's own for this to be the error of.
                state.buildError = nil
                state.parameters = []
                // Without a reason the engine itself failed, which has been said.
                if let reason { fail("\(starter.name) could not be opened: \(reason)", status: "The design could not be opened") }
                return
            }
            let isUnnamed = package.history.isEmpty && !package.transcript.contains(where: \.isFromUser)
            guard await recordIteration(kind: .tweak, summary: starter.name, actionName: "Start from \(starter.name)", ticket: ticket) else { return }
            if isUnnamed { onTitleSuggested?(starter.name) }
            log(.note("Started from a ready-made design: \(starter.name). Change its sizes in the Design tab, or ask for a change here."))
            tellAgent("The user started this design from one of the app’s ready-made designs, “\(starter.name)”. Its code is in designs/\(folder.design.name)/part.py. Read it before you change anything.")
            startSlice()
        }
    }
}
