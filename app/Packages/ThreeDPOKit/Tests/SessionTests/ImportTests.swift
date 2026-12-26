import Core
import DesignDocument
import Foundation
import TestSupport
import Testing

@testable import Session

/// Model files the user downloaded: where they came from, whose print settings they are sliced
/// with, and changing them. The files here are stand-ins that the fake engine never reads.
@MainActor @Suite struct ImportTests {
    private static let credit = SourceAttribution(
        title: "Test Knob / Dial", designer: "Generated Designer", profileAuthor: "Generated Profile Author", licence: "BY-NC-ND")

    private static func project(plates: Int = 1, commands: Int = 0) -> ProjectInfo {
        ProjectInfo(plates: (1...plates).map { ProjectPlate(index: $0, objects: 1) },
                    filaments: [ProjectFilament(slot: 1, name: "Generated PLA")], layerCommands: commands)
    }

    private func bench(
        attribution: SourceAttribution? = nil, description: String? = nil, project: ProjectInfo? = nil,
        scripts: [ScriptedSession] = [], units: DisplayUnits = .imperial, imported: Bool = true
    ) async throws -> Bench {
        let bench = try Bench(scripts: scripts, units: units)
        try await bench.settle()
        await bench.engine.setImport(attribution: attribution, description: description, project: project)
        if imported { try await drop("knob.3mf", on: bench) }
        return bench
    }

    private func drop(_ name: String, on bench: Bench) async throws {
        let file = bench.folder.appending(component: name)
        try Data("generated".utf8).write(to: file)
        bench.session.importModel(from: file)
        try await bench.settle()
    }

    // MARK: where it came from

    @Test func anImportShowsItsSourceAndWhatItsLicenceAllows() async throws {
        let bench = try await bench(attribution: Self.credit, description: "<p>A knob.<img src='https://example.invalid/x.png'></p>")
        #expect(bench.iterations.map(\.kind) == [.imported])
        #expect(bench.state.source?.designer == "Generated Designer")
        #expect(bench.state.source?.profileAuthor == "Generated Profile Author")
        #expect(bench.state.source?.descriptionText == "A knob.")
        #expect(bench.state.sourceTerms == LicenceTerms(sharing: .forbidden, requiresCredit: true, allowsCommercialUse: false))
        #expect(bench.titles == ["Test Knob - Dial"])
        #expect(bench.package.sourceAttribution == bench.state.source)
        #expect(bench.notes == ["Imported a model of 12 triangles, 30.00 x 20.00 x 10.00 mm. It has no CAD faces, so a click selects a point on its surface."])

        let reopened = try await bench.reopened()
        try await reopened.settle()
        #expect(reopened.state.source == bench.state.source)
        #expect(reopened.state.sourceTerms == bench.state.sourceTerms)
    }

    @Test func aFileThatSaysNothingHasASourceThatMayNotBeShared() async throws {
        let bench = try await bench()
        #expect(bench.state.source == SourceAttribution())
        #expect(bench.state.sourceTerms == .unknown)
        #expect(bench.titles == ["knob"])
    }

    @Test func onlyAWebAddressIsTakenAsThePageLink() async throws {
        let bench = try await bench(attribution: Self.credit)
        bench.session.setSourcePageLink("https://example.com/models/1?key=secret")
        #expect(bench.package.sourceAttribution?.pageLink == "https://example.com/models/1")
        for wrong in ["bambu-connect://import-file?path=x", "not a link"] {
            bench.session.setSourcePageLink(wrong)
            #expect(bench.package.sourceAttribution?.pageLink == "https://example.com/models/1")
        }
        bench.session.setSourcePageLink(nil)
        #expect(bench.package.sourceAttribution?.pageLink == nil)
        #expect(bench.package.sourceAttribution?.designer == "Generated Designer")
    }

    @Test func aSecondModelIsRefusedAndNothingChanges() async throws {
        let bench = try await bench(attribution: Self.credit)
        let before = (bench.iterations, bench.package.code, bench.state.source)
        try await drop("other.stl", on: bench)
        #expect(bench.iterations == before.0 && bench.package.code == before.1 && bench.state.source == before.2)
        #expect(bench.notes.last?.hasPrefix("This design already has an imported model, and nothing was changed.") == true)
        #expect(await bench.engine.calls.filter { $0 == "import" }.count == 1)
    }

    /// The view fits the camera to a mesh only when the design says it is a new shape.
    @Test func onlyAModelThatWasImportedOrReshapedIsShownWhole() async throws {
        let bench = try await bench()
        let imported = try #require(bench.state.mesh)
        #expect(bench.state.meshShownWhole == imported)

        try await drop("other.stl", on: bench)
        #expect(bench.state.meshShownWhole == imported, "a refused import shows nothing new")
        bench.session.changeModel(.addBase(thickness: 2, margin: 0))
        try await bench.settle()
        #expect(bench.state.mesh != imported && bench.state.meshShownWhole == imported, "a base changes the size little")
        bench.session.changeModel(.scale(.factor(2)))
        try await bench.settle()
        #expect(bench.state.meshShownWhole == bench.state.mesh)
    }

    // MARK: whose print settings

    @Test func aProjectIsSlicedAsItsDesignerSetItUpFromTheAppsOwnCopy() async throws {
        let bench = try await bench(project: Self.project())
        #expect(bench.state.projectPrint == ProjectPrint(layerCommands: 0, choice: .designers))
        let request = try #require(await bench.engine.sliceRequests.last)
        guard case .project(let file) = request.source else { return #expect(Bool(false), "the shape was sliced, not the project") }
        #expect(!file.path.hasPrefix(bench.workingFolder.path + "/"), "the agent can write in the working folder")
        #expect(try Data(contentsOf: file) == Data("fake project".utf8))
        #expect(bench.state.sliceIsCurrent)
    }

    @Test func printerCommandsAtLayersWaitForTheUser() async throws {
        let bench = try await bench(project: Self.project(commands: 2))
        #expect(bench.state.projectPrint == ProjectPrint(layerCommands: 2, choice: nil))
        #expect(bench.state.activity == Activity(.waitingForUser, "Choose how to print this project"))
        #expect(bench.notes.last?.hasPrefix("This project includes printer commands its designer added at certain layers") == true)
        #expect(bench.state.printFile == nil)
        #expect(await bench.engine.sliceRequests.isEmpty, "nothing is sliced before the user has chosen")

        // Still so after the document has been closed and opened.
        let reopened = try await bench.reopened()
        try await reopened.settle()
        #expect(reopened.state.projectPrint?.choice == nil)
        #expect(await reopened.engine.sliceRequests.isEmpty)

        // The shape alone.
        reopened.session.chooseProjectSettings(.apps)
        try await reopened.settle()
        #expect(await reopened.engine.sliceRequests.map(\.source) == [.design])
        #expect(reopened.head?.metrics?.slice != nil)
        #expect(reopened.state.printFile != nil)

        // Going ahead with the commands after all. The old file is not left to be sent.
        reopened.session.chooseProjectSettings(.designers)
        #expect(reopened.state.printFile == nil && !reopened.state.sliceIsCurrent)
        try await reopened.settle()
        guard case .project = await reopened.engine.sliceRequests.last?.source else { return #expect(Bool(false), "not the project") }
        #expect(reopened.state.sliceIsCurrent)

        // The choice is the document's.
        let again = try await reopened.reopened()
        try await again.settle()
        #expect(again.state.projectPrint?.choice == .designers)
    }

    // MARK: the designer's filaments

    private static let twoFilaments = ProjectInfo(
        plates: [ProjectPlate(index: 1, objects: 1)],
        filaments: [ProjectFilament(slot: 1, name: "Generated PLA", colour: "#FF0000"), ProjectFilament(slot: 2, name: "Generated PLA Matte", colour: "#0000FF")])

    @Test func aDesignersFilamentInAnotherColourIsSlicedSoAndSavedWithTheDesign() async throws {
        let bench = try await bench(project: Self.twoFilaments)
        #expect(bench.state.projectSlots == [
            ProjectSlot(slot: 1, filament: "Generated PLA", designColour: "#FF0000"), ProjectSlot(slot: 2, filament: "Generated PLA Matte", designColour: "#0000FF"),
        ])
        bench.session.setProjectSlot(2, to: BodyChoice(colour: "#00FF00"))
        #expect(bench.state.projectSlots.last?.colour == "#00FF00" && !bench.state.sliceIsCurrent, "the window follows at once")
        try await bench.settle()
        let request = try #require(await bench.engine.sliceRequests.last)
        guard case .project = request.source else { return #expect(Bool(false), "the shape was sliced, not the project") }
        #expect(request.colourForSlot == [2: "#00FF00"] && request.filamentForSlot.isEmpty)
        #expect(bench.state.sliceIsCurrent && bench.state.sliceSummary?.filaments.map(\.colour) == ["#FF0000", "#00FF00"])
        #expect(bench.state.printFile != nil)
        #expect(await bench.engine.calls.filter { $0 == "full" }.count == 1, "only the slice is made again")

        bench.session.setProjectSlot(1, to: BodyChoice(filament: "Bambu PETG HF"))
        try await bench.settle()
        #expect(await bench.engine.sliceRequests.last?.filamentForSlot == [1: "Bambu PETG HF"])

        // Each choice is a step of its own.
        try await bench.undoOnce()
        #expect(bench.state.projectSlots.first?.choice == BodyChoice())
        #expect(await bench.engine.sliceRequests.last?.filamentForSlot == [:])
        try await bench.undoOnce()
        #expect(bench.state.projectSlots.last?.colour == "#0000FF")
        #expect(await bench.engine.sliceRequests.last?.colourForSlot == [:])
        try await bench.redoOnce()
        #expect(bench.state.projectSlots.last?.colour == "#00FF00" && bench.state.sliceIsCurrent)

        // The choice is the document's.
        let reopened = try await bench.reopened()
        try await reopened.settle()
        #expect(reopened.session.record.projectSlots == [2: BodyChoice(colour: "#00FF00")])
        #expect(await reopened.engine.sliceRequests.last?.colourForSlot == [2: "#00FF00"])
    }

    @Test func withTheAppsSettingsTheDesignersFilamentsAreNotOffered() async throws {
        let bench = try await bench(project: Self.twoFilaments)
        bench.session.setProjectSlot(2, to: BodyChoice(colour: "#00FF00"))
        try await bench.settle()
        bench.session.chooseProjectSettings(.apps)
        try await bench.settle()
        #expect(bench.state.projectSlots.isEmpty)
        #expect(await bench.engine.sliceRequests.last == SliceRequest())
        let slices = await bench.engine.sliceRequests.count
        bench.session.setProjectSlot(1, to: BodyChoice(colour: "#00FF00"))
        try await bench.settle()
        #expect(bench.session.record.projectSlots == [2: BodyChoice(colour: "#00FF00")])
        #expect(await bench.engine.sliceRequests.count == slices, "it is ignored")

        // Back with the designer's, the choice is as it was.
        bench.session.chooseProjectSettings(.designers)
        try await bench.settle()
        #expect(bench.state.projectSlots.last?.colour == "#00FF00")
        #expect(await bench.engine.sliceRequests.last?.colourForSlot == [2: "#00FF00"])
    }

    @Test func aChangedProjectIsSlicedWithTheAppsSettings() async throws {
        let bench = try await bench(project: Self.project(commands: 1))
        bench.session.changeModel(.addBase(thickness: 2, margin: 0))
        try await bench.settle()
        #expect(bench.state.projectPrint == nil)
        #expect(await bench.engine.sliceRequests.map(\.source) == [.design])

        // Undone, it is the project again, and the question is open again.
        try await bench.undoOnce()
        #expect(bench.state.projectPrint == ProjectPrint(layerCommands: 1, choice: nil))
        #expect(await bench.engine.sliceRequests.count == 1)
    }

    @Test func supportsOfAProjectPrintedAsDesignedAreItsDesigners() async throws {
        let bench = try await bench(project: Self.project())
        bench.session.setPrinter(PrintAndImportTests.printer)
        try await bench.settle()
        let slices = await bench.engine.sliceRequests.count
        bench.session.setSupports(.tree)
        #expect(bench.state.supportsAreTheDesigners && bench.state.printer?.supports == .off && !bench.session.isBusy)

        // With the app's settings the choice counts, and going back to the designer's leaves it.
        bench.session.chooseProjectSettings(.apps)
        bench.session.setSupports(.tree)
        try await bench.settle()
        #expect(bench.state.sliceSummary?.supports == .tree)
        bench.session.chooseProjectSettings(.designers)
        try await bench.settle()
        #expect(bench.state.sliceSummary?.supports == .off && bench.state.sliceIsCurrent)
        #expect(await bench.engine.sliceRequests.count > slices)
        let reopened = try await bench.reopened()
        try await reopened.settle()
        #expect(reopened.state.sliceIsCurrent && reopened.state.printer?.supports == .tree)
        // The designer's figures are not compared with the design's choice. It is sliced again
        // only for its print file.
        #expect(await reopened.engine.sliceRequests.count == 1)
        #expect(reopened.state.printFile != nil)
    }

    @Test(arguments: [Supports.tree, .off])
    func overhangsOfAProjectPrintedAsDesignedAreCheckedWithItsDesignersSupports(designers: Supports) async throws {
        let bench = try await bench(imported: false)
        await bench.engine.setImport(project: Self.project())
        await bench.engine.setOverhangs(true)
        await bench.engine.setProjectSupports(designers)
        try await drop("knob.3mf", on: bench)
        func overhangs(_ checks: [Check]?) -> Check? { checks?.first { $0.name == "overhangs" } }

        let designed = try #require(overhangs(bench.state.checks))
        #expect(designed.status == (designers == .off ? .warn : .ok) && designed.detail.contains("designer’s"))
        #expect(overhangs(bench.head?.metrics?.checks) == designed)

        // With 3-DPO's own settings it goes by the design's supports, which are off, and back again.
        bench.session.chooseProjectSettings(.apps)
        try await bench.settle()
        #expect(overhangs(bench.state.checks) == Check(name: "overhangs", status: .warn, detail: "turn on supports"))
        #expect(overhangs(bench.head?.metrics?.checks)?.detail == "turn on supports")
        bench.session.chooseProjectSettings(.designers)
        try await bench.settle()
        #expect(overhangs(bench.state.checks) == designed && overhangs(bench.head?.metrics?.checks) == designed)
        #expect(bench.state.sliceSummary?.supports == designers)
    }

    @Test func aProjectOfSeveralPlatesOpensOnItsFirstPlate() async throws {
        let project = Self.project(plates: 3)
        let bench = try await bench(project: project)
        #expect(bench.state.plateChoice == PlateChoice(plates: project.plates, current: 1))
        #expect(bench.state.size == [30, 20, 10])
        #expect(bench.notes.last == "This project has 3 plates, and plate 1 is open. To print another, choose it under Plate in the Design tab.")
        #expect(bench.state.projectPrint == ProjectPrint(layerCommands: 0, choice: .designers))
        let first = await bench.engine.sliceRequests.last
        guard case .project = first?.source else { return #expect(Bool(false), "not the project") }
        #expect(first?.plate == 1)
    }

    @Test func anotherPlateIsAnIterationSlicedAsDesigned() async throws {
        let bench = try await bench(project: Self.project(plates: 3))
        bench.session.choosePlate(3)
        try await bench.settle()
        #expect(bench.state.plateChoice?.current == 3)
        #expect(bench.state.size == [50, 20, 10])
        #expect(bench.iterations.map(\.kind) == [.imported, .imported])
        #expect(bench.iterations.last?.summary == "Plate 3")
        #expect(bench.package.sourceFileNames.contains("source.stl") && bench.package.sourceFileNames.contains("source-plate-3.stl"))
        #expect(bench.state.projectPrint?.choice == .designers && bench.state.sliceIsCurrent)
        let last = await bench.engine.sliceRequests.last
        guard case .project = last?.source else { return #expect(Bool(false), "not the project") }
        #expect(last?.plate == 3)
        #expect(bench.session.record.notesForAgent.last?.contains("source-plate-3.stl") == true)

        // Undone, the part is plate 1 again, and redone plate 3.
        try await bench.undoOnce()
        #expect(bench.state.plateChoice?.current == 1 && bench.state.size == [30, 20, 10])
        try await bench.redoOnce()
        #expect(bench.state.plateChoice?.current == 3)

        // The plate is the document's.
        let reopened = try await bench.reopened()
        try await reopened.settle()
        #expect(reopened.state.plateChoice?.current == 3 && reopened.state.size == [50, 20, 10])
    }

    @Test func aChangedPlateIsSlicedWithTheAppsSettings() async throws {
        let bench = try await bench(project: Self.project(plates: 2))
        bench.session.choosePlate(2)
        try await bench.settle()
        bench.session.changeModel(.addBase(thickness: 2, margin: 0))
        try await bench.settle()
        #expect(bench.state.projectPrint == nil && bench.state.plateChoice?.current == 2)
        #expect(await bench.engine.sliceRequests.last?.source == .design)
    }

    @Test func thePlateCannotChangeDuringATurnOrToOneThereIsNot() async throws {
        let bench = try await bench(project: Self.project(plates: 2))
        bench.session.choosePlate(5)
        bench.session.choosePlate(1)
        try await bench.settle()
        #expect(bench.iterations.count == 1)
        let plain = try await self.bench(project: Self.project())
        #expect(plain.state.plateChoice == nil)
    }

    @Test func theAgentCannotSliceBeforeTheUserHasChosen() async throws {
        let script = try Script.session(turns: [[Script.started("s"), Script.slice, Script.ended()]])
        let bench = try await bench(project: Self.project(commands: 1), scripts: [script])
        try await bench.turn("How long will it take?")
        let answer = try #require(await lastToolResult(bench))
        #expect(answer.isError && answer.text.contains("the user has first to choose"))
        #expect(await bench.engine.sliceRequests.isEmpty)
    }

    // MARK: changing it

    @Test(arguments: [
        (MeshOperation.addBase(thickness: 2, margin: 0), [30.0, 20, 12], "Added a 0.079 in base.", "Add Base"),
        (.scale(.factor(2)), [60, 40, 20], "Scaled the part by 2.", "Resize"),
        (.scale(.longestSide(60)), [60, 40, 20], "Scaled the part by 2.", "Resize"),
        (.scale(.side(.z, 20)), [60, 40, 20], "Scaled the part by 2.", "Resize"),
    ])
    func eachChangeIsOneIterationAndOneUndoStep(operation: MeshOperation, size: [Double], summary: String, action: String) async throws {
        let bench = try await bench()
        bench.session.changeModel(operation)
        try await bench.settle()
        #expect(bench.state.size == size)
        #expect(bench.iterations.map(\.kind) == [.imported, .tweak])
        #expect(bench.iterations[1].summary == summary)
        #expect(bench.iterations[1].metrics?.slice != nil)
        #expect(bench.undo.undoActionName == action)
        #expect(bench.session.record.notesForAgent.last?.contains("The code has the change.") == true)
        try await bench.undoOnce()
        #expect(bench.state.size == [30, 20, 10])
        try await bench.redoOnce()
        #expect(bench.state.size == size)
        #expect(bench.iterations.count == 2)
    }

    @Test func measuringChangesNothingAndIsForgottenWhenThePartChanges() async throws {
        let bench = try await bench()
        bench.session.changeModel(.measure)
        try await bench.settle()
        #expect(bench.state.measurement?.size == [30, 20, 10])
        #expect(bench.iterations.count == 1)
        #expect(bench.state.activity.text == "Sliced")
        bench.session.changeModel(.scale(.factor(2)))
        try await bench.settle()
        #expect(bench.state.measurement == nil)
    }

    @Test func aChangeThatDoesNotBuildIsTakenBack() async throws {
        let bench = try await bench()
        await bench.engine.setDoesNotBuild("HEIGHT", at: 12)
        let code = bench.package.code
        bench.session.changeModel(.addBase(thickness: 2, margin: 0))
        try await bench.settle()
        #expect(bench.iterations.count == 1)
        #expect(bench.codeInWorkingFolder == code)
        #expect(bench.state.size == [30, 20, 10] && bench.state.buildError == nil)
        #expect(bench.texts.last?.hasPrefix("error: The changed model did not build, so it is as it was before.") == true)
    }

    @Test func aDesignThatIsNotAModelFileIsLeftAlone() async throws {
        let bench = try Bench("block-claude")
        try await bench.turn(firstPrompt)
        bench.session.changeModel(.addBase(thickness: 2, margin: 0))
        try await bench.settle()
        #expect(bench.iterations.count == 1)
        #expect(await !bench.engine.calls.contains("mesh"))
    }

    @Test func aDesignMadeHereCanBeResizedAndStaysAsItWasIfItCannot() async throws {
        let bench = try Bench("block-claude")
        try await bench.turn(firstPrompt)
        bench.session.changeModel(.scale(.side(.y, 40)))
        try await bench.settle()
        #expect(bench.state.size == [80, 40, 20])
        #expect(bench.iterations.count == 2 && bench.undo.undoActionName == "Resize")

        bench.session.changeModel(.scale(.factor(10)))
        try await bench.settle()
        #expect(bench.state.resizeProblem == "The part would be too big for the printer.")
        #expect(bench.texts.last == "error: The part would be too big for the printer.")
        #expect(bench.state.size == [80, 40, 20] && bench.iterations.count == 2)

        bench.session.preview(bench.iterations[0].id)
        bench.session.changeModel(.scale(.factor(2)))
        #expect(bench.state.resizeProblem != nil, "ignored while an earlier iteration is shown")
        bench.session.preview(nil)
        bench.session.changeModel(.scale(.factor(0.5)))
        try await bench.settle()
        #expect(bench.state.size == [40, 20, 10] && bench.state.resizeProblem == nil && bench.iterations.count == 3)
    }

    // MARK: the agent

    private func lastToolResult(_ bench: Bench) async -> ToolResult? {
        await bench.launcher.sessions[0].notes.compactMap { if case .tool(_, let result) = $0 { result } else { nil } }.last
    }

    @Test func theAgentChangesAModelWithTheSameTools() async throws {
        let script = try Script.session(turns: [[
            Script.started("s"), Script.call(AgentTools.measure), Script.call(AgentTools.addBase, ["thickness_mm": 2]),
            Script.say("The knob has a 0.08 in base."), Script.ended(),
        ]])
        let bench = try await bench(attribution: Self.credit, scripts: [script])
        try await bench.turn("add a 2 mm base")
        #expect(await bench.engine.meshOperations == [.measure, .addBase(thickness: 2, margin: 0)])
        let answer = try #require(await lastToolResult(bench))
        #expect(!answer.isError && answer.text.hasPrefix("Added a 2 mm base. part.py has the change"))
        #expect(bench.iterations.map(\.kind) == [.imported, .agent])
        #expect(bench.iterations[1].summary == "add a 2 mm base")
        #expect(bench.iterations[1].metrics?.size == [30, 20, 12])
        #expect(!bench.iterations[1].checksFailed)
        #expect(bench.undo.undoActionName == "Agent Change")
    }

    @Test(arguments: [
        (AgentTools.scale, JSONValue.object(["factor": 2, "longest_mm": 50])), (AgentTools.scale, .object([:])), (AgentTools.addBase, JSONValue.object(["thickness_mm": "2 mm"])),
        (AgentTools.addBase, JSONValue.object(["thickness_mm": 2, "margin_mm": "wide"])), (AgentTools.fitTo, JSONValue.object(["opening": 0.5])),
    ])
    func aToolCallThatMakesNoSenseIsRefused(tool: AgentTool, arguments: JSONValue) async throws {
        let script = try Script.session(turns: [[Script.started("s"), Script.call(tool, arguments), Script.ended()]])
        let bench = try await bench(scripts: [script])
        try await bench.turn("change it")
        #expect(await lastToolResult(bench)?.isError == true)
        #expect(await bench.engine.meshOperations.isEmpty)
        #expect(bench.iterations.count == 1)
    }
}

extension Script {
    static func call(_ tool: AgentTool, _ arguments: JSONValue = [:]) -> Step {
        .step(.tool(.init(name: tool.name, arguments: arguments)))
    }
}
