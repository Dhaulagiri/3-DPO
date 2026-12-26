import Core
import DesignDocument
import Foundation

extension Session {
    // MARK: DesignActions

    public func goBack() {
        guard package.iterationBeforeHead != nil else { return }
        goBack { $0.iterationBeforeHead }
    }

    public func restore(_ iteration: Iteration.ID) {
        guard iteration != package.head, package.iteration(iteration) != nil else { return }
        goBack { package in
            // Asked for twice, it is there already.
            let head = package.head.flatMap(package.iteration)
            return head?.id == iteration || head?.restoredFrom == iteration ? nil : iteration
        }
    }

    /// Which iteration to go back to is settled when it is this job's turn: what was waiting
    /// before it, an earlier press of the same button included, has moved the design by then.
    private func goBack(to target: @escaping @MainActor (DesignPackage) -> Iteration.ID?) {
        guard !state.isTurnRunning else { return }
        commitTweakNow()
        withdrawPrintFile()
        work.add { [self] ticket in
            await prepare()
            endPreview()
            guard let iteration = target(package), restoreIteration(iteration, ticket: ticket) else { return }
            await adoptHead()
        }
    }

    public func preview(_ iteration: Iteration.ID?) {
        guard let iteration, iteration != package.head, let record = package.iteration(iteration), !isClosed else {
            return endPreview()
        }
        guard state.previewing != iteration else { return }
        // The part on screen is not the one the file is of.
        withdrawPrintFile()
        // The part behind the preview should be the one with the values the controls show.
        commitTweakNow()
        if state.previewing == nil {
            selectionBeforePreview = state.selection
            state.selection = nil
        }
        state.previewing = iteration
        showSelectionParameters()
        if let data = package.cachedFile(PackageLayout.Cached.mesh, of: iteration), let mesh = try? ViewportMesh(data: data),
           let size = record.metrics?.size {
            state.mesh = mesh
            state.size = size
        } else {
            rebuildForPreview(iteration)
        }
    }

    public func setKept(_ kept: Bool, for iteration: Iteration.ID) {
        package.setKept(kept, for: iteration)
    }

    // MARK: looking at an earlier iteration

    /// Returns to the current part.
    func endPreview() {
        guard state.previewing != nil else { return }
        state.previewing = nil
        earlierBuild?.cancel()
        earlierBuild = nil
        state.mesh = current?.mesh
        state.size = current?.size
        state.selection = selectionBeforePreview
        selectionBeforePreview = nil
        showSelectionParameters()
        // The part behind it is on screen again, and so is its file.
        offerPrintFile()
        if state.activity.phase == .building, work.isIdle { rest() }
    }

    /// An old iteration keeps its code and its figures and not its 3D data, so its part is built
    /// again to be looked at. That happens beside the design, in a folder and an engine of its
    /// own, and nothing of it is kept: looking at an iteration does not change the document.
    private func rebuildForPreview(_ iteration: Iteration.ID) {
        guard let code = package.code(of: iteration) else { return }
        let number = package.number(of: iteration) ?? 0
        let before = earlierBuild
        before?.cancel()
        state.activity = Activity(.building, "Rebuilding iteration \(number) to show it…")
        earlierBuildsRunning += 1
        earlierBuild = Task(priority: .utility) { [weak self] in
            await before?.value
            guard let self else { return }
            defer { self.earlierBuildsRunning -= 1 }
            guard !Task.isCancelled, self.state.previewing == iteration, !self.isClosed else { return }
            let location = DesignLocation(workingFolder: self.earlierFolder, name: self.folder.design.name)
            let earlier = WorkingFolder(design: location)
            do {
                try earlier.prepare(code: code, printerSettings: self.printerSettings(), instructions: "", guides: [:], sources: self.sourceFiles())
            } catch {
                return self.fail("Iteration \(number) could not be rebuilt: \(error.localizedDescription)", status: "Iteration \(number) could not be shown")
            }
            if self.earlierEngine == nil { self.earlierEngine = self.environment.makeEngine(location) }
            let result = try? await self.earlierEngine?.fullBuild(BuildOptions())
            guard !Task.isCancelled, self.state.previewing == iteration else { return }
            if case .built(let report) = result {
                self.state.mesh = report.mesh
                self.state.size = report.size
                if self.work.isIdle { self.rest() }
            } else {
                self.fail("Iteration \(number) no longer builds, so it cannot be shown.", status: "Iteration \(number) could not be shown")
            }
        }
    }

    // MARK: the head moved

    /// Undo or Redo moved the design to another iteration.
    func headMoved() {
        withdrawPrintFile()
        commitTimer?.cancel()
        commitTimer = nil
        work.add { [self] _ in
            await prepare()
            endPreview()
            await adoptHead()
        }
    }

    /// The state of an old version of the file, from the Versions browser, comes back as a step
    /// on top: the history only grows.
    ///
    /// The step is added at once, not behind whatever the design is doing: by now the file on
    /// disk has been replaced, and the document must know that before it is next saved.
    public func restoreVersion(_ version: DesignPackage) {
        commitColoursNow()
        commitTimer?.cancel()
        commitTimer = nil
        if state.isTurnRunning { stop() }
        withdrawPrintFile()
        addRestoredVersion(version)
        work.add { [self] _ in
            await prepare()
            endPreview()
            await adoptHead()
        }
    }

    /// Brings the working folder, the engine and the window to the iteration the document is at:
    /// after going back, after undo and redo, and when a document opens. Runs inside a job.
    ///
    /// What the iteration recorded is shown at once. The build that follows is for the engine,
    /// which answers questions about a face only for a part it has built, and it brings back the
    /// parameters. It records nothing.
    func adoptHead(tellingAgent: Bool = true) async {
        guard isPrepared else { return }
        await stopSlicing()
        state.pendingValues = [:]
        state.failedValue = nil
        sliceError = nil
        guard let head = package.head.flatMap(package.iteration) else {
            // Before the first iteration: there is no part yet.
            try? folder.write(code: package.code)
            (built, sliced, current, parameterEffects) = (nil, nil, nil, [])
            dropPieces()
            state.mesh = nil
            state.faces = []
            state.bodies = []
            state.colourCost = nil
            state.size = nil
            state.parameters = []
            state.checks = []
            state.buildError = nil
            state.sliceSummary = nil
            state.sliceIsCurrent = false
            withdrawPrintFile()
            state.measurement = nil
            state.selection = nil
            showSelectionParameters()
            return rest()
        }
        if pieces?.hash != head.codeHash { dropPieces() }
        do {
            try folder.write(code: package.code)
        } catch {
            return fail("The design could not be written to its working folder: \(error.localizedDescription)", status: "The design could not be opened")
        }
        record.tweaked = isTweaked(head.id)
        if tellingAgent, agent != nil || !record.agentSessions.isEmpty {
            // Only where the design ended up matters to the agent, not each step on the way.
            record.notesForAgent.removeAll { $0.hasPrefix(AgentText.movedPrefix) }
            tellAgent(AgentText.moved(to: package.number(of: head.id) ?? 0, path: "designs/\(folder.design.name)/part.py"))
        }

        if let data = package.cachedFile(PackageLayout.Cached.mesh, of: head.id), let mesh = try? ViewportMesh(data: data), let metrics = head.metrics {
            await placeCopies(ofSize: metrics.size)
            show(mesh, size: metrics.size)
            state.checks = metrics.checks
            state.buildError = nil
        }
        // Kept on screen as old figures if they are for another printer.
        state.sliceSummary = head.metrics?.slice
        state.sliceIsCurrent = figures(of: head) != nil

        guard case .built(let report) = await build(renderPreview: false) else { return rest() }
        if package.head == head.id { await refreshColours() }
        if package.cachedFile(PackageLayout.Cached.mesh, of: head.id) == nil, package.head == head.id {
            // Its 3D data had been dropped, or the cache was deleted. It is the head again, so it keeps them.
            package.attach(cachedFiles: cachedFiles(report), to: head.id)
        }
        // Its figures may be known, but the print file is made again.
        startSlice()
    }

    /// Whether the user has changed a parameter since an agent last wrote this iteration's code.
    private func isTweaked(_ id: Iteration.ID) -> Bool {
        var next: Iteration.ID? = id
        var seen: Set<Iteration.ID> = []
        while let id = next, seen.insert(id).inserted, let iteration = package.iteration(id) {
            switch iteration.kind {
            case .tweak: return true
            case .agent, .imported: return false
            case .restore: next = iteration.restoredFrom ?? iteration.parent
            }
        }
        return false
    }
}
