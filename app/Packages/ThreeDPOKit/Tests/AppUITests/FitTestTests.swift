import AppKit
@testable import AppUI
import Core
import Foundation
import TestSupport
import Testing

/// The fit test piece's place in the window. In `HandoffTests`, as it sends a file of its own and
/// those tests run one at a time.
extension HandoffTests {
    /// The tray with a lid that has a clearance, and room in the section for what is tested.
    private func lidded(_ clearances: [String] = ["LID_CLEARANCE"], script: String? = "LID_CLEARANCE") throws -> (state: DesignState, folder: URL) {
        let (state, folder) = try SetupFixtures.printReady(named: "Tea Box")
        state.parameters += clearances.map { Parameter(name: $0, value: .number(0.25), unit: "mm") }
        state.fitTestParameter = script
        state.selection = nil
        return (state, folder)
    }

    private func piece(in folder: URL) throws -> FitTest {
        let file = folder.appending(component: "tray-fit-test.gcode.3mf")
        try Data("fake sliced fit test piece".utf8).write(to: file)
        let summary = SliceSummary(
            seconds: 1190, grams: 6.3, metres: 2.1, layers: 30, presets: SlicePresets(machine: "Bambu Lab P2S 0.4 nozzle", process: "0.20mm Standard @BBL P2S", plate: "Textured PEI Plate"),
            filaments: [FilamentUsage(slot: 1, name: "Bambu PLA Basic @BBL P2S", grams: 6.3, metres: 2.1)])
        return FitTest(parameter: "LID_CLEARANCE", clearances: [0.1, 0.15, 0.2, 0.25, 0.3], how: "Press the loose lid into each box.", size: [92, 40, 6],
                       printFile: PrintFile(file: file, name: FitTest.name(for: "Tea Box"), summary: summary))
    }

    /// Opens the window of a design whose piece has been sent.
    private func sent(_ body: (TestWindow, DesignState, PrintNotes, FakeLinkOpener) async throws -> Void) async throws {
        let (state, folder) = try lidded()
        defer { try? FileManager.default.removeItem(at: folder) }
        state.fitTest = try piece(in: folder)
        let links = FakeLinkOpener(), setup = SetupFixtures.setup(links: links)
        try await withShared(setup) {
            let window = await TestWindow(state, layout: WindowLayout(segment: .design))
            #expect(Controls.press("Send Fit Test Piece to Bambu Connect", in: window.window))
            await window.settle()
            try await body(window, state, setup.printNotes, links)
        }
    }

    // MARK: asking for one

    @Test func itIsOfferedOnlyWhereTheDesignHasAClearance() async throws {
        let (state, folder) = try lidded([])
        defer { try? FileManager.default.removeItem(at: folder) }
        await withShared(SetupFixtures.setup()) {
            let window = await TestWindow(state, layout: WindowLayout(segment: .design))
            #expect(!Controls.words(in: window.window).contains("Fit test piece"))
            state.parameters.append(Parameter(name: "LID_CLEARANCE", value: .number(0.2), unit: "mm"))
            await window.settle()
            #expect(Controls.words(in: window.window).contains("Fit test piece"))
            state.previewing = state.iterations.first?.id
            await window.settle()
            #expect(!Controls.words(in: window.window).contains("Fit test piece"), "an earlier iteration is on screen")
        }
    }

    @Test func theFirstTakesARequestAndTheNextNone() async throws {
        let (state, folder) = try lidded(script: nil)
        defer { try? FileManager.default.removeItem(at: folder) }
        await withShared(SetupFixtures.setup()) {
            let window = await TestWindow(state, layout: WindowLayout(segment: .design))
            #expect(Controls.words(in: window.window).contains("which takes a request"))
            #expect(Controls.press("Make a Fit Test Piece", in: window.window))
            #expect(window.actions.calls == [.send(Prompt("Make a fit test piece for lid clearance, so I can try the fit before I print the whole design."))])
            state.fitTestParameter = "LID_CLEARANCE"
            window.model.layout.segment = .design
            await window.settle()
            #expect(!Controls.words(in: window.window).contains("which takes a request"))
            #expect(Controls.press("Make a Fit Test Piece", in: window.window))
            #expect(window.actions.calls.last == .makeFitTest(around: nil))

            state.isTurnRunning = true
            window.model.makeFitTest(for: "LID_CLEARANCE")
            #expect(window.actions.calls.count == 2, "not while the agent works")
        }
    }

    @Test func aScriptForAnotherFitGoesToTheAgent() async throws {
        let (state, folder) = try lidded(["LID_CLEARANCE", "PEG_CLEARANCE"])
        defer { try? FileManager.default.removeItem(at: folder) }
        await withShared(SetupFixtures.setup()) {
            let window = await TestWindow(state, layout: WindowLayout(segment: .design))
            window.model.makeFitTest(for: "PEG_CLEARANCE", around: 0.45)
            #expect(window.actions.calls == [.send(Prompt("Make a fit test piece for peg clearance, so I can try the fit before I print the whole design. Try clearances around 0.018 in."))])
        }
    }

    // MARK: sending it

    @Test func theTestPieceIsSentAsWhatItIsAndNotAsTheDesign() async throws {
        try await sent { window, state, notes, links in
            let link = try #require(BambuConnectLink.importing(state.fitTest!.printFile.file, named: "Tea Box fit test piece"))
            #expect(links.opened == [link])
            #expect(link.absoluteString.contains("fit-test.gcode.3mf"))
            let words = Controls.words(in: window.window)
            #expect(words.contains("This sends the test piece, not your design. Nothing prints until you press Send in Bambu Connect."))
            #expect(words.contains("Bambu Connect was asked to open “Tea Box fit test piece”."))
            #expect(words.contains("may fit differently"))
            #expect(words.contains("3 dots, 0.008 in"))
            // The design has not been sent, so there is no print of it to note.
            #expect(notes.lastSent(of: state.designID) == nil && !words.contains("Note on the print you sent"))
            #expect(notes.lastFitTest(of: state.designID)?.print.design == "Tea Box fit test piece")
            #expect(window.actions.calls.isEmpty)
        }
    }

    // MARK: the answer

    @Test func theOneThatFittedSetsTheClearanceAndIsNoted() async throws {
        try await sent { window, state, notes, _ in
            #expect(Controls.press("3 dots, 0.008 in fits best", in: window.window))
            await window.settle()
            #expect(window.actions.calls == [.setParameter("LID_CLEARANCE", .number(0.2))])
            #expect(notes.notes.map(\.fit) == [FitResult(.fits, clearance: 0.2)])
            #expect(Controls.words(in: window.window).contains("The one with 3 dots, 0.008 in fits."))
            // The fixture still has the old value, as after an undo.
            #expect(Controls.press("Use 0.008 in in the Design", in: window.window))
            #expect(window.actions.calls.count == 2)
        }
    }

    @Test func allTooTightOffersMoreClearanceWithoutAnAgent() async throws {
        try await sent { window, state, notes, _ in
            // Opened again later: the piece is not there, and the place for the answer is.
            (state.fitTest, window.model.handOff) = (nil, nil)
            await window.settle()
            #expect(Controls.press("All Too Tight", in: window.window))
            await window.settle()
            #expect(notes.notes.map(\.fit) == [FitResult(.tooTight, clearance: 0.3)])
            #expect(window.actions.calls.isEmpty, "no step fitted, so the design stays as it is")
            #expect(Controls.press("Make One with More Clearance", in: window.window))
            #expect(window.actions.calls == [.makeFitTest(around: 0.45)])

            #expect(Controls.press("Change Answer", in: window.window))
            await window.settle()
            #expect(Controls.press("All Too Loose", in: window.window))
            await window.settle()
            #expect(notes.notes.map(\.fit) == [FitResult(.tooLoose, clearance: 0.1)])
            #expect(Controls.press("Make One with Less Clearance", in: window.window))
            #expect(window.actions.calls.last == .makeFitTest(around: 0))
        }
    }

    @Test func nothingSaysThatItWasPrinted() async throws {
        try await sent { window, _, _, _ in
            let words = Controls.words(in: window.window)
            #expect(words.contains("Once the test piece you sent has printed, which one fits best?"))
            #expect(!words.contains("was printed") && !words.contains("is printing"))
        }
    }

    @Test func aPieceThatCouldNotBeMadeSaysWhy() async throws {
        let (state, folder) = try lidded()
        defer { try? FileManager.default.removeItem(at: folder) }
        state.fitTestProblem = "fit_test.py, line 3: NameError"
        await withShared(SetupFixtures.setup()) {
            let window = await TestWindow(state, layout: WindowLayout(segment: .design))
            #expect(Controls.words(in: window.window).contains("The fit test piece could not be made. fit_test.py, line 3: NameError"))
            #expect(Controls.press("Ask Claude to Fix It", in: window.window))
            #expect(window.actions.calls == [.send(Prompt("The fit test piece could not be made. Fix it, and leave the design as it is. This was the reason: fit_test.py, line 3: NameError"))])
        }
    }

    @Test func itIsSaidWhenThePieceIsReady() throws {
        let (state, folder) = try lidded()
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = WindowModel(state: state, actions: RecordingDesignActions(), layout: WindowLayout())
        var announcer = Announcer()
        _ = announcer.news(in: model)
        state.isMakingFitTest = true
        #expect(announcer.news(in: model).isEmpty)
        (state.isMakingFitTest, state.fitTest) = (false, try piece(in: folder))
        #expect(announcer.news(in: model).map(\.text) == ["The fit test piece is ready."])
    }

    // MARK: pictures

    enum FitScene: String, CaseIterable { case fitTestReady, fitTestSent }

    @Test(arguments: FitScene.allCases, [false, true])
    func fitTestMatchesItsReference(scene: FitScene, dark: Bool) async throws {
        let (state, folder) = try lidded()
        defer { try? FileManager.default.removeItem(at: folder) }
        let test = try piece(in: folder)
        state.printFile = nil
        if scene == .fitTestReady { state.fitTest = test }
        let setup = SetupFixtures.setup()
        if scene == .fitTestSent, var print = SentPrint(test.printFile.summary, of: state) {
            (print.design, print.clearances) = (test.printFile.name, [:])
            setup.printNotes.sent(SentFitTest(print: print, parameter: test.parameter, clearances: test.clearances), of: state.designID)
        }
        try await withShared(setup) {
            let window = await TestWindow(state, layout: WindowLayout(segment: .design), dark: dark)
            try await expectReference("\(scene.rawValue)-\(dark ? "dark" : "light")", settle: window.settle, picture: window.picture)
        }
    }
}
