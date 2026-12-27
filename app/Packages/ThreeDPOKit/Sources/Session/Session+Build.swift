import Core
import DesignDocument
import Foundation

/// The last full build, and the code it was a build of. `report` is `nil` if it did not build.
struct Built {
    var hash: String
    var report: BuildReport?
    /// `WorkingFolder.exportedHash` as the build left it.
    var exported: String?
}

/// The last slice, and the code it was a slice of. Its file is the app's own copy.
struct Sliced {
    var hash: String
    var result: SliceResult
}

/// The app's tools as an agent calls them: through the relay for a live agent, directly for a
/// scripted one.
struct SessionTools: AgentToolHandler {
    /// The answer to a call that comes, or is still waiting, when the design has been closed.
    static let closed = ToolResult(isError: true, text: "This design has been closed.")
    /// The answer to a call that comes, or was still waiting, after the user went back to another
    /// version during the turn. What the turn wrote is not recorded, so nothing more is done for it.
    static let restored = ToolResult(
        isError: true, text: "The user went back to an earlier version during this turn, so nothing was done. Stop and tell them.")

    var run: @Sendable (String, JSONValue) async -> ToolResult

    func call(tool: String, arguments: JSONValue) async -> ToolResult { await run(tool, arguments) }
}

extension Session {
    // MARK: building

    /// Builds the code in the working folder and shows the result. Runs inside a job.
    ///
    /// A design that does not build is a result, not a failure of the engine: the last good part
    /// stays on screen and the error is shown beside it. `nil` means the engine itself failed,
    /// which has then been reported.
    ///
    /// - Parameter sameCode: Only numbers have changed since the last build, so every face is
    ///   still there, if moved. See `refindSelection`.
    /// - Parameter asImported: The code is a plate of an imported model as it came, not yet
    ///   recorded as an iteration.
    @discardableResult
    func build(renderPreview: Bool, sameCode: Bool = false, showingWhole: Bool = false, asImported: Bool = false) async -> FullBuild? {
        guard let engine else { return nil }
        // A build rewrites the file a slice is reading.
        await stopSlicing()
        let hash = WorkingFolder.hash(folder.code() ?? "")
        // Before the build, which may fail in a way that leaves the old part on screen.
        if built?.hash != hash {
            withdrawPrintFile()
            dropPieces()
            state.measurement = nil
        }
        state.activity = Activity(state.isTurnRunning ? .agentWorking : .building, "Building…")
        let result: FullBuild
        do {
            let options = BuildOptions(
                renderPreview: renderPreview, tweaked: record.tweaked, designersProject: designersProject(for: hash, asImported: asImported))
            result = try await engine.fullBuild(options)
        } catch {
            engineFailed(error)
            return nil
        }
        switch result {
        case .built(let report):
            built = Built(hash: hash, report: report, exported: folder.exportedHash())
            parameterEffects = report.parameterEffects
            state.faces = report.faces
            state.bodies = report.bodies
            state.colourCost = report.colourCost
            state.qualities = report.qualities
            await placeCopies(ofSize: report.size)
            show(report.mesh, size: report.size, whole: showingWhole)
            state.buildError = nil
            state.failedValue = nil
            // Shows the checks too, once there are pieces: until then an object that is cut because
            // it is too big would be said to fail.
            await cutIntoPieces()
        case .failed(let failure):
            built = Built(hash: hash, report: nil)
            parameterEffects = []
            state.checks = []
            state.buildError = failure.message
        }
        showFigures()
        if let list = try? await engine.parameters() { state.parameters = list.parameters }
        if case .built = result { await refindSelection(sameCode: sameCode) }
        return result
    }

    /// Puts a part on screen as the current one. While an earlier iteration is being looked at
    /// it stays behind it.
    /// - Parameter whole: The mesh is a new shape, to be shown whole: see `DesignState.meshShownWhole`.
    func show(_ mesh: ViewportMesh, size: [Double], whole: Bool = false) {
        current = (mesh, size)
        guard state.previewing == nil else { return }
        if whole { state.meshShownWhole = mesh }
        state.mesh = mesh
        state.size = size
    }

    /// Shows the print figures that belong to this code, if they are known: from a slice just
    /// made, or from the record of the iteration the design is at.
    func showFigures() {
        // The figures of one bed are not those of an object that takes several.
        if package.split != nil {
            let total = totalOfBeds
            if let total { state.sliceSummary = total }
            state.sliceIsCurrent = total != nil
            return
        }
        let hash = built?.hash
        var known = sliced?.hash == hash ? sliced?.result.summary : nil
        if known == nil, let head = state.headIteration, head.codeHash == hash { known = figures(of: head) }
        if let known { state.sliceSummary = known }
        state.sliceIsCurrent = known != nil
    }

    func engineFailed(_ error: any Error) {
        if error is CancellationError { return }
        fail(error.localizedDescription, status: "The geometry engine could not do that")
    }

    // MARK: slicing

    /// Slices the last build, unless that has been done or its checks failed. The slice runs
    /// beside the queue, so that a parameter control stays quick while it does, and anything
    /// that builds stops it first.
    func startSlice() {
        guard slicing == nil else { return }
        showProjectPrint()
        showFitTest()
        if package.split != nil { return sliceBeds() }
        // Fewer than were asked for are never sliced in their place.
        guard !isProjectChoiceDue, state.copiesThatFit == nil, state.bedProblem == nil else { return rest() }
        guard let engine, let built, let report = built.report, !report.checksFailed, sliced?.hash != built.hash else {
            return rest()
        }
        let hash = built.hash, generation = sliceGeneration, others = printedOthers
        let request: SliceRequest
        do {
            request = try sliceRequest()
        } catch {
            sliceFailed("what is to be sliced could not be written out (\(error.localizedDescription))")
            return rest()
        }
        sliceError = nil
        state.activity = Activity(state.isTurnRunning ? .agentWorking : .slicing, "Slicing for the printer…")
        slicing = Task { [weak self] in
            let outcome: Result<SliceResult, any Error>
            do {
                outcome = .success(try await engine.slice(request))
            } catch {
                outcome = .failure(error)
            }
            self?.sliceEnded(outcome, of: hash, from: request.source, with: others, stopped: Task.isCancelled || self?.sliceGeneration != generation)
        }
    }

    private func sliceEnded(_ outcome: Result<SliceResult, any Error>, of hash: String, from source: SliceRequest.Source, with others: [PrintedOther]?, stopped: Bool) {
        slicing = nil
        switch outcome {
        case .success(var result) where !stopped && built?.hash == hash:
            // At once, before anything else can run: from here on the file in the design's
            // folder is never looked at again.
            do {
                result.file = try folder.keep(printFile: result.file)
            } catch {
                sliceFailed("the sliced file could not be kept (\(error.localizedDescription))")
                break
            }
            // Which copy of each added design it printed, which the slicer does not say.
            result.summary.others = others
            sliced = Sliced(hash: hash, result: result)
            state.sliceSummary = result.summary
            state.sliceIsCurrent = true
            attach(result.summary, to: hash)
            if case .project = source {
                slotsSliced = (hash, Set(result.summary.filaments.map(\.slot)))
                showProjectPrint()
            }
        case .failure(let error) where !stopped && !(error is CancellationError):
            sliceFailed(error.localizedDescription)
        default:
            // Stopped, or the part has changed since. Nothing is read from what is left on disk.
            break
        }
        rest()
    }

    func sliceFailed(_ reason: String) {
        sliceError = Words.shortened(reason)
        state.sliceIsCurrent = false
        log(.error("Slicing failed: \(sliceError ?? "")"))
    }

    /// Stops a slice that is running and waits until it has stopped.
    func stopSlicing() async {
        guard let slicing else { return }
        slicing.cancel()
        await slicing.value
    }

    /// The iteration was recorded when its build finished; its print figures arrive later. Its
    /// checks can change too without its code: they ask about the printer and the supports.
    func attach(_ summary: SliceSummary?, to hash: String) {
        guard let head = state.headIteration, head.codeHash == hash, var metrics = head.metrics else { return }
        if let summary { metrics.slice = summary }
        if let built, built.hash == hash, built.report != nil { metrics.checks = shownChecks }
        guard metrics != head.metrics else { return }
        package.attach(metrics: metrics, to: head.id)
    }

    // MARK: recording

    /// Records the code in the working folder as one iteration and one undo step. Runs inside a
    /// job, after the build.
    ///
    /// - Parameter ticket: Of the job in which the change was asked for. If an old version of the
    ///   file has been restored since, nothing is recorded: that is where the user wants to be, and
    ///   the job that follows brings the working folder there.
    /// - Returns: Whether it was recorded.
    func recordIteration(
        kind: IterationKind, agent: AgentKind? = nil, summary: String, actionName: String? = nil, ticket: SerialWork.Ticket
    ) async -> Bool {
        let code = folder.code() ?? package.code
        let hash = WorkingFolder.hash(code)
        let report = built?.hash == hash ? built?.report : nil
        let figures = sliced?.hash == hash ? sliced?.result.summary : nil
        let metrics = report.map {
            IterationMetrics(size: $0.size, volume: $0.volume, triangles: $0.triangles, checks: shownChecks, slice: figures)
        }
        var preview: PreviewImage?
        if let report { preview = await environment.picture?(report.mesh) }
        let parameters = Dictionary(state.parameters.map { ($0.name, $0.value) }, uniquingKeysWith: { first, _ in first })
        let new = NewIteration(
            kind: kind, agent: agent, summary: summary, code: code, parameters: parameters, metrics: metrics,
            preview: preview, cachedFiles: report.map(cachedFiles) ?? [:])
        // The picture was waited for, so this is asked last.
        return addIteration(new, actionName: actionName, ticket: ticket)
    }

    /// The generated files an iteration keeps while it is recent: what the 3D view draws, and
    /// what was exported.
    func cachedFiles(_ report: BuildReport) -> [String: Data] {
        var files = [PackageLayout.Cached.mesh: report.mesh.data]
        files[PackageLayout.Cached.stl] = try? Data(contentsOf: report.stl)
        if let step = report.step { files[PackageLayout.Cached.step] = try? Data(contentsOf: step) }
        return files
    }

    // MARK: the agent's tools

    var tools: SessionTools {
        SessionTools { [weak self] tool, arguments in
            await self?.callTool(tool, arguments) ?? SessionTools.closed
        }
    }

    private func callTool(_ tool: String, _ arguments: JSONValue) async -> ToolResult {
        switch tool {
        case AgentTools.build.name, AgentTools.slice.name:
            var supports: Supports?
            if tool == AgentTools.slice.name, let given = arguments["supports"], given != .null {
                supports = given.stringValue.flatMap(Supports.init)
                guard supports != nil else {
                    return ToolResult(isError: true, text: "supports can be \(Supports.allCases.map(\.rawValue).joined(separator: ", ")). Nothing was changed.")
                }
            }
            var quality: PrintQuality?
            if tool == AgentTools.slice.name, let given = arguments["quality"], given != .null {
                quality = given.stringValue.flatMap(PrintQuality.init)
                guard quality != nil else {
                    return ToolResult(isError: true, text: "quality can be \(PrintQuality.allCases.map(\.rawValue).joined(separator: ", ")). Nothing was changed.")
                }
            }
            let qualityAskedFor = arguments["quality_asked_for"]?.boolValue == true
            let colour = tool == AgentTools.build.name ? arguments["colour"]?.stringValue : nil
            let job = work.add { [self, supports, quality, asked = turn?.ticket] _ in
                guard asked?.isCurrent ?? true else { return SessionTools.restored }
                if let colour, let problem = setPartColourForAgent(colour) { return ToolResult(isError: true, text: problem) }
                return await buildForAgent(slicing: tool == AgentTools.slice.name, supports: supports, quality: quality, qualityAskedFor: qualityAskedFor)
            }
            // The agent stops waiting when its turn is stopped, and the slice it asked for stops too.
            return await withTaskCancellationHandler {
                await job.value ?? SessionTools.closed
            } onCancel: {
                Task { @MainActor [weak self] in self?.slicing?.cancel() }
            }
        case AgentTools.measure.name, AgentTools.scale.name, AgentTools.addBase.name, AgentTools.fitTo.name:
            return await work.add { [self, asked = turn?.ticket] _ in
                guard asked?.isCurrent ?? true else { return SessionTools.restored }
                return await changeModelForAgent(tool, arguments)
            }.value ?? SessionTools.closed
        case AgentTools.trace.name:
            return await work.add { [self, asked = turn?.ticket] _ in
                guard asked?.isCurrent ?? true else { return SessionTools.restored }
                return await traceForAgent(arguments)
            }.value ?? SessionTools.closed
        case AgentTools.fitTest.name:
            return await fitTestForAgent(arguments)
        case AgentTools.help.name:
            guard let engine else { return ToolResult(isError: true, text: "The design is not ready yet.") }
            do {
                return ToolResult(text: try await engine.help(for: arguments["name"]?.stringValue ?? ""))
            } catch {
                return ToolResult(isError: true, text: error.localizedDescription)
            }
        default:
            return ToolResult(isError: true, text: "3-DPO has no tool named \(tool).")
        }
    }

    /// The build and slice tools. The report is the agent's to read, so it is in millimetres.
    func buildForAgent(slicing: Bool, supports: Supports? = nil, quality: PrintQuality? = nil, qualityAskedFor: Bool = false) async -> ToolResult {
        await prepare()
        if let supports, let problem = await setSupportsForAgent(supports) { return ToolResult(isError: true, text: problem) }
        var qualityNote = ""
        if let quality {
            switch await setQualityForAgent(quality, askedFor: qualityAskedFor) {
            case .taken: break
            case .left(let why): qualityNote = "\nnote: \(why)"
            case .failed(let problem): return ToolResult(isError: true, text: problem)
            }
        }
        // The agent has written the code since the user last touched a control.
        if let code = folder.code(), code != package.code, built?.hash != WorkingFolder.hash(code) { record.tweaked = false }
        guard let result = await build(renderPreview: true) else {
            return ToolResult(isError: true, text: "The app could not build the part: its geometry engine is not running.")
        }
        switch result {
        case .failed(let failure):
            return ToolResult(isError: true, text: AgentText.failure(failure))
        case .built(var report):
            report.checks = shownChecks
            var text = AgentText.report(report, name: folder.design.name, folder: folder)
            if package.split != nil { text += "\n" + AgentText.pieces(state.splitLayout, problem: state.splitProblem) }
            // The object is as it was asked for, and what to do about its size is the user's to say.
            if state.isOnlyTooBig {
                text += "\n" + AgentText.tooBig
                return ToolResult(isError: slicing, text: text + (slicing ? "\nnot sliced: it does not fit the printer in one piece." : ""))
            }
            guard slicing else { return ToolResult(isError: report.checksFailed, text: text) }
            if report.checksFailed {
                return ToolResult(isError: true, text: text + "\nerror: the design has failing checks, so it was not sliced.")
            }
            startSlice()
            if isProjectChoiceDue {
                return ToolResult(isError: true, text: text + "\nnot sliced: the user has first to choose, in the app, whose print settings to use for this project.")
            }
            if let copiesProblem {
                let whose = state.added.isEmpty
                    ? "The user chose that number in the app, and only they can change it, under Copies."
                    : "The user chose in the app what is printed together, and only they can change it, under Print."
                return ToolResult(isError: true, text: text + "\nnot sliced: \(copiesProblem). \(whose)")
            }
            await self.slicing?.value
            if package.split != nil, state.sliceIsCurrent, let total = totalOfBeds {
                return ToolResult(text: text + "\n" + AgentText.sliced(total) + qualityNote)
            }
            if let sliced, sliced.hash == built?.hash {
                let ignored = supports != nil && state.supportsAreTheDesigners
                    ? "\nnote: this project is printed as its designer set it up, so the choice of supports counts only once the part is changed." : ""
                return ToolResult(text: text + "\n" + AgentText.sliced(sliced.result.summary) + ignored + qualityNote)
            }
            return ToolResult(isError: true, text: text + "\nslicing failed: \(sliceError ?? "it was stopped")")
        }
    }
}
