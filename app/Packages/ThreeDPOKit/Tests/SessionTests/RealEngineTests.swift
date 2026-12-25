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
/// its sandbox. One test slices with Bambu Studio's command line; the other, which slices after
/// every change, does it with a stand-in. The agent is still the scripted one, and nothing here
/// opens a window or reaches a printer.
@MainActor
@Suite(.serialized) struct RealEngineTests {
    private func session(_ fixture: String, slicer: URL? = nil) throws -> (Session, UndoManager, URL) {
        try session(ScriptedAgentLauncher(fixtures: fixture), slicer: slicer)
    }

    private func session(_ agents: ScriptedAgentLauncher, slicer: URL?) throws -> (Session, UndoManager, URL) {
        let folder = try Fixtures.temporaryFolder("real-engine")
        var configuration = Toolkit.configuration
        if let slicer { configuration.bambuStudio = slicer }
        let environment = SessionEnvironment(
            agents: agents,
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
        let (session, undo, folder) = try session("block-claude", slicer: slicer.app)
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
        await session.close()
    }

    @Test(.enabled(if: Toolkit.isUsable, Toolkit.missing))
    func threePinsAreDescribedByTheToolkit() async throws {
        let slicer = try StandInSlicer(toolkit: Toolkit.repository, configuration: Toolkit.configuration)
        defer { slicer.remove() }
        let launcher = try ScriptedAgentLauncher(fixtures: "block-claude-pins")
        let (session, _, folder) = try session(launcher, slicer: slicer.app)
        defer { try? FileManager.default.removeItem(at: folder) }
        session.send(Prompt("Make a block 40 x 20 x 10 mm."))
        try await settle(session)

        // The same spots as the fake engine's, by the numbers the real faces have.
        func face(_ facing: String) throws -> Int { try #require(session.state.faces.firstIndex { $0.label == "Flat face facing \(facing)" }) }
        var pins = PinFixtures.three
        for (pin, facing) in zip(PinFixtures.three, ["+Z", "-Y", "+X"]) {
            pins.move(pin.number, to: FacePick(face: try face(facing), point: pin.point, normal: pin.normal))
        }
        session.send(Prompt("Three small changes, please.", pins: pins))
        try await settle(session)

        guard case .prompt(let sent) = await launcher.sessions[0].notes.last(where: { if case .prompt = $0 { true } else { false } }) else {
            Issue.record("nothing was sent")
            return
        }
        let blocks = sent.components(separatedBy: "\n\n").dropFirst(2)
        #expect(blocks.map { $0.components(separatedBy: "\n").prefix(2).joined(separator: " ") } == [
            "Pin 1 Note: add a 0.2 in hole here", "Pin 2 Note: thicker here", "Pin 3 Note: make this one like the other side",
        ])
        let said = blocks.map { $0.components(separatedBy: "\n").suffix(3) }
        #expect(said == [
            ["- position (-8.00, -1.50, 10.00) mm, where the surface is facing +Z",
             "- 12.00 mm from the left edge and 8.50 mm from the front edge of this face",
             "- parameters that move this face: HEIGHT"],
            ["- position (15.00, -10.00, 2.00) mm, where the surface is facing -Y",
             "- 5.00 mm from the right edge and 2.00 mm from the bottom edge of this face",
             "- parameters that move this face: WIDTH"],
            ["- position (20.00, -6.00, 7.00) mm, where the surface is facing +X",
             "- 4.00 mm from the front edge and 3.00 mm from the top edge of this face",
             "- parameters that move this face: LENGTH"],
        ])
        // The hand-written answer is a real part too, and passes its checks.
        #expect(session.package.history.count == 2 && session.package.history.allSatisfy { !$0.checksFailed && $0.metrics != nil })
        #expect(session.state.size.map { zip($0, [40.0, 22, 10]).allSatisfy { abs($0 - $1) < 0.01 } } == true)
        await session.close()
    }

    @Test(.enabled(if: Toolkit.isUsable, Toolkit.missing))
    func aRecordedTurnIsSlicedAndThePrintFileIsTheAppsOwnCopy() async throws {
        let (session, _, folder) = try session("block-claude")
        defer { try? FileManager.default.removeItem(at: folder) }
        let (state, package) = (session.state, session.package)

        session.send(Prompt(firstPrompt))
        try await settle(session)

        let figures = try #require(state.sliceSummary, "\(state.activity)")
        #expect(state.sliceIsCurrent)
        #expect(figures.seconds > 60 && figures.grams > 0.5 && figures.layers > 10)
        #expect(package.history.first?.metrics?.slice == figures)
        #expect(state.activity == Activity(.idle, "Sliced", figures: figures))

        session.preparePrintFile()
        try await settle(session)
        let file = try #require(state.printFile)
        #expect(file.file.deletingLastPathComponent().lastPathComponent == session.record.workingFolder.uuidString + "-print")
        #expect((try? Data(contentsOf: file.file))?.isEmpty == false)
        await session.close()
    }
}
