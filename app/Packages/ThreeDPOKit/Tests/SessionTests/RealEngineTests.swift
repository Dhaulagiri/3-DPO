import Core
import DesignDocument
import EngineBridge
import Foundation
import TestSupport
import Testing

@testable import Session

/// The toolkit in this repository. The tests below are skipped when it has no Python environment.
enum Toolkit {
    static let repository: URL = {
        var folder = URL(filePath: #filePath)
        for _ in 0..<6 { folder.deleteLastPathComponent() }
        return folder
    }()

    static let configuration = EngineConfiguration.standard(environment: ["THREEDPO_ROOT": repository.path])

    private static let hasWorker: Bool = {
        guard let python = configuration.python, FileManager.default.isExecutableFile(atPath: python.path) else { return false }
        let probe = Process()
        probe.executableURL = python
        probe.arguments = ["-I", "-c", "import importlib.util as u, sys; sys.exit(u.find_spec('threedpo.worker') is None)"]
        guard (try? probe.run()) != nil else { return false }
        probe.waitUntilExit()
        return probe.terminationStatus == 0
    }()

    /// The toolkit reads the printer's size and presets out of Bambu Studio, so even a build needs it.
    static let isUsable: Bool = {
        guard hasWorker, case .found = configuration.status(of: .bambuStudio) else { return false }
        return true
    }()

    static let missing: Comment = "needs the repository's Python environment (`uv sync`) and Bambu Studio"
}

/// The session over the real engine: the recorded agent's own code, built by the Python worker in
/// its sandbox, and sliced by the stand-in. What Bambu Studio itself does with a part is for the
/// toolkit's tests. The agent is still the scripted one, and nothing here opens a window or
/// reaches a printer.
@MainActor
@Suite(.serialized) struct RealEngineTests {
    private func session(_ fixture: String, slicer: StandInSlicer) throws -> (Session, UndoManager, URL) {
        let folder = try Fixtures.temporaryFolder("real-engine")
        var configuration = Toolkit.configuration
        configuration.bambuStudio = slicer.app
        let environment = SessionEnvironment(
            agents: try ScriptedAgentLauncher(fixtures: fixture),
            makeEngine: { [configuration] in WorkerEngine(design: $0, configuration: configuration) },
            template: DesignTemplate(
                code: "\"\"\"block: describe what the part is for and how it is used.\"\"\"\n",
                printerSettings: try String(contentsOf: Toolkit.repository.appending(component: "printer.toml"), encoding: .utf8),
                instructions: [.imperial: "", .metric: ""]),
            workingFolders: folder.appending(component: "work"),
            units: { .imperial },
            tweakPause: .milliseconds(50),
            designName: "block")
        let undo = UndoManager()
        let session = Session(package: Session.newDesign(in: environment), undoManager: undo, environment: environment)
        session.start()
        return (session, undo, folder)
    }

    private func settle(_ session: Session, _ location: SourceLocation = #_sourceLocation) async throws {
        let deadline = ContinuousClock.now + .seconds(240)
        while session.isBusy {
            if ContinuousClock.now > deadline {
                Issue.record("Timed out waiting for the design to settle", sourceLocation: location)
                throw Bench.TimedOut()
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test(.enabled(if: Toolkit.isUsable, Toolkit.missing))
    func aRecordedTurnIsBuiltByTheRealEngineAndItsFacesAreFoundAgain() async throws {
        let slicer = try StandInSlicer(toolkit: Toolkit.repository, configuration: Toolkit.configuration)
        defer { slicer.remove() }
        let (session, undo, folder) = try session("block-claude", slicer: slicer)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (state, package) = (session.state, session.package)

        session.send(Prompt(firstPrompt))
        try await settle(session)

        // The agent's own build123d code, built and checked for real.
        let first = try #require(package.history.first)
        #expect(package.history.count == 1)
        let size = try #require(first.metrics?.size)
        #expect(zip(size, [40.0, 20, 10]).allSatisfy { abs($0 - $1) < 0.01 })
        #expect(abs((first.metrics?.volume ?? 0) - 7698.1) < 1)
        #expect(first.metrics?.checks.isEmpty == false)
        #expect(!first.checksFailed, "\(first.metrics?.checks ?? [])")
        #expect(state.buildError == nil)
        let mesh = try #require(state.mesh)
        #expect(mesh.isCAD)
        #expect(state.parameters.map(\.name) == ["LENGTH", "WIDTH", "HEIGHT", "HOLE_DIAMETER", "HOLE_COMPENSATION"])
        #expect(package.cachedFile(PackageLayout.Cached.stl, of: first.id)?.isEmpty == false)
        #expect(package.cachedFile(PackageLayout.Cached.step, of: first.id)?.isEmpty == false)

        // A real face, described by the toolkit, and found again as the part changes.
        let hole = try #require(mesh.faces.first { $0.type == "cylinder" })
        session.selectFace(FacePick(face: hole.index))
        try await settle(session)
        let selected = try #require(state.selection)
        #expect(selected.face == hole.index)
        #expect(selected.reference.signature.type == "cylinder")
        #expect(abs(selected.reference.signature.vector[7] - 3.1) < 0.001, "the hole is cut at 6.2 mm")
        #expect(state.selectionParameters.contains("HOLE_DIAMETER"), "\(state.selectionParameters)")

        session.setParameter("HOLE_DIAMETER", to: .number(8))
        try await settle(session)
        #expect(package.history.count == 2)
        #expect(package.history[1].kind == .tweak)
        #expect(package.code.contains("HOLE_DIAMETER = 8"))
        let widened = try #require(state.selection)
        #expect(widened.face != nil, "the same hole, wider")
        #expect(abs(widened.reference.signature.vector[7] - 4.1) < 0.001)

        session.setParameter("LENGTH", to: .number(60))
        try await settle(session)
        #expect(abs((state.size?[0] ?? 0) - 60) < 0.01)
        #expect(state.selection?.face != nil)

        // A value that does not build: a hole wider than the block.
        session.setParameter("HOLE_DIAMETER", to: .number(70))
        try await settle(session)
        let failed = try #require(state.failedValue)
        #expect(failed.parameter == "HOLE_DIAMETER" && failed.message.contains("no solid"), "\(failed.message)")
        #expect(package.history.count == 3, "a value that does not build is never an iteration")
        #expect(abs((state.size?[0] ?? 0) - 60) < 0.01, "the last good part stays")
        #expect(state.buildError == nil)

        // Undo goes back through the real builds.
        while undo.canUndo, package.head != first.id {
            undo.undo()
            try await settle(session)
        }
        #expect(package.head == first.id)
        #expect(abs((state.size?[0] ?? 0) - 40) < 0.01)
        #expect(state.selection?.face != nil)

        // Another filament, by the short name the settings window offers.
        var printer = try #require(session.printer)
        printer.filament = "Bambu PETG HF"
        session.setPrinter(printer)
        try await settle(session)
        #expect(state.sliceIsCurrent, "\(state.activity)")
        #expect(state.sliceSummary?.filaments.first?.name.hasPrefix("Bambu PETG HF") == true, "\(String(describing: state.sliceSummary))")

        // And supports, by way of the design's printer.toml and the worker.
        session.setSupports(.tree)
        try await settle(session)
        #expect(state.sliceIsCurrent && state.sliceSummary?.supports == .tree, "\(state.activity)")

        // And the print quality, by the same way.
        #expect(state.qualities.map(\.quality) == PrintQuality.allCases)
        #expect(state.offer(of: .strong) == QualityOffer(.strong, layer: 0.2, walls: 5, infill: 30))
        let standard = try #require(state.sliceSummary)
        session.setQuality(.strong)
        try await settle(session)
        #expect(state.sliceIsCurrent && state.sliceSummary?.quality == .strong && state.sliceSummary?.supports == .tree, "\(state.activity)")
        #expect(standard.quality == .standard)
        session.setQuality(.standard)
        try await settle(session)

        // Several at once, where the toolkit says they stand, and more than there is room for.
        session.setCopies(4)
        try await settle(session)
        #expect(state.sliceIsCurrent && state.sliceSummary?.copies == 4 && state.shownCopies.count == 3, "\(state.activity)")
        session.setCopies(200)
        try await settle(session)
        let fits = try #require(state.copiesThatFit)
        #expect(state.activity == Activity(.failed, "Only \(fits) of 200 copies fit on the bed") && state.printFile == nil)
        await session.close()
    }

    @Test(.enabled(if: Toolkit.isUsable, Toolkit.missing))
    func aDesignIsResizedByOneSideAndTheSelectedFaceIsStillThatFace() async throws {
        let slicer = try StandInSlicer(toolkit: Toolkit.repository, configuration: Toolkit.configuration)
        defer { slicer.remove() }
        let (session, undo, folder) = try session("block-claude", slicer: slicer)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (state, package) = (session.state, session.package)
        func isSize(_ size: [Double]) -> Bool { zip(state.size ?? [0, 0, 0], size).allSatisfy { abs($0 - $1) < 0.01 } }

        session.send(Prompt(firstPrompt))
        try await settle(session)
        let hole = try #require(state.mesh?.faces.first { $0.type == "cylinder" })
        session.selectFace(FacePick(face: hole.index))
        try await settle(session)

        session.changeModel(.scale(.side(.x, 101.6)))
        try await settle(session)
        #expect(isSize([101.6, 50.8, 25.4]), "\(state.size ?? [])")
        #expect(package.history.count == 2 && package.history[1].summary == "Resized to 4 × 2 × 1 in.", "\(package.history.map(\.summary))")
        #expect(!state.checksFailed, "\(state.checks)")
        let grown = try #require(state.selection)
        #expect(grown.face == hole.index && abs(grown.reference.signature.vector[7] - 3.1 * 2.54) < 0.001)
        #expect(!state.selectionParameters.contains("RESIZE_PERCENT") && state.selectionParameters.contains("HOLE_DIAMETER"))
        #expect(state.parameters.first { $0.name == "RESIZE_PERCENT" }?.value == .number(254))

        // Again, in the same step of the code.
        session.changeModel(.scale(.factor(1.5)))
        try await settle(session)
        #expect(isSize([152.4, 76.2, 38.1]) && package.code.contains("RESIZE_PERCENT = 381.0") && package.history.count == 3)

        let code = package.code
        session.changeModel(.scale(.side(.x, 5080)))
        try await settle(session)
        #expect(state.resizeProblem?.hasPrefix("The part would be 5080 x 2540 x 1270 mm, too big for the printer’s") == true, "\(state.resizeProblem ?? "")")
        #expect(isSize([152.4, 76.2, 38.1]) && package.history.count == 3 && package.code == code && state.buildError == nil)
        #expect(state.selection?.face == hole.index)

        undo.undo()
        try await settle(session)
        #expect(isSize([101.6, 50.8, 25.4]))
        undo.undo()
        try await settle(session)
        #expect(isSize([40, 20, 10]) && !package.code.contains("RESIZE_PERCENT"))
        await session.close()
    }

    @Test(.enabled(if: Toolkit.isUsable, Toolkit.missing))
    func aRecordedTurnIsSlicedAndThePrintFileIsTheAppsOwnCopy() async throws {
        let slicer = try StandInSlicer(toolkit: Toolkit.repository, configuration: Toolkit.configuration)
        defer { slicer.remove() }
        let (session, _, folder) = try session("block-claude", slicer: slicer)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (state, package) = (session.state, session.package)

        session.send(Prompt(firstPrompt))
        try await settle(session)

        let figures = try #require(state.sliceSummary, "\(state.activity)")
        #expect(state.sliceIsCurrent)
        #expect(figures.seconds == 780.5 && figures.grams == 2.06 && figures.layers == 64)
        #expect(package.history.first?.metrics?.slice == figures)
        #expect(state.activity == Activity(.idle, "Sliced", figures: figures))

        let file = try #require(state.printFile)
        #expect(file.file.deletingLastPathComponent().lastPathComponent == session.record.workingFolder.uuidString + "-print")
        #expect((try? Data(contentsOf: file.file))?.isEmpty == false)
        await session.close()
    }

    /// The whole way with the toolkit itself: another design's document is read, its code is built by
    /// the worker for this design's printer, what is kept of it is what the worker's slicing reads, and
    /// both stand where its layout puts them.
    @Test(.enabled(if: Toolkit.isUsable, Toolkit.missing))
    func aSavedDesignIsBuiltByTheRealEngineAndPrintedWithThisOne() async throws {
        let slicer = try StandInSlicer(toolkit: Toolkit.repository, configuration: Toolkit.configuration)
        defer { slicer.remove() }
        let (session, undo, folder) = try session("block-claude", slicer: slicer)
        let (other, _, otherFolder) = try self.session("block-claude", slicer: slicer)
        defer { for folder in [folder, otherFolder] { try? FileManager.default.removeItem(at: folder) } }
        for design in [session, other] { design.send(Prompt(firstPrompt)) }
        try await settle(session)
        try await settle(other)
        var blue = try #require(other.printer)
        blue.colour = "#2F5FD0"
        other.setPrinter(blue)
        try await settle(other)
        let alone = try #require(session.state.sliceSummary), size = try #require(session.state.size)

        let file = folder.appending(component: "Lid.3dpo")
        let saved = try other.package.fileWrapper()
        saved.addRegularFile(withContents: try JSONEncoder().encode(other.record), preferredFilename: PackageLayout.session)
        try saved.write(to: file, options: .atomic, originalContentsURL: nil)
        await other.close()

        session.printWith(file)
        try await settle(session)
        let state = session.state
        let lid = try #require(state.added.first, "\(state.addProblem ?? "not added")")
        #expect(lid.name == "Lid" && lid.size == size && lid.filaments.map(\.colour) == ["#2F5FD0"] && lid.origin == other.record.workingFolder)
        #expect(state.addedMeshes[lid.id]?.triangleCount == state.mesh?.triangleCount)
        // Beside the design and clear of it, as the toolkit lays them out.
        let offset = try #require(state.addedPlacement?.first?.offsets.first)
        #expect(state.bedProblem == nil && state.addedPlacement?.first?.fits == 1)
        #expect(abs(Double(offset.x)) >= size[0] || abs(Double(offset.y)) >= size[1], "\(offset)")
        let together = try #require(state.sliceSummary, "\(state.activity)")
        #expect(state.sliceIsCurrent && together.others == [PrintedOther(name: "Lid", copies: 1, id: lid.id)])
        #expect(together.filaments.count == 2 && together.filaments.last?.colour == "#2F5FD0" && together.grams > alone.grams, "\(together.filaments)")
        #expect((try? Data(contentsOf: #require(state.printFile).file))?.isEmpty == false)

        session.setCount(2, ofAdded: lid.id)
        try await settle(session)
        #expect(state.addedPlacement?.first?.offsets.count == 2 && state.sliceSummary?.others?.first?.copies == 2)
        undo.undo()
        undo.undo()
        try await settle(session)
        #expect(state.added.isEmpty && state.sliceSummary?.others == nil && state.sliceIsCurrent)
        await session.close()
    }
}
