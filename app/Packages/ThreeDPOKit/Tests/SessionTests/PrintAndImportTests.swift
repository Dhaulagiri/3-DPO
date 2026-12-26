import Core
import DesignDocument
import Foundation
import Synchronization
import TestSupport
import Testing

@testable import Session

/// The print file, model files, and the units the agent is told about.
@MainActor
@Suite struct PrintAndImportTests {
    // MARK: the print file

    @Test func thePrintFileIsOfferedOnceThePartIsSlicedAndGoesNoFurther() async throws {
        let bench = try Bench("block-claude")
        try await bench.turn(firstPrompt)

        let file = try #require(bench.state.printFile)
        #expect(file.summary == bench.state.sliceSummary)
        // The file is the app's own copy, beside the folder the agent and the design's code
        // can write in, and outside the document.
        #expect(file.file.deletingLastPathComponent().path == bench.workingFolder.path + "-print")
        #expect(try Data(contentsOf: file.file) == Data("fake sliced file".utf8))
        let left = bench.workingFolder.appending(components: "designs", "block", "out", file.file.lastPathComponent)
        #expect(FileManager.default.fileExists(atPath: left.path))
        try Data("something else".utf8).write(to: left)
        #expect(try Data(contentsOf: file.file) == Data("fake sliced file".utf8), "what is left in the design's folder no longer matters")
        #expect(await bench.engine.calls.filter { $0 == "slice" }.count == 1, "the part was sliced once")

        // The file is for the part as it was: a change takes it away, and the new part brings another.
        bench.session.setParameter("HEIGHT", to: .number(14))
        #expect(bench.state.printFile == nil)
        try await bench.settle()
        try offered(bench)
        #expect(bench.state.printFile?.file != nil && bench.state.printFile?.summary == bench.state.sliceSummary)
    }

    /// The file on offer is of the part as it is now.
    private func offered(_ bench: Bench, _ location: SourceLocation = #_sourceLocation) throws {
        try #require(bench.state.printFile != nil, sourceLocation: location)
        #expect(bench.session.sliced?.hash == bench.session.built?.hash, sourceLocation: location)
        #expect(bench.session.built?.hash == bench.head?.codeHash, sourceLocation: location)
    }

    @Test func aPrintFileIsOfferedOnlyForThePartOnScreen() async throws {
        let bench = try Bench("block-claude")
        try await bench.turn(firstPrompt)
        try await bench.set("HEIGHT", to: 14)
        let first = bench.iterations[0].id

        // Each of these takes the file away at once, before anything has been built, and the
        // part that follows brings its own.
        try offered(bench)
        bench.session.setParameter("HEIGHT", to: .number(16))
        #expect(bench.state.printFile == nil)
        try await bench.settle()
        try offered(bench)

        bench.undo.undo()
        #expect(bench.state.printFile == nil)
        try await bench.settle()
        try offered(bench)

        bench.session.preview(first)
        #expect(bench.state.printFile == nil)
        bench.session.preview(nil)
        try await bench.settle()
        try offered(bench)

        bench.session.restore(first)
        #expect(bench.state.printFile == nil)
        try await bench.settle()
        try offered(bench)

        // Two values in a row: the file is of the last part, not of the one between.
        bench.session.setParameter("HEIGHT", to: .number(16))
        bench.session.setParameter("HEIGHT", to: .number(18))
        #expect(bench.state.printFile == nil)
        try await bench.settle()
        try offered(bench)
    }

    @Test func aColourStillBeingChosenHoldsTheFileBack() async throws {
        let bench = try await coloured()
        try await bench.settle()
        try offered(bench)
        bench.session.setBody("lid", to: BodyChoice(colour: "#FF0000"))
        #expect(bench.state.printFile == nil, "the colour is not saved yet")
        try await bench.settle()
        try offered(bench)
    }

    // MARK: the printer

    static let printer = PrinterSettings(
        model: "Bambu Lab P2S", nozzle: "0.4", plate: "Textured PEI Plate", process: "0.20mm Standard", filament: "Bambu PLA Basic")

    @Test func anotherFilamentIsWrittenToTheDocumentAndSlicedFor() async throws {
        let bench = try Bench("block-claude")
        try await bench.turn(firstPrompt)
        #expect(bench.session.printer == nil, "the bench's printer.toml has a model and nothing else")
        bench.session.setPrinter(Self.printer)
        try await bench.settle()
        #expect(bench.state.sliceIsCurrent)
        #expect(bench.state.printFile != nil)
        let slices = await bench.engine.calls.filter { $0 == "slice" }.count
        let changes = bench.changes

        var petg = Self.printer
        petg.filament = "Bambu PETG HF"
        bench.session.setPrinter(petg)
        #expect(bench.state.printFile == nil && !bench.state.sliceIsCurrent)
        #expect(bench.changes > changes, "the document has something to save")
        try await bench.settle()

        #expect(bench.session.printer == petg)
        #expect(PrinterSettings(toml: bench.package.printerSettings ?? "") == petg)
        #expect(try String(contentsOf: bench.workingFolder.appending(component: "printer.toml"), encoding: .utf8) == bench.package.printerSettings)
        #expect(await bench.engine.calls.filter { $0 == "slice" }.count == slices + 1)
        #expect(bench.iterations.count == 1, "the design has not changed")
        try offered(bench)

        bench.session.setPrinter(petg)
        #expect(!bench.session.isBusy, "nothing to do")
    }

    // MARK: colours

    @Test func aBodysColourIsAChoiceOfThePrinterSettings() async throws {
        let bench = try Bench("block-claude")
        try await bench.turn(firstPrompt)
        await bench.engine.setColoured(true)
        var chosen = Self.printer
        chosen.filament = "Bambu PETG HF"  // so that the coloured part is sliced
        bench.session.setPrinter(chosen)
        try await bench.settle()
        #expect(bench.state.bodies.map(\.colour) == ["#FFFFFF", "#FF0000"])
        #expect(bench.state.sliceSummary?.bodies == bench.state.bodies && bench.state.sliceSummary?.filamentChanges == 2)

        chosen.bodies = ["lid": BodyChoice(colour: "#0000FF")]
        bench.session.setPrinter(chosen)
        #expect(!bench.state.sliceIsCurrent)
        try await bench.settle()
        #expect(bench.state.sliceIsCurrent && bench.iterations.count == 1)
        #expect(bench.state.bodies.last == DesignBody(label: "lid", colour: "#0000FF", designColour: "#FF0000", slot: 2))
        #expect(bench.state.mesh?.bodies.last?.colour == "#0000FF")
        #expect(bench.state.sliceSummary?.filaments.map(\.colour) == ["#FFFFFF", "#0000FF"])

        // The document keeps it, and its figures are taken as they are.
        let again = try await bench.reopened()
        try await again.settle()
        #expect(again.state.printer == chosen && again.state.sliceIsCurrent)
        #expect(await again.engine.sliceRequests.count == 1, "only for its print file")
        try offered(again)
    }

    /// A design in two colours whose figures are the coloured part's.
    private func coloured(picture: Bool = false) async throws -> Bench {
        let bench = try Bench(scripts: [
            try Script.session(turns: [[Script.started("s"), Script.write(Script.block(extra: "# \(FakeEngine.coloursMarker)")), Script.build, Script.ended()]]),
        ], picture: picture)
        bench.session.setPrinter(Self.printer)
        try await bench.turn("A block with a red lid")
        #expect(bench.state.bodies.map(\.label) == ["block", "lid"] && bench.state.sliceIsCurrent)
        return bench
    }

    @Test func whatTheColoursCostIsKnownWhenThePartIsBuilt() async throws {
        let bench = try await coloured()
        #expect(bench.state.colourCost?.changes == 10 && bench.state.checks.contains { $0.name == ColourCost.check })
        let answers = await bench.launcher.sessions[0].notes.compactMap { note -> String? in if case .tool("3dpo_build", let result) = note { result?.text } else { nil } }
        let answer = try #require(answers.first)
        #expect(answer.contains("body:    block, #FFFFFF, Bambu PLA Basic (slot 1), the main colour, in 50 layers from 0 to 10 mm up"))
        #expect(answer.contains("body:    lid, #FF0000, Bambu PLA Basic (slot 2), 10 of the 10 changes of filament, in 10 layers from 8 to 10 mm up"))

        // While a control moves, before there is a full build, and with both in one colour.
        bench.session.setParameter("HEIGHT", to: .number(14))
        while bench.state.colourCost?.bodies.last?.high != 14 { try await Task.sleep(for: .milliseconds(1)) }
        try await bench.settle()
        bench.session.setBody("lid", to: BodyChoice(colour: "#FFFFFF"))
        try await bench.settle()
        #expect(bench.state.colourCost?.changes == 0)
    }

    @Test func aColourIsChosenAndUndoneAsOneStep() async throws {
        let bench = try await coloured()
        try await bench.settle()
        let (slices, before) = (await bench.engine.sliceRequests.count, bench.state.sliceSummary)

        // As a colour panel sends them.
        for colour in ["#0000F0", "#0000F8", "#0000FF"] { bench.session.setBody("lid", to: BodyChoice(colour: colour)) }
        #expect(bench.state.printer?.bodies == ["lid": BodyChoice(colour: "#0000FF")], "the control has moved at once")
        #expect(bench.state.printFile == nil && !bench.state.sliceIsCurrent && !bench.session.allowsUndo)
        try await bench.settle()
        #expect(bench.state.mesh?.bodies.last?.colour == "#0000FF" && bench.state.sliceIsCurrent)
        #expect(bench.state.sliceSummary?.filaments.map(\.colour) == ["#FFFFFF", "#0000FF"])
        #expect(await bench.engine.sliceRequests.count == slices + 1)
        #expect(bench.iterations.count == 1 && bench.head?.metrics?.slice == bench.state.sliceSummary)
        #expect(bench.package.printerSettings?.contains("lid = { colour = \"#0000FF\" }") == true)
        #expect(bench.undo.undoActionName == "Change Color of Lid")
        #expect(bench.session.record.notesForAgent.last?.contains("“lid” in #0000FF") == true)

        try await bench.undoOnce()
        #expect(bench.state.printer?.bodies == [:] && bench.state.mesh?.bodies.last?.colour == "#FF0000")
        #expect(bench.state.sliceIsCurrent && bench.state.sliceSummary == before)
        #expect(bench.package.printerSettings?.contains("[bodies]\nlid") == false)
        #expect(bench.notes.last == "Undid Change Color of Lid." && bench.undo.undoActionName == "Agent Change")
        #expect(bench.session.record.notesForAgent.filter { $0.hasPrefix(AgentText.coloursPrefix) }.count == 1)
        try await bench.redoOnce()
        #expect(bench.state.bodies.last?.colour == "#0000FF" && bench.notes.last == "Redid Change Color of Lid.")

        // Undo goes on through the steps before it, and leaves the colour chosen as it is then.
        try await bench.undoOnce()
        try await bench.undoOnce()
        #expect(bench.package.head == nil && !bench.undo.canUndo)
    }

    @Test func eachControlIsAStepAndTheSupportsAreLeftAlone() async throws {
        let bench = try await coloured()
        bench.session.setBody("lid", to: BodyChoice(colour: "#0000FF"))
        bench.session.setBody("lid", to: BodyChoice(colour: "#0000FF", filament: "Bambu PLA Matte"))
        bench.session.setBody("block", to: BodyChoice(colour: "#000000"))
        try await bench.settle()
        #expect(bench.undo.undoActionName == "Change Color of Block")
        bench.session.setSupports(.tree)
        try await bench.settle()
        try await bench.undoOnce()
        #expect(bench.undo.undoActionName == "Change Filament of Lid")
        try await bench.undoOnce()
        #expect(bench.state.printer?.bodies == ["lid": BodyChoice(colour: "#0000FF")] && bench.state.printer?.supports == .tree)

        // Back where it was before it was saved: nothing to undo and nothing to slice.
        let slices = await bench.engine.sliceRequests.count
        bench.session.setBody("lid", to: BodyChoice(colour: "#00FF00"))
        bench.session.setBody("lid", to: BodyChoice(colour: "#0000FF"))
        try await bench.settle()
        #expect(bench.undo.undoActionName == "Change Color of Lid" && bench.state.sliceIsCurrent)
        #expect(await bench.engine.sliceRequests.count == slices)
    }

    @Test func thePictureFollowsTheColoursAndSoDoesAnEarlierIteration() async throws {
        let bench = try await coloured(picture: true)
        func cached() throws -> String? {
            let head = try #require(bench.package.head)
            let mesh = try #require(bench.package.cachedFile(PackageLayout.Cached.mesh, of: head))
            return try ViewportMesh(data: mesh).bodies.last?.colour
        }
        #expect(try cached() == "#FF0000")
        let changes = bench.changes
        bench.session.setBody("lid", to: BodyChoice(colour: "#0000FF"))
        try await bench.settle()
        #expect(try cached() == "#0000FF" && bench.changes > changes && bench.state.previews.count == 1)

        // The choice is the design's and not an iteration's, so it holds after going back as well.
        try await bench.set("HEIGHT", to: 14)
        bench.session.setBody("lid", to: BodyChoice(colour: "#00FF00"))
        try await bench.settle()
        bench.session.goBack()
        try await bench.settle()
        #expect(bench.state.mesh?.bodies.last?.colour == "#00FF00" && bench.state.sliceIsCurrent)
        #expect(try cached() == "#00FF00")
    }

    @Test func coloursAreLockedWhileAnEarlierIterationIsShown() async throws {
        let bench = try await coloured()
        try await bench.set("HEIGHT", to: 14)
        bench.session.preview(bench.iterations[0].id)
        bench.session.setBody("lid", to: BodyChoice(colour: "#0000FF"))
        #expect(bench.state.printer?.bodies == [:] && !bench.session.isBusy)
    }

    @Test func theAgentIsToldWhatTheColoursCost() {
        let sliced = AgentText.sliced(DesignFixtures.nameTagSlice)
        #expect(sliced.contains("\n    slot 3: Bambu PLA Basic, #FFA500, 1.5 g, 1.3 g of it wasted\n  changes:  6 changes of filament, 3.9 g wasted on them\n"))
        var once = DesignFixtures.nameTagSlice
        once.filamentChanges = 1
        #expect(AgentText.sliced(once).contains("\n  changes:  1 change of filament, 3.9 g wasted on it\n"))
        #expect(!AgentText.sliced(DesignFixtures.slice(minutes: 10, grams: 5)).contains("slot"))
    }

    // MARK: supports

    @Test func supportsAreSavedAndSlicedWithAndTakeBackThePrintFile() async throws {
        let bench = try Bench("block-claude")
        try await bench.turn(firstPrompt)
        bench.session.setSupports(.tree)
        #expect(bench.state.printer == nil && !bench.session.isBusy, "there are no settings to change")
        bench.session.setPrinter(Self.printer)
        try await bench.settle()
        let without = try #require(bench.state.printFile?.summary)
        #expect(without.supports == .off)
        let (slices, changes) = (await bench.engine.sliceRequests.count, bench.changes)
        let undoable = bench.undo.undoActionName

        bench.session.setSupports(.tree)
        #expect(bench.state.printer?.supports == .tree, "the control has moved at once")
        #expect(bench.state.printFile == nil && !bench.state.sliceIsCurrent && bench.changes > changes)
        try await bench.settle()
        let with = try #require(bench.state.sliceSummary)
        #expect(bench.state.sliceIsCurrent && with.supports == .tree && with.grams > without.grams)
        #expect(await bench.engine.sliceRequests.count == slices + 1)
        #expect(bench.iterations.count == 1 && bench.head?.metrics?.slice == with)
        #expect(bench.undo.undoActionName == undoable, "like the filament, it is no undo step")
        #expect(bench.package.printerSettings?.contains("supports = \"tree\"") == true)
        #expect(try String(contentsOf: bench.workingFolder.appending(component: "printer.toml"), encoding: .utf8) == bench.package.printerSettings)

        // The document keeps it, and its figures are taken as they are.
        let again = try await bench.reopened()
        try await again.settle()
        #expect(again.state.printer?.supports == .tree && again.state.sliceIsCurrent)
        #expect(await again.engine.sliceRequests.count == 1, "only for its print file")
        #expect(again.state.sliceSummary == with)

        again.session.setSupports(.off)
        try await again.settle()
        #expect(again.state.sliceSummary == without)
    }

    @Test func theIterationNoLongerWarnsOfWhatSupportsHoldUp() async throws {
        let bench = try Bench("block-claude")
        try await bench.settle()
        await bench.engine.setOverhangs(true)
        try await bench.turn(firstPrompt)
        bench.session.setPrinter(Self.printer)
        try await bench.settle()
        func overhangs() -> [CheckStatus?] {
            [bench.state.checks, bench.head?.metrics?.checks ?? []].map { $0.first { $0.name == "overhangs" }?.status }
        }
        #expect(overhangs() == [.warn, .warn])
        bench.session.setSupports(.tree)
        try await bench.settle()
        #expect(overhangs() == [.ok, .ok])
        bench.session.setSupports(.off)
        try await bench.settle()
        #expect(overhangs() == [.warn, .warn])
    }

    @Test func undoingAChangeOfThePartKeepsTheSupports() async throws {
        let bench = try Bench("block-claude")
        try await bench.turn(firstPrompt)
        bench.session.setPrinter(Self.printer)
        try await bench.settle()
        bench.session.setParameter("HEIGHT", to: .number(18))
        try await bench.settle()
        bench.session.setSupports(.normal)
        try await bench.settle()
        try await bench.undoOnce()
        #expect(bench.state.printer?.supports == .normal)
        #expect(bench.state.sliceIsCurrent && bench.state.sliceSummary?.supports == .normal, "the earlier part was sliced without, so again")
    }

    @Test func anAgentTurnsSupportsOnForAUserWhoAskedForThem() async throws {
        func slice(_ supports: JSONValue) -> Script.Step { .step(.tool(.init(name: AgentTools.slice.name, arguments: ["supports": supports]))) }
        let bench = try Bench(scripts: [
            try Script.session(turns: [[Script.started("s"), slice("trees"), slice("tree"), Script.slice, Script.ended()]]),
        ])
        let file = bench.folder.appending(component: "knob.stl")
        try Data("generated".utf8).write(to: file)
        bench.session.importModel(from: file)
        bench.session.setPrinter(Self.printer)
        try await bench.settle()
        try await bench.turn("add supports")
        let answers = await bench.launcher.sessions[0].notes.compactMap { if case .tool(_, let result) = $0 { result } else { nil } }
        #expect(answers.map(\.isError) == [true, false, false])
        #expect(answers[0].text.hasPrefix("supports can be none, tree, normal."))
        #expect(answers[1].text.contains("  supports: tree") && answers[2].text.contains("  supports: tree"), "left out, the choice stays")
        #expect(bench.state.printer?.supports == .tree)
        #expect(bench.state.sliceIsCurrent && bench.state.sliceSummary?.supports == .tree)
        #expect(bench.texts.filter { $0.contains("supports for this design") }.count == 1)
        #expect(bench.package.printerSettings?.contains("supports = \"tree\"") == true)
    }

    /// The user went back to an older version while the agent's slice was waiting, so the turn is
    /// not recorded, and nothing the agent asked for in it is done either.
    @Test func anAgentsChoiceOfSupportsWaitsForNoRestoredVersion() async throws {
        let slice = Script.Step.step(.tool(.init(name: AgentTools.slice.name, arguments: ["supports": "tree"])))
        let bench = try Bench(scripts: [
            try Script.session(turns: [
                [Script.started("s"), Script.write(Script.block()), Script.build, Script.ended()],
                [Script.say("Working."), slice, Script.ended()],
            ]),
        ], pace: .milliseconds(30))
        try await bench.turn("A block")
        bench.session.setPrinter(Self.printer)
        try await bench.settle()
        // The design settles before the scripted agent has played the end of its turn.
        while await bench.launcher.sessions[0].isBusy { try await Task.sleep(for: .milliseconds(2)) }
        let old = try DesignPackage(fileWrapper: bench.package.fileWrapper())
        bench.session.send(Prompt("Print it with tree supports"))
        try await bench.wait("the agent to be working") { bench.texts.last == "assistant: Working." }
        let other = Gate()
        bench.session.work.add { _ in await other.wait() }
        try await bench.wait("its slice to wait behind the other work") { bench.session.work.waiting == 2 }
        bench.session.restoreVersion(old)
        await other.open()
        try await bench.settle()

        #expect(bench.state.printer?.supports == Self.printer.supports)
        #expect(!bench.texts.contains { $0.contains("supports for this design") })
        let answers = await bench.launcher.sessions[0].notes.compactMap { if case .tool(_, let result) = $0 { result } else { nil } }
        #expect(answers.last?.text.hasPrefix("The user went back to an earlier version") == true)
    }

    @Test func figuresForAnotherPrinterAreNotTakenForThisOnes() async throws {
        let bench = try Bench("block-claude")
        try await bench.turn(firstPrompt)
        bench.session.setPrinter(Self.printer)
        try await bench.settle()
        // The fake slicer always slices with the first printer's presets, so its figures never
        // match another's, as after a slice that failed or was never finished.
        var other = Self.printer
        other.nozzle = "0.6"
        bench.session.setPrinter(other)
        try await bench.settle()
        let again = try await bench.reopened()
        try await again.settle()
        #expect(again.session.printer == other)
        #expect(await again.engine.calls.contains("slice"), "the recorded figures are not for this printer")
    }

    @Test func aNewDesignsPrinterCanBeChangedBeforeThereIsAPart() async throws {
        let bench = try Bench()
        bench.session.setPrinter(Self.printer)
        try await bench.settle()
        #expect(bench.session.printer == Self.printer)
        #expect(await !bench.engine.calls.contains("slice"))
        #expect(bench.state.activity == .idle)
    }

    @Test func aReopenedDesignIsSlicedAgainForItsPrintFile() async throws {
        let bench = try Bench("block-claude")
        try await bench.turn(firstPrompt)
        let again = try await bench.reopened()
        try await again.settle()
        #expect(again.state.printFile != nil)
        #expect(await again.engine.calls.filter { $0 == "slice" }.count == 1)
        #expect(again.changes == 0, "the figures were known already")
    }

    @Test func aPartWithFailingChecksIsNotSliced() async throws {
        let script = try Script.session(turns: [
            [Script.started("s"), Script.write(Script.block(extra: "# \(FakeEngine.checkFailMarker)")), Script.slice, Script.ended()],
        ])
        let bench = try Bench(scripts: [script])
        try await bench.turn("A block")

        #expect(bench.iterations.count == 1)
        #expect(bench.iterations[0].checksFailed)
        #expect(bench.state.checksFailed)
        #expect(bench.state.sliceSummary == nil)
        #expect(bench.state.activity == Activity(.failed, "Checks failed"))
        #expect(await !bench.engine.calls.contains("slice"))
        let answer = await bench.launcher.sessions[0].notes.compactMap { if case .tool(_, let result) = $0 { result } else { nil } }.last
        #expect(answer?.isError == true)
        #expect(answer?.text.hasSuffix("error: the design has failing checks, so it was not sliced.") == true)
        #expect(bench.state.printFile == nil)
    }

    @Test func aSliceThatFailsIsReportedAndTheIterationStands() async throws {
        let bench = try Bench("block-claude")
        try await bench.settle()
        await bench.engine.setSliceError("the slicer did not start")
        try await bench.turn(firstPrompt)

        #expect(bench.iterations.count == 1)
        #expect(bench.iterations[0].metrics?.slice == nil)
        #expect(bench.state.activity == Activity(.failed, "Slicing failed: the slicer did not start"))
        #expect(bench.texts.last == "error: Slicing failed: the slicer did not start")
        #expect(bench.state.hasPart)
    }

    @Test func theSliceToolAnswersWithThePrintFigures() async throws {
        let script = try Script.session(turns: [[Script.started("s"), Script.write(Script.block()), Script.slice, Script.ended()]])
        let bench = try Bench(scripts: [script])
        try await bench.turn("A block")

        let answer = await bench.launcher.sessions[0].notes.compactMap { if case .tool(_, let result) = $0 { result } else { nil } }.last
        #expect(answer?.isError == false)
        #expect(answer?.text.contains("sliced for Bambu Lab P2S 0.4 nozzle, Textured PEI Plate") == true)
        #expect(await bench.engine.calls.filter { $0 == "slice" }.count == 1, "the slice the agent asked for is the iteration's")
        #expect(bench.iterations[0].metrics?.slice != nil)
    }

    // MARK: units

    @Test func theAgentIsToldWhichUnitsTheUserReadsAndWhenThatChanges() async throws {
        let bench = try Bench("block-claude")
        try await bench.turn(firstPrompt)
        let instructions = bench.workingFolder.appending(component: "AGENTS.md")
        #expect(try String(contentsOf: instructions, encoding: .utf8) == "The user reads sizes in inches.")

        bench.session.setUnits(.metric)
        #expect(bench.state.units == .metric)
        #expect(try String(contentsOf: instructions, encoding: .utf8) == "The user reads sizes in millimetres.")
        #expect(try String(contentsOf: bench.workingFolder.appending(component: "CLAUDE.md"), encoding: .utf8) == "The user reads sizes in millimetres.")
        // An agent that has read the old instructions is told with the next prompt.
        #expect(bench.session.record.notesForAgent.count == 1)
        #expect(bench.session.record.notesForAgent[0].hasPrefix("The user now reads sizes in millimetres:"))

        // Changing back and forth leaves one note, for where it ended up.
        bench.session.setUnits(.imperial)
        bench.session.setUnits(.metric)
        #expect(bench.session.record.notesForAgent.count == 1)
        #expect(bench.session.record.notesForAgent[0].hasPrefix("The user now reads sizes in millimetres:"))

        try await bench.set("HEIGHT", to: 14)
        #expect(bench.iterations[1].summary == "HEIGHT 10 → 14 mm")
    }

    /// The setting is one for the whole app: a design that is open follows it as it is changed.
    @Test func anOpenDesignFollowsTheSetting() async throws {
        let bench = try Bench()
        let choice = Mutex(DisplayUnits.imperial)
        var environment = bench.environment
        environment.units = { choice.withLock { $0 } }
        let open = Session(package: Session.newDesign(in: environment), undoManager: UndoManager(), environment: environment)
        #expect(open.state.units == .imperial)
        choice.withLock { $0 = .metric }
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: nil)
        #expect(open.state.units == .metric)
        await open.close()
    }

    @Test func aDesignWithNoAgentYetNeedsNoNoteAboutUnits() async throws {
        let bench = try Bench()
        try await bench.settle()
        bench.session.setUnits(.metric)
        #expect(bench.session.record.notesForAgent.isEmpty)
        #expect(try String(contentsOf: bench.workingFolder.appending(component: "AGENTS.md"), encoding: .utf8) == "The user reads sizes in millimetres.")
    }

    @Test func noStatusLineHasASizeInIt() async throws {
        // Sizes in a status line would be in the wrong units for half the users: figures travel
        // as numbers beside the words.
        let bench = try Bench("block-claude")
        try await bench.turn(firstPrompt)
        #expect(bench.state.activity.text == "Sliced")
        #expect(bench.state.activity.figures != nil)
    }

    // MARK: model files

    @Test func aModelFileComesInAsTheFirstIteration() async throws {
        let bench = try Bench()
        let file = bench.folder.appending(component: "Bracket.stl")
        try Data("solid generated\nendsolid generated\n".utf8).write(to: file)

        bench.session.importModel(from: file)
        try await bench.settle()

        #expect(bench.iterations.count == 1)
        #expect(bench.iterations[0].kind == .imported)
        #expect(bench.iterations[0].summary == "Bracket.stl")
        #expect(bench.state.size == [30, 20, 10])
        #expect(bench.titles == ["Bracket"])
        #expect(bench.undo.undoActionName == "Import Model")
        #expect(bench.package.code.contains("imported from Bracket.stl"))
        #expect(bench.state.shownFaces.isEmpty, "an imported model has no faces to name")
    }

    @Test func thePageLinkTheUserPastedIsKept() async throws {
        let bench = try Bench()
        try await bench.settle()
        bench.session.setSourcePageLink("  https://example.com/models/1  ")
        #expect(bench.state.source?.pageLink == "https://example.com/models/1")
        #expect(bench.package.sourceAttribution?.pageLink == "https://example.com/models/1")
        bench.session.setSourcePageLink("")
        #expect(bench.state.source?.pageLink == nil)
    }
}

/// The layers of the print file, which are read when they are asked for and never outlive it.
@MainActor @Suite struct LayerTests {
    private static func sliced() async throws -> Bench {
        let bench = try Bench(scripts: [try Script.session(turns: [[Script.started("s"), Script.write(Script.block()), Script.build, Script.ended()]])])
        try await bench.turn("A block")
        return bench
    }

    @Test func theyAreReadOnceWhenAskedFor() async throws {
        let bench = try await Self.sliced()
        #expect(bench.state.layers == nil && bench.state.printFile != nil)
        #expect(await !bench.engine.calls.contains("layers"), "a slice does not wait for them")
        bench.session.readLayers()
        bench.session.readLayers()
        #expect(bench.state.layers == .reading && !bench.session.isBusy)
        try await bench.wait("the layers") { bench.state.layers?.layers != nil }
        #expect(bench.state.layers?.layers?.layers.count == bench.state.sliceSummary?.layers)
        bench.session.readLayers()
        #expect(await bench.engine.calls.filter { $0 == "layers" }.count == 1)
    }

    @Test func theyGoTheMomentTheDesignChanges() async throws {
        let bench = try await Self.sliced()
        bench.session.readLayers()
        try await bench.wait("the layers") { bench.state.layers?.layers != nil }
        bench.session.setParameter("LENGTH", to: .number(60))
        #expect(bench.state.layers == nil && bench.state.printFile == nil, "at once")
        bench.session.readLayers()
        #expect(bench.state.layers == nil, "there is nothing to read")
        try await bench.settle()
        #expect(bench.state.layers == nil && bench.state.printFile != nil)

        // Of those still being read, nothing comes after a change.
        await bench.engine.setLayers(pause: .milliseconds(200))
        bench.session.readLayers()
        #expect(bench.state.layers == .reading)
        bench.session.setCopies(2)
        #expect(bench.state.layers == nil)
        try await bench.settle()
        try await Task.sleep(for: .milliseconds(300))
        #expect(bench.state.layers == nil)
        await bench.engine.setLayers()
        bench.session.readLayers()
        try await bench.wait("the layers") { bench.state.layers?.layers != nil }
        #expect(try #require(bench.state.layers?.layers).object.high.x - #require(bench.state.layers?.layers).object.low.x > 120, "both copies")
    }

    @Test func aFailureIsSaidAndCanBeTriedAgain() async throws {
        let bench = try await Self.sliced()
        await bench.engine.setLayers(error: "The sliced file could not be read.")
        bench.session.readLayers()
        try await bench.wait("the failure") { bench.state.layers != .reading }
        #expect(bench.state.layers == .failed("The sliced file could not be read."))
        #expect(bench.state.printFile != nil, "it can be printed all the same")
        await bench.engine.setLayers()
        bench.session.readLayers()
        try await bench.wait("the layers") { bench.state.layers?.layers != nil }
    }
}
