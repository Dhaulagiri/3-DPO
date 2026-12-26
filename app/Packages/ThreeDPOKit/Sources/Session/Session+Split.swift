import Core
import DesignDocument
import Foundation

/// The pieces of the last build, and what has been sliced of them. Each bed's file is the app's own copy.
struct Pieces {
    /// What they were cut from, and how: `Built.hash`, `Session.sliceGeneration` and the choice.
    var hash: String
    var generation: Int
    var choice: SplitChoice
    var layout: SplitLayout
    /// `WorkingFolder.piecesHash` as the toolkit left them.
    var exported: String
    var beds: [Int: SliceResult] = [:]
}

// An object cut into pieces that print separately and go back together with loose pegs.
//
// The design stays the whole object, for the agent as for everything here. Where it is cut is a choice
// kept beside the code, in the document. The cuts are always numbers, also those 3-DPO chose: they are
// made again after every build, and never move by themselves. When a changed object cannot be cut like
// that any more, the user is told, and nothing is cut elsewhere until they say so.
//
// The pieces can take several beds, and each bed is a print file of its own. So there is no
// `state.printFile` meanwhile, and copies, other designs and a designer's own settings wait until the
// object is printed in one piece again: each of them says where things stand on one bed.
extension Session {
    // MARK: DesignActions

    public func changeSplit(_ change: SplitChange) {
        guard state.canSplit, !isClosed else { return }
        let before = package.split
        func changed(_ name: String, _ make: (inout [SplitCut]) -> Void) {
            guard var choice = before else { return }
            make(&choice.cuts)
            choice = SplitChoice(cuts: choice.cuts, pegs: choice.pegs)
            if choice.isPossible { self.change(to: choice, as: name) }
        }
        switch change {
        case .chooseCuts:
            guard !state.isSplitting else { return }
            commitTweakNow()
            state.splitProblem = nil
            state.isSplitting = true
            work.add { [self] ticket in await chooseCuts(ticket) }
        case .move(let index, let place):
            changed("Move Cut") { if $0.indices.contains(index) { $0[index].at = place } }
        case .add(let side):
            guard let cut = state.splitLayout?.placeForCut(along: side) else { return }
            changed("Add Cut") { $0.append(cut) }
        case .remove(let index):
            changed("Remove Cut") { if $0.indices.contains(index) { $0.remove(at: index) } }
        case .pegs(let fit):
            guard let before else { return }
            self.change(to: SplitChoice(cuts: before.cuts, pegs: fit), as: "Change Peg Fit")
        case .stop:
            self.change(to: nil, as: "Print in One Piece")
        }
    }

    // MARK: the choice

    /// Runs inside a job.
    private func chooseCuts(_ ticket: SerialWork.Ticket) async {
        defer {
            state.isSplitting = false
            rest()
        }
        await prepare()
        guard ticket.isCurrent, let engine, built?.report != nil else { return }
        await stopSlicing()
        state.activity = Activity(.building, "Choosing where to cut…")
        let before = package.split
        do {
            let layout = try await engine.split(cuts: nil, pegs: before?.pegs ?? .normal)
            guard ticket.isCurrent, !isClosed else { return pieces = nil }
            let choice = SplitChoice(cuts: layout.cuts, pegs: before?.pegs ?? .normal)
            if choice == before {
                keep(layout, of: choice)
                return sliceWhenStill()
            }
            change(to: choice, as: before == nil ? "Split into Pieces" : "Choose New Cuts", madeOf: layout)
        } catch {
            // Whatever was there of the pieces before is gone.
            pieces = nil
            guard !(error is CancellationError) else { return }
            let reason = Words.shortened(Words.reason(error.localizedDescription))
            guard before != nil else { return state.splitProblem = reason }
            // The cuts there were stay, if they can.
            await cutIntoPieces()
            showFigures()
            if state.splitProblem == nil { log(.note("New cuts could not be chosen, so the cuts are as they were. \(reason)")) }
            sliceWhenStill()
        }
    }

    /// Each change is saved at once, as its own undo step, and sliced once the cuts have been left
    /// alone for a moment.
    ///
    /// - Parameter layout: The pieces, if they have been made already.
    private func change(to choice: SplitChoice?, as actionName: String, madeOf layout: SplitLayout? = nil) {
        let before = package.split
        guard choice != before else { return }
        commitTweakNow()
        putBack(split: choice)
        if let choice, let layout { keep(layout, of: choice) }
        recordChoice(actionName, from: before, to: choice) { [weak self] in self?.putBack(split: $0) }
    }

    private func putBack(split choice: SplitChoice?) {
        guard package.split != choice else { return }
        let designersBefore = state.supportsAreTheDesigners
        package.setSplit(choice)
        state.split = choice
        state.splitProblem = nil
        endPreview()
        showProjectPrint()
        outdateSlice()
        sliced = nil
        tellAgentSplit()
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
            } else {
                await cutIntoPieces()
                if let current { await placeCopies(ofSize: current.size) }
                showFigures()
            }
            // Whether it fits the printer is another question than before.
            if let built { attach(nil, to: built.hash) }
            rest()
        }
        sliceWhenStill()
    }

    private func tellAgentSplit() {
        record.notesForAgent.removeAll { $0.hasPrefix(AgentText.splitPrefix) }
        tellAgent(AgentText.split(package.split))
    }

    // MARK: the pieces

    /// Whether the pieces are those of the last build, cut as it is asked for now.
    private var piecesAreCurrent: Bool {
        guard let pieces else { return false }
        return pieces.hash == built?.hash && pieces.generation == sliceGeneration && pieces.choice == package.split
    }

    private func keep(_ layout: SplitLayout, of choice: SplitChoice) {
        guard let built else { return }
        pieces = Pieces(hash: built.hash, generation: sliceGeneration, choice: choice, layout: layout, exported: folder.piecesHash())
        state.splitLayout = layout
        state.splitProblem = layout.problem
        state.checks = shownChecks
    }

    /// The part is about to be another one, or not to be cut.
    func dropPieces() {
        pieces = nil
        if state.splitLayout != nil { state.splitLayout = nil }
        if state.splitProblem != nil { state.splitProblem = nil }
    }

    /// Cuts the last build where the document says, unless that has been done. Runs inside a job, after
    /// the build. The object itself stays as it is, and on screen.
    func cutIntoPieces() async {
        defer { state.checks = shownChecks }
        guard let choice = package.split, let engine, let report = built?.report else { return dropPieces() }
        // What is wrong with the object would be wrong with its pieces.
        guard !report.checksFailed || report.checks.failOnlyOnSize else { return dropPieces() }
        if piecesAreCurrent, pieces?.exported == folder.piecesHash() { return }
        dropPieces()
        state.isSplitting = true
        defer { state.isSplitting = false }
        state.activity = Activity(state.isTurnRunning ? .agentWorking : .building, "Cutting into pieces…")
        do {
            keep(try await engine.split(cuts: choice.cuts, pegs: choice.pegs), of: choice)
        } catch {
            if !(error is CancellationError) { state.splitProblem = Words.shortened(Words.reason(error.localizedDescription)) }
        }
    }

    /// The checks of the last build. For an object in pieces it is the pieces that have to fit the printer.
    var shownChecks: [Check] {
        var checks = built?.report?.checks ?? []
        guard package.split != nil, !checks.contains(where: { $0.status == .fail && $0.name != Check.fitsPrinter }),
              let index = checks.firstIndex(where: { $0.name == Check.fitsPrinter }) else { return checks }
        if let problem = state.splitProblem {
            checks[index].status = .fail
            checks[index].detail = problem
        } else if let layout = state.splitLayout {
            checks[index].status = .ok
            checks[index].detail = "in \(layout.pieces.count) pieces, and each of them fits"
        }
        return checks
    }

    // MARK: slicing them

    /// Slices the beds that have not been sliced, one after the other. What `startSlice` does for an
    /// object in one piece.
    func sliceBeds() {
        guard slicing == nil, let engine, let report = built?.report, state.splitProblem == nil, !report.checksFailed || report.checks.failOnlyOnSize else { return rest() }
        guard piecesAreCurrent, let pieces else {
            // Something they are sliced with was changed, though perhaps back again.
            work.add { [self] _ in
                await cutIntoPieces()
                showFigures()
                if piecesAreCurrent { sliceBeds() } else { rest() }
            }
            return
        }
        guard !state.checksFailed else { return rest() }
        let missing = (1...pieces.layout.beds).filter { pieces.beds[$0] == nil }
        guard !missing.isEmpty else { return rest() }
        sliceError = nil
        slicing = Task { [weak self] in
            for bed in missing {
                self?.saySlicing(bed, of: pieces.layout.beds)
                let outcome: Result<SliceResult, any Error>
                do {
                    outcome = .success(try await engine.slice(SliceRequest(source: .bed(bed))))
                } catch {
                    outcome = .failure(error)
                }
                guard let self, !Task.isCancelled, keep(outcome, ofBed: bed) else { break }
            }
            guard let self else { return }
            slicing = nil
            showFigures()
            rest()
        }
    }

    private func saySlicing(_ bed: Int, of beds: Int) {
        state.activity = Activity(state.isTurnRunning ? .agentWorking : .slicing, beds == 1 ? "Slicing for the printer…" : "Slicing bed \(bed) of \(beds)…")
    }

    /// Says whether to go on with the next bed.
    private func keep(_ outcome: Result<SliceResult, any Error>, ofBed bed: Int) -> Bool {
        guard piecesAreCurrent else { return false }
        do {
            var result = try outcome.get()
            // At once, as in `sliceEnded`: the file in the design's folder is never looked at again.
            result.file = try folder.keep(printFile: result.file)
            pieces?.beds[bed] = result
        } catch {
            if !(error is CancellationError) { sliceFailed("bed \(bed): \(error.localizedDescription)") }
            return false
        }
        if !state.isTurnRunning { offerBedPrints() }
        if let total = totalOfBeds, let built { attach(total, to: built.hash) }
        return true
    }

    /// The figures of all the beds together, once every one of them has been sliced.
    var totalOfBeds: SliceSummary? {
        guard piecesAreCurrent, let pieces, pieces.beds.count == pieces.layout.beds else { return nil }
        return SliceSummary.total(of: pieces.beds.sorted { $0.key < $1.key }.map(\.value.summary))
    }

    /// What `offerPrintFile` does for an object in one piece: each bed that has been sliced can be sent.
    func offerBedPrints() {
        guard piecesAreCurrent, let pieces, state.pendingValues.isEmpty || state.failedValue != nil, colourChange == nil else { return }
        let beds = pieces.layout.beds
        let prints = pieces.beds.sorted { $0.key < $1.key }.map { bed, result in
            BedPrint(bed: bed, file: PrintFile(file: result.file, name: beds == 1 ? state.title : "\(state.title), Bed \(bed) of \(beds)", summary: result.summary))
        }
        if state.bedPrints != prints { state.bedPrints = prints }
    }
}
