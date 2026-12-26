import Core
import DesignDocument
import Foundation

// The fit test piece: a small print that tries one clearance of the design at several steps. An agent
// writes `fit_test.py` beside the design's code, as only that code knows where its parts meet. The app
// makes the piece from it, in a folder and an engine of its own, so that nothing of the design, its
// history or its print file is touched.

/// A fit test piece and what it was made from.
struct MadeFitTest {
    /// Of the design's code, the script and the printer's settings. It is offered while they are so.
    var key: String
    var test: FitTest
}

extension Session {
    // MARK: DesignActions

    public func makeFitTest(around: Double?) {
        guard !state.parametersLocked, !isClosed, state.fitTestParameter != nil else { return }
        commitTweakNow()
        // At once, so that a second press finds it under way.
        state.isMakingFitTest = true
        work.add { [self] _ in
            await prepare()
            await startFitTest(around: around, for: nil)
        }
    }

    // MARK: making it

    /// Where it is made, beside the working folder.
    var fitTestFolder: URL {
        folder.url.deletingLastPathComponent().appending(component: folder.url.lastPathComponent + "-fit-test")
    }

    /// Copies the design as it is now and makes the piece beside the queue, as a slice is. Runs inside
    /// a job. One that is under way is stopped first.
    /// - Parameter agent: Is given what came of it.
    private func startFitTest(around: Double?, for agent: ((ToolResult) -> Void)?) async {
        await stopFitTest()
        guard !isClosed, let script = fitTestScript(), let code = folder.code() else {
            state.isMakingFitTest = false
            showFitTest()
            agent?(ToolResult(isError: true, text: "There is no designs/\(folder.design.name)/\(FitTest.script) yet. Read FIT-GUIDE.md here, write it, and call this again."))
            return
        }
        let key = fitTestKey(), location = DesignLocation(workingFolder: fitTestFolder, name: folder.design.name)
        (madeFitTest, state.fitTest, state.fitTestProblem, state.isMakingFitTest) = (nil, nil, nil, true)
        var sources = sourceFiles()
        for (name, data) in outlinesInFolder() where sources[name] == nil { sources[name] = data }
        sources[FitTest.script] = script
        do {
            try? FileManager.default.removeItem(at: fitTestFolder)
            try WorkingFolder(design: location).prepare(code: code, printerSettings: printerSettings(), instructions: "", guides: [:], sources: sources)
        } catch {
            state.isMakingFitTest = false
            fitTestFailed(error.localizedDescription)
            agent?(ToolResult(isError: true, text: "The fit test piece could not be made: \(error.localizedDescription)"))
            return
        }
        // It is made seldom, so its workers do not stay.
        let engine = environment.makeEngine(location)
        fitTestEngine = engine
        fitTesting = Task { [weak self] in
            let outcome: Result<(FitTestBuild, SliceResult), any Error>
            do {
                let build = try await engine.fitTest(around: around)
                if let failed = build.checks.first(where: { $0.status == .fail }) {
                    throw EngineError.requestFailed(message: "Its check “\(failed.name)” failed: \(failed.detail)")
                }
                // The design's code runs where the reply is written, so it is not taken on trust.
                guard (2...9).contains(build.clearances.count), build.clearances.allSatisfy({ (0...20).contains($0) }) else {
                    throw EngineError.requestFailed(message: "It does not say which clearances it tries.")
                }
                try Task.checkCancellation()
                outcome = .success((build, try await engine.slice(SliceRequest(source: .fitTest))))
            } catch {
                outcome = .failure(error)
            }
            let result = await self?.fitTestEnded(outcome, key: key)
            await engine.shutdown()
            agent?(result ?? SessionTools.closed)
        }
    }

    private func fitTestEnded(_ outcome: Result<(FitTestBuild, SliceResult), any Error>, key: String) async -> ToolResult {
        var picture: PreviewImage?
        if case .success((let build, _)) = outcome { picture = await environment.picture?(build.mesh) }
        // Another one begins only once this has ended, so these are this one's.
        (fitTesting, fitTestEngine) = (nil, nil)
        state.isMakingFitTest = false
        guard !Task.isCancelled, !isClosed else { return ToolResult(isError: true, text: "The fit test piece was stopped before it was ready.") }
        do {
            let (build, slice) = try outcome.get()
            let kept = try folder.keep(printFile: slice.file)
            madeFitTest = MadeFitTest(key: key, test: FitTest(
                parameter: build.parameter, clearances: build.clearances, how: String(build.how.prefix(200)), size: build.size,
                printFile: PrintFile(file: kept, name: FitTest.name(for: state.title), summary: slice.summary),
                picture: picture?.heic, darkPicture: picture?.dark))
            showFitTest()
            return ToolResult(text: AgentText.fitTest(build, slice.summary, preview: keepFitTestPreview(build.preview)))
        } catch {
            fitTestFailed(error.localizedDescription)
            return ToolResult(isError: true, text: "The fit test piece could not be made: \(Words.shortened(error.localizedDescription))")
        }
    }

    private func fitTestFailed(_ reason: String) { state.fitTestProblem = Words.shortened(reason) }

    /// Stops one that is being made and waits until it has stopped.
    func stopFitTest() async {
        guard let fitTesting else { return }
        fitTesting.cancel()
        await fitTesting.value
    }

    /// The agent's tool. It waits for the piece without holding up the design's own work.
    func fitTestForAgent(_ arguments: JSONValue) async -> ToolResult {
        var around: Double?
        if let given = arguments["around_mm"], given != .null {
            guard let value = given.doubleValue, (0...10).contains(value) else {
                return ToolResult(isError: true, text: "around_mm is a clearance in millimeters, from 0 to 10.")
            }
            around = value
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { answer in
                let job = work.add { [self, asked = turn?.ticket] _ in
                    guard asked?.isCurrent ?? true else { return answer.resume(returning: SessionTools.restored) }
                    await prepare()
                    await startFitTest(around: around) { answer.resume(returning: $0) }
                }
                // A job that never ran, because the design was closed, has answered nothing.
                Task { if await job.value == nil { answer.resume(returning: SessionTools.closed) } }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.fitTesting?.cancel() }
        }
    }

    // MARK: showing it

    /// Offers the piece while the design is as it was made from, so that undo brings it back, and says
    /// which clearance the design's script tries.
    func showFitTest() {
        let parameter = fitTestScript().flatMap { String(data: $0, encoding: .utf8) }?
            .firstMatch(of: /(?m)^CLEARANCE\s*=\s*["']([A-Z0-9_]+)["']/).map { String($0.1) }
        if state.fitTestParameter != parameter { state.fitTestParameter = parameter }
        var test = madeFitTest.flatMap { $0.key == fitTestKey() ? $0.test : nil }
        test?.printFile.name = FitTest.name(for: state.title)
        if state.fitTest != test { state.fitTest = test }
    }

    private func fitTestKey() -> String {
        [folder.code(), fitTestScript().map { String(decoding: $0, as: UTF8.self) }, printerSettings()].map { WorkingFolder.hash($0 ?? "") }.joined()
    }

    // MARK: its files

    private static let largestScript = 200_000
    private static let largestPreview = 20_000_000

    /// The script as the agent left it, or as the document has it.
    private func fitTestScript() -> Data? {
        guard isPrepared else { return package.sourceFile(FitTest.script) }
        return WorkingFolder.plainFile(folder.design.folder.appending(component: FitTest.script), in: folder.url, upTo: Self.largestScript)
    }

    /// Puts the script a turn left beside the code into the document, for the job the ticket is of. It
    /// is no part of the design, so it makes no iteration.
    func keepFitTestScript(ticket: SerialWork.Ticket) {
        guard ticket.isCurrent, let script = fitTestScript(), script != package.sourceFile(FitTest.script) else { return }
        package.setSourceFile(script, named: FitTest.script)
    }

    /// Copies the drawing to where the agent can look at it, and returns its path there. Both folders
    /// are ones that an agent or a design's code writes in, so neither is followed out of itself.
    private func keepFitTestPreview(_ preview: URL?) -> String? {
        let place = folder.design.outputFolder.appending(component: "fit-test")
        guard let preview, let data = WorkingFolder.plainFile(preview, in: fitTestFolder, upTo: Self.largestPreview),
              WorkingFolder.isInside(folder.design.outputFolder, folder.url) else { return nil }
        do {
            try? FileManager.default.removeItem(at: place)
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            try data.write(to: place.appending(component: "preview.png"), options: .atomic)
        } catch {
            return nil
        }
        return "designs/\(folder.design.name)/out/fit-test/preview.png"
    }
}

extension AgentText {
    /// The fit test tool's answer, in millimetres.
    static func fitTest(_ build: FitTestBuild, _ slice: SliceSummary, preview: String?) -> String {
        var lines = ["Fit test piece for \(build.parameter): \(build.size.map(Words.plain).joined(separator: " x ")) mm. The user has it under Print, in the Design tab, and the design was not changed."]
        for (place, clearance) in build.clearances.enumerated() {
            lines.append("  \(place + 1) \(place == 0 ? "dot" : "dots"): \(Words.plain(clearance)) mm")
        }
        for check in build.checks where check.status != .ok { lines.append("  WARN  \(check.name): \(check.detail)") }
        if let preview { lines.append("  preview: \(preview)") }
        lines.append(sliced(slice))
        if slice.seconds >= FitTest.longSeconds {
            lines.append("warning: a fit test piece should print in well under 30 minutes. Make what does not touch the fit smaller, and call this again.")
        }
        return lines.joined(separator: "\n")
    }
}
