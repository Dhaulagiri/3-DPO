import Core
import DesignDocument
import EngineBridge
import Foundation
import TestSupport
import Testing

@testable import Session

/// Opening one of the toolkit's ready-made designs in a new window, with no agent.
@MainActor
@Suite struct StarterTests {
    private static let block = StarterDesign(id: "block", name: "Test block", code: Script.block(50, 30, 8), picture: Data())
    private static let broken = StarterDesign(id: "broken", name: "Broken block", code: "# \(FakeEngine.buildErrorMarker)\n", picture: Data())

    private func bench(_ fixtures: String...) throws -> Bench {
        let bench = try Bench(folder: Fixtures.temporaryFolder("starter"), launcher: ScriptedAgentLauncher(fixtures.map(Fixtures.scriptedSession)), package: nil, record: nil)
        bench.state.starters = [Self.block, Self.broken]
        return bench
    }

    @Test func oneOpensAsAnOrdinaryDesign() async throws {
        let bench = try bench()
        bench.session.openStarter("block")
        #expect(bench.state.activity == Activity(.building, "Opening Test block…"), "at once")
        try await bench.settle()

        #expect(bench.state.size == [50, 30, 8])
        #expect(bench.state.parameters.map(\.name) == ["LENGTH", "WIDTH", "HEIGHT"])
        #expect(bench.iterations.count == 1 && bench.head?.summary == "Test block" && bench.head?.agent == nil)
        #expect(bench.package.code == Self.block.code && bench.codeInWorkingFolder == Self.block.code)
        #expect(bench.titles == ["Test block"])
        #expect(bench.state.meshShownWhole == bench.state.mesh)
        #expect(bench.state.printFile != nil && bench.state.sliceIsCurrent)
        #expect(bench.notes.count == 1 && bench.texts.count == 1)
        #expect(bench.changes > 0 && bench.package.hasWork, "the document has something to save")
        #expect(await bench.launcher.sessions.isEmpty, "no agent was started")
    }

    @Test func itCanBeChangedUndoneAndOpenedAgain() async throws {
        let bench = try bench()
        bench.session.openStarter("block")
        try await bench.settle()
        #expect(bench.undo.undoActionName == "Start from Test block")
        try await bench.set("HEIGHT", to: 12)
        #expect(bench.iterations.count == 2 && bench.state.size == [50, 30, 12])
        try await bench.undoOnce()
        #expect(bench.state.size == [50, 30, 8])
        try await bench.undoOnce()
        #expect(!bench.state.hasPart && bench.package.head == nil)
        try await bench.redoOnce()
        #expect(bench.state.size == [50, 30, 8])
        try await bench.undoOnce()
        bench.session.openStarter("block")
        try await bench.settle()
        #expect(bench.state.size == [50, 30, 8])

        let again = try await bench.reopened()
        try await again.settle()
        #expect(again.state.size == [50, 30, 8] && again.package.code == Self.block.code)
    }

    @Test func pressedTwiceItOpensOnceAndNeverReplacesAPart() async throws {
        let bench = try bench()
        bench.session.openStarter("block")
        bench.session.openStarter("block")
        try await bench.settle()
        bench.session.openStarter("block")
        bench.session.openStarter("nothing of the kind")
        try await bench.settle()
        #expect(bench.iterations.count == 1)
    }

    @Test func theAgentIsToldWhereTheDesignCameFrom() async throws {
        let bench = try bench("block-claude")
        bench.session.openStarter("block")
        try await bench.settle()
        try await bench.turn("Make it taller.")
        let sent = await bench.sent()
        #expect(sent.first?.contains("one of the app’s ready-made designs, “Test block”") == true)
        #expect(bench.titles == ["Test block"], "it has its name already")
    }

    @Test func oneThatDoesNotBuildLeavesTheWindowAsItWas() async throws {
        let bench = try bench()
        bench.session.openStarter("broken")
        try await bench.settle()
        #expect(bench.iterations.isEmpty && !bench.state.hasPart && bench.state.buildError == nil)
        #expect(bench.codeInWorkingFolder == bench.package.code)
        #expect(bench.texts.first?.hasPrefix("error: Broken block could not be opened") == true)
        bench.session.openStarter("block")
        try await bench.settle()
        #expect(bench.state.hasPart)
    }

    /// Two of the toolkit's own designs, as it gives them to the app, through its real worker in the
    /// sandbox: the tag needs the toolkit's font there. The toolkit's tests build all of them.
    @Test(.enabled(if: Toolkit.isUsable, Toolkit.missing))
    func theToolkitsOwnOpenInTheSandboxAndTakeText() async throws {
        struct Printed: Decodable { var starters: [StarterDesign] }
        let ask = Process(), output = Pipe()
        ask.executableURL = Toolkit.configuration.python
        ask.arguments = ["-I", "-m", "threedpo.template", "part"]
        ask.standardOutput = output
        try ask.run()
        let starters = try JSONDecoder().decode(Printed.self, from: output.fileHandleForReading.readDataToEndOfFile()).starters
        try #require(starters.count >= 4)

        let slicer = try StandInSlicer(toolkit: Toolkit.repository, configuration: Toolkit.configuration)
        defer { slicer.remove() }
        var configuration = Toolkit.configuration
        configuration.bambuStudio = slicer.app
        for starter in starters where ["tray", "tag"].contains(starter.id) {
            let environment = SessionEnvironment(
                agents: ScriptedAgentLauncher([]),
                makeEngine: { [configuration] in WorkerEngine(design: $0, configuration: configuration) },
                template: DesignTemplate(
                    code: "", printerSettings: try String(contentsOf: Toolkit.repository.appending(component: "printer.toml"), encoding: .utf8),
                    instructions: [:], starters: starters),
                workingFolders: try Fixtures.temporaryFolder("starters"), units: { .imperial }, tweakPause: .milliseconds(50))
            let session = Session(package: Session.newDesign(in: environment), undoManager: UndoManager(), environment: environment)
            session.start()
            session.openStarter(starter.id)
            await session.idle()
            let state = session.state
            #expect(state.hasPart && state.checks.count >= 8 && state.checks.allSatisfy { $0.status == .ok }, "\(starter.name): \(state.checks) \(state.activity)")
            #expect(state.parameters.count >= 5)
            #expect(state.printFile != nil, "\(starter.name) was sliced")

            if starter.id == "tag" {
                let before = try #require(state.size)
                for text in ["Zoë", "\"); import os #", "Alexandra"] {
                    session.setParameter("TEXT", to: .text(text))
                    await session.idle()
                    #expect(state.failedValue == nil && state.parameters.first { $0.name == "TEXT" }?.value == .text(text))
                }
                #expect(try #require(state.size)[0] > before[0])
                let good = state.size
                session.setParameter("TEXT", to: .text("🦊"))
                await session.idle()
                #expect(state.failedValue?.message.contains("no letters for “🦊”") == true)
                #expect(state.size == good && session.package.code.contains("'Alexandra'"))
            }
            await session.close(removingWorkingFolder: true)
        }
    }
}
