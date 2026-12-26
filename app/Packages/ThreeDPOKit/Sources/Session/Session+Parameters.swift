import Core
import DesignDocument
import Foundation

extension Session {
    // MARK: DesignActions

    /// The part follows the control at once, from a rebuild that touches no file. Once the
    /// control has been still for a moment the value is written into the code, built and checked
    /// like any other change, and becomes one iteration.
    public func setParameter(_ name: String, to value: ParameterValue) {
        guard !state.parametersLocked, !isClosed, engine != nil, let parameter = state.parameters.first(where: { $0.name == name }) else {
            return
        }
        guard state.value(of: parameter) != value else { return }
        state.pendingValues[name] = value == parameter.value ? nil : value
        withdrawPrintFile()
        if state.failedValue?.parameter == name { state.failedValue = nil }
        lastChangedParameter = name
        liveGeneration += 1
        let generation = liveGeneration
        commitTimer?.cancel()
        commitTimer = Task { [weak self, pause = environment.tweakPause] in
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled, let self else { return }
            self.commitTimer = nil
            self.queueCommit()
        }
        work.add { [self] _ in await liveRebuild(generation) }
    }

    // MARK: following the control

    private func liveRebuild(_ generation: Int) async {
        // A control that is being dragged asks faster than the part can be built: only the
        // newest value is worth building.
        guard generation == liveGeneration, let engine, !state.isTurnRunning else { return }
        let values = state.pendingValues
        guard !values.isEmpty else {
            // Back at the values in the code.
            state.failedValue = nil
            state.colourCost = built?.report?.colourCost
            if let current { await placeCopies(of: current.mesh, size: current.size) }
            if state.previewing == nil, let current {
                state.mesh = current.mesh
                state.size = current.size
            }
            showFigures()
            return rest()
        }
        state.activity = Activity(.rebuilding, "Rebuilding…")
        do {
            switch try await engine.liveRebuild(overrides: values) {
            case .built(let live):
                state.failedValue = nil
                state.sliceIsCurrent = false
                state.colourCost = live.colourCost
                await placeCopies(of: live.mesh, size: live.size)
                if state.previewing == nil {
                    state.mesh = live.mesh
                    state.size = live.size
                }
                // The face numbers are this rebuild's, so the selected face is found in it.
                if state.selection?.face != nil { await refindSelection(sameCode: true, partSize: live.size) }
            case .doesNotBuild(let failure):
                // The last part that did build stays on screen.
                if let name = lastChangedParameter, let value = values[name] {
                    state.failedValue = FailedValue(parameter: name, value: value, message: Words.shortened(failure.message))
                }
            }
        } catch {
            return engineFailed(error)
        }
        rest()
    }

    // MARK: making it an iteration

    /// Makes the pending values an iteration now, without waiting for the pause to end: before
    /// anything else that changes the design. A choice of colour that is waiting is saved as well.
    func commitTweakNow() {
        commitColoursNow()
        guard commitTimer != nil else { return }
        commitTimer?.cancel()
        commitTimer = nil
        queueCommit()
    }

    private func queueCommit() {
        work.add { [self] ticket in await commitTweak(ticket) }
    }

    /// Writes the pending values into the code and records the result. A value that does not
    /// build is not written: it stays in its control with the reason beside it.
    private func commitTweak(_ ticket: SerialWork.Ticket) async {
        guard let engine, ticket.isCurrent else { return }
        let failed = state.failedValue
        var values = state.pendingValues
        if let failed { values[failed.parameter] = nil }
        let changed = state.parameters.filter { values[$0.name] != nil }
        guard !changed.isEmpty else { return rest() }

        let codeBefore = folder.code()
        do {
            try await engine.apply(overrides: values)
        } catch {
            return engineFailed(error)
        }
        state.pendingValues = failed.map { [$0.parameter: $0.value] } ?? [:]
        let tweakedBefore = record.tweaked
        record.tweaked = true
        guard case .built = await build(renderPreview: false, sameCode: true) else {
            // It built while the control moved and does not now. The code goes back to what was
            // last recorded, and so does the part.
            if let codeBefore { try? folder.write(code: codeBefore) }
            record.tweaked = tweakedBefore
            let message = state.buildError ?? "The part did not build."
            await build(renderPreview: false, sameCode: true)
            if let first = changed.first, let value = values[first.name] {
                state.pendingValues[first.name] = value
                state.failedValue = FailedValue(parameter: first.name, value: value, message: message)
            }
            return rest()
        }
        if let failed { state.failedValue = failed }

        let summary = changed.map { Words.change($0, to: values[$0.name] ?? $0.value, in: state.units) }.joined(separator: ", ")
        guard await recordIteration(kind: .tweak, summary: summary, actionName: Words.changeAction(changed.map(\.name)), ticket: ticket) else { return }
        let told = changed.map { "\($0.name) from \(AgentText.value($0.value)) to \(AgentText.value(values[$0.name] ?? $0.value))" }
        tellAgent("The user changed \(told.joined(separator: ", ")) with the app’s controls, and the code has the new value\(told.count == 1 ? "" : "s").")
        startSlice()
    }
}
