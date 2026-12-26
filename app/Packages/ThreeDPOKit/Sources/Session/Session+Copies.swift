import Core
import Foundation

// How many of the design are printed at once. What else is printed with it is in Session+PrintWith.
// The count is the app's: the code stays one object, and
// a change to it is a change to every copy.
extension Session {
    // MARK: DesignActions

    public func setCopies(_ count: Int) { setCopies(count, as: "Change Copies") }

    public func pasteCopy() {
        guard state.canAddCopy else { return }
        setCopies(record.copies + 1, as: "Paste Copy")
    }

    /// The count is saved at once, as its own undo step, and sliced once it has been still for a
    /// moment: a stepper is pressed several times on the way to a number.
    private func setCopies(_ count: Int, as actionName: String) {
        let before = record.copies
        guard !state.parametersLocked, !isClosed, state.hasPart, package.split == nil, (1...CopyPlacement.most).contains(count), count != before else { return }
        commitTweakNow()
        putBack(copies: count)
        recordChoice(actionName, from: before, to: count) { [weak self] in self?.putBack(copies: $0) }
    }

    private func putBack(copies: Int) {
        guard record.copies != copies else { return }
        let designersBefore = state.supportsAreTheDesigners
        record.copies = copies
        state.copies = copies
        endPreview()
        showProjectPrint()
        outdateSlice()
        tellAgentCopies()
        let settingsChanged = state.supportsAreTheDesigners != designersBefore
        work.add { [self] _ in
            await prepare()
            await stopSlicing()
            sliced = nil
            sliceError = nil
            guard package.head != nil else { return rest() }
            if settingsChanged {
                // Whose supports it is printed with decides whether its overhangs are held up.
                await build(renderPreview: false, sameCode: true)
                if let built { attach(nil, to: built.hash) }
            } else {
                if let current { await placeCopies(ofSize: current.size) }
                showFigures()
            }
            rest()
        }
        sliceWhenStill()
    }

    /// Slices once what is on the bed has been left alone for a moment.
    func sliceWhenStill() {
        copiesTimer?.cancel()
        copiesTimer = Task { [weak self, pause = environment.tweakPause] in
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled, let self else { return }
            self.copiesTimer = nil
            self.work.add { [self] _ in self.startSlice() }
        }
    }

    private func tellAgentCopies() {
        record.notesForAgent.removeAll { $0.hasPrefix(AgentText.copiesPrefix) }
        tellAgent(AgentText.copies(record.copies))
    }

    // MARK: where they stand

    /// Asks where the copies of a part this size stand, before the part is shown. One copy stands
    /// where it is modeled, so nothing is asked.
    func placeCopies(ofSize size: [Double]) async {
        if package.split != nil {
            // Its pieces have beds of their own, and the copies wait. See Session+Split.
            (state.placement, state.addedPlacement, state.bedProblem) = (nil, nil, nil)
            return
        }
        if !package.added.isEmpty, let engine {
            // Told what each is printed in, because a filament that two of them share is loaded once.
            let designs = package.added
            let bed = try? await engine.place(
                state.title, copies: record.copies, size: size, filaments: built?.report?.filaments ?? [], with: designs.map(PlacedWith.init))
            guard package.added == designs else { return }
            if state.placement != bed?.own { state.placement = bed?.own }
            if state.addedPlacement != bed?.others { state.addedPlacement = bed?.others }
            if state.bedProblem != bed?.problem { state.bedProblem = bed?.problem }
            return
        }
        if state.addedPlacement != nil { state.addedPlacement = nil }
        if state.bedProblem != nil { state.bedProblem = nil }
        guard record.copies > 1, let engine else {
            if state.placement != nil { state.placement = nil }
            return
        }
        // A body without a slot of its own is printed in the first filament.
        let filaments = max(1, state.bodies.map(\.slot).max() ?? 1)
        // Without an answer only the part itself is shown, and the slicer says what is wrong.
        let placement = try? await engine.place(copies: record.copies, size: size, filaments: filaments)
        if state.placement != placement { state.placement = placement }
    }

    /// Why the copies are not sliced, in words for the status line and for the agent.
    var copiesProblem: String? {
        // A sentence of the toolkit's, which ends in a full stop that a status line does not.
        state.bedProblem.map { Words.shortened($0.hasSuffix(".") ? String($0.dropLast()) : $0) } ?? state.copiesThatFit.map { "Only \($0) of \(state.copies) copies fit on the bed" }
    }
}
