import Core
import DesignDocument
import EngineBridge
import Foundation
import TestSupport
import Testing

@testable import Session

/// Downloaded model files through the real worker in its sandbox. The files are made by
/// `tests/model_files.py` in this repository, and none comes from MakerWorld. What is sliced is
/// sliced by the stand-in, so Bambu Studio is not started.
@MainActor
@Suite(.serialized) struct RealImportTests {
    /// An open document with one generated file dropped on it.
    @MainActor private struct Desk {
        let session: Session
        let undo: UndoManager
        let folder: URL
        let slicer: StandInSlicer
        let launcher: ScriptedAgentLauncher
        var state: DesignState { session.state }
        var iterations: [Iteration] { session.package.history }

        func settle(_ location: SourceLocation = #_sourceLocation) async throws {
            let deadline = ContinuousClock.now + .seconds(240)
            while session.isBusy {
                if ContinuousClock.now > deadline {
                    Issue.record("Timed out waiting for the design to settle", sourceLocation: location)
                    throw Bench.TimedOut()
                }
                try await Task.sleep(for: .milliseconds(20))
            }
        }

        func change(_ operation: MeshOperation) async throws {
            session.changeModel(operation)
            try await settle()
        }

        func undoOnce() async throws {
            undo.undo()
            try await settle()
        }

        func close() async {
            await session.close()
            slicer.remove()
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private func withDesk(_ file: String, scripts: [ScriptedSession] = [], _ test: (Desk) async throws -> Void) async throws {
        let folder = try Fixtures.temporaryFolder("real-import")
        let downloads = folder.appending(component: "downloads")
        let generate = Process()
        generate.executableURL = Toolkit.configuration.python
        generate.arguments = [Toolkit.repository.appending(path: "tests/model_files.py").path, downloads.path]
        generate.standardOutput = FileHandle.nullDevice
        try generate.run()
        generate.waitUntilExit()
        try #require(generate.terminationStatus == 0)

        let slicer = try StandInSlicer(toolkit: Toolkit.repository, configuration: Toolkit.configuration)
        var configuration = Toolkit.configuration
        configuration.bambuStudio = slicer.app
        let launcher = ScriptedAgentLauncher(scripts)
        let environment = SessionEnvironment(
            agents: launcher,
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
        let desk = Desk(session: session, undo: undo, folder: folder, slicer: slicer, launcher: launcher)
        let result: Result<Void, any Error>
        do {
            try await desk.settle()
            session.importModel(from: downloads.appending(component: file))
            try await desk.settle()
            try await test(desk)
            result = .success(())
        } catch { result = .failure(error) }
        await desk.close()
        try result.get()
    }

    private func expect(_ desk: Desk, size: [Double], _ location: SourceLocation = #_sourceLocation) {
        let actual = desk.state.size ?? []
        #expect(actual.count == 3 && zip(actual, size).allSatisfy { abs($0 - $1) < 0.05 }, "\(actual), \(desk.state.activity)", sourceLocation: location)
        #expect(!desk.state.checks.isEmpty && desk.state.checks.allSatisfy { $0.status != .fail }, "\(desk.state.checks)", sourceLocation: location)
    }

    @Test(.enabled(if: Toolkit.isUsable, Toolkit.missing))
    func anSTLIsImportedMeasuredAndChanged() async throws {
        try await withDesk("knob.stl") { desk in
            #expect(desk.iterations.map(\.kind) == [.imported])
            #expect(desk.state.source == SourceAttribution() && desk.state.sourceTerms == .unknown, "an STL says nothing about where it came from")
            #expect(desk.state.isPlainMesh)
            expect(desk, size: [30, 30, 20])

            try await desk.change(.measure)
            let openings = try #require(desk.state.measurement).openings
            #expect(openings.count == 1 && openings[0].axis == "z" && abs(openings[0].diameter - 8) < 0.05, "\(openings)")

            try await desk.change(.addBase(thickness: 2, margin: 0))
            expect(desk, size: [30, 30, 22])
            #expect(desk.iterations.last?.summary.contains("mm") == false, "\(desk.iterations.last?.summary ?? "")")
            #expect(desk.state.sliceIsCurrent)
            try await desk.undoOnce()
            expect(desk, size: [30, 30, 20])

            try await desk.change(.scale(.longestSide(60)))
            expect(desk, size: [60, 60, 40])
            try await desk.undoOnce()

            try await desk.change(.fitTo(opening: 0, clearance: 0.3))
            let peg = try #require(desk.state.size)
            #expect(peg[0] < 8 && peg[0] > 7 && peg[2] <= 12.05, "\(peg)")
            try await desk.undoOnce()
            expect(desk, size: [30, 30, 20])
        }
    }

    @Test(.enabled(if: Toolkit.isUsable, Toolkit.missing))
    func aProjectShowsItsCreditWaitsForTheUserAndTakesABase() async throws {
        try await withDesk("commands.3mf") { desk in
            let source = try #require(desk.state.source)
            #expect(source.title == "Test Knob & Dial" && source.designer == "Generated Designer")
            #expect(source.profileAuthor == "Generated Profile Author" && source.licence == "BY-NC-ND")
            #expect(source.descriptionText == "A knob.\nFits an 8 mm shaft.")
            #expect(source.pageURL == nil, "no page is made up from the ids in the file")
            #expect(desk.state.sourceTerms == LicenceTerms(sharing: .forbidden, requiresCredit: true, allowsCommercialUse: false))
            #expect(desk.state.projectPrint == ProjectPrint(layerCommands: 1, choice: nil))
            #expect(desk.state.sliceSummary == nil && desk.state.activity.phase == .waitingForUser)
            expect(desk, size: [20, 20, 10])

            desk.session.chooseProjectSettings(.designers)
            try await desk.settle()
            #expect(desk.state.sliceIsCurrent, "\(desk.state.activity)")

            try await desk.change(.addBase(thickness: 2, margin: 5))
            expect(desk, size: [30, 30, 12])
            #expect(desk.state.projectPrint == nil && desk.state.sliceIsCurrent)
            #expect(desk.state.source == source, "a changed model is still the designer's")
        }
    }

    @Test(.enabled(if: Toolkit.isUsable, Toolkit.missing))
    func anAgentAddsATwoMillimetreBase() async throws {
        let script = try Script.session(turns: [[
            Script.started("s"), Script.call(AgentTools.measure), Script.call(AgentTools.addBase, ["thickness_mm": 2]),
            Script.say("The knob has a base."), Script.ended(),
        ]])
        try await withDesk("knob.3mf", scripts: [script]) { desk in
            expect(desk, size: [30, 30, 20])
            desk.session.send(Prompt("add a 2 mm base"))
            try await desk.settle()
            expect(desk, size: [30, 30, 22])
            #expect(desk.iterations.map(\.kind) == [.imported, .agent])
            let answers = await desk.launcher.sessions[0].notes.compactMap { if case .tool(_, let result) = $0 { result } else { nil } }
            #expect(answers.count == 2 && answers.allSatisfy { !$0.isError }, "\(answers)")
        }
    }
}
