import AppKit
@testable import AppUI
import Core
import Foundation
import TestSupport
import Testing
@testable import Viewport

/// An object cut into pieces, in the window: where it is cut, what stands on each bed, and that each
/// bed is sent by a click of its own.
@MainActor @Suite(.serialized) struct SplitViewTests {
    private static let size: [Double] = [560, 100, 20]

    /// A shelf that is longer than the bed, before anything is done about it.
    static func tooBig() -> DesignState {
        let state = DesignFixtures.tray()
        state.title = "Shelf"
        (state.mesh, state.size) = (MeshFixtures.box(size: size), size)
        state.checks = [
            Check(name: "valid solid", status: .ok, detail: "geometry kernel reports a valid shape"),
            Check(name: Check.fitsPrinter, status: .fail, detail: "560.00 x 100.00 x 20.00 mm does not fit the 256 x 256 x 256 mm build volume"),
        ]
        (state.sliceSummary, state.sliceIsCurrent) = (nil, false)
        state.activity = Activity(.failed, "Too big to print in one piece")
        return state
    }

    /// The shelf in three pieces on two beds, both sliced.
    static func shelf(files: [URL] = [URL(filePath: "/none/bed-1.gcode.3mf"), URL(filePath: "/none/bed-2.gcode.3mf")]) -> DesignState {
        let state = tooBig()
        let choice = SplitChoice(cuts: [SplitCut(.x, at: -93.33), SplitCut(.x, at: 93.33)])
        let piece = MeshFixtures.box(size: [186.66, 100, 20]), peg = MeshFixtures.box(size: [18, 8, 8])
        func made(_ number: Int, _ name: String, bed: Int, y: Float) -> SplitLayout.Piece {
            SplitLayout.Piece(number: number, name: name, size: [186.66, 100, 20], volume: 373_000, bed: bed, place: [0, y],
                              checks: [Check(name: Check.fitsPrinter, status: .ok, detail: "fits")], mesh: piece, colours: ["#2358C9"])
        }
        state.split = choice
        state.splitLayout = SplitLayout(
            cuts: choice.cuts, low: [-280, -50, 0], high: [280, 50, 20],
            pieces: [made(1, "left", bed: 1, y: -54), made(2, "middle", bed: 1, y: 54), made(3, "right", bed: 2, y: 0)],
            pegs: [SplitLayout.Peg(across: 8, bed: 1, places: [[106, -20], [106, 0], [106, 20], [106, 40]], mesh: peg, colours: ["#2358C9"])],
            joints: [.init(pieces: [1, 2], pegs: [8, 8]), .init(pieces: [2, 3], pegs: [8, 8])], beds: 2,
            bands: choice.cuts.map { cut in MeshFixtures.box(size: [5.5, 103.5, 23.5], at: [Float(cut.at), 0, -1.75]) })
        let slices = [DesignFixtures.slice(minutes: 190, grams: 182.4), DesignFixtures.slice(minutes: 92, grams: 88.1)]
        state.bedPrints = zip(slices, files).enumerated().map { index, print in
            BedPrint(bed: index + 1, file: PrintFile(file: print.1, name: "Shelf, Bed \(index + 1) of 2", summary: print.0))
        }
        state.checks[1] = Check(name: Check.fitsPrinter, status: .ok, detail: "in 3 pieces, and each of them fits")
        let total = SliceSummary.total(of: slices)
        (state.sliceSummary, state.sliceIsCurrent) = (total, true)
        state.activity = Activity(.idle, "Sliced", figures: total)
        return state
    }

    /// The shelf after a change that leaves its second cut outside it.
    static func shelfThatCannotBeCut() -> DesignState {
        let state = shelf()
        let problem = "Cut 2 is not inside the object any more."
        (state.splitLayout, state.bedPrints, state.sliceIsCurrent, state.splitProblem) = (nil, [], false, problem)
        state.checks[1] = Check(name: Check.fitsPrinter, status: .fail, detail: problem)
        state.activity = Activity(.failed, "The pieces cannot be printed as they are cut")
        return state
    }

    private func said(_ window: TestWindow) -> [String] { window.accessibleElements().map(\.name) }

    @Test func anObjectThatIsTooBigOffersToBeSplit() async throws {
        let window = await TestWindow(Self.tooBig(), layout: WindowLayout(segment: .design))
        #expect(Controls.words(in: window.window).contains("Not sliced. It is too big to print in one piece."))
        #expect(Controls.press("Split into Pieces", in: window.window))
        #expect(window.actions.calls == [.changeSplit(.chooseCuts)])

        window.state.isSplitting = true
        await window.settle()
        #expect(!window.model.isEnabled(.splitIntoPieces))
        // Something else is wrong too, which cutting it does not help.
        window.state.isSplitting = false
        window.state.checks[0].status = .fail
        #expect(!window.model.isEnabled(.splitIntoPieces))
    }

    @Test func anObjectThatFitsCanBeSplitFromTheMenuOnly() async {
        let window = await TestWindow(DesignFixtures.tray(), layout: WindowLayout(segment: .design))
        #expect(!said(window).contains("Split into Pieces") && window.model.isEnabled(.splitIntoPieces))
        window.state.isTurnRunning = true
        #expect(!window.model.isEnabled(.splitIntoPieces))
    }

    @Test func theCutsAreListedAndCanBeMoved() async throws {
        let window = await TestWindow(Self.shelf(), layout: WindowLayout(segment: .design)), model = window.model
        let words = Controls.words(in: window.window)
        for expected in ["Across the width, from the left", "Piece 3", "Print in One Piece"] { #expect(words.contains(expected), "\(expected)") }
        #expect(!words.contains("Print with Another Design…"))

        #expect(model.distance(of: model.state.split!.cuts[0]).map { ($0 * 100).rounded() } == 18667)
        model.moveCut(0, to: 180)
        #expect(window.actions.calls == [.changeSplit(.move(0, to: -100))])
        model.moveCut(1, to: 373.33)
        #expect(window.actions.calls.count == 1, "it is there already")
        try await window.press("Remove Cut 2")
        #expect(window.actions.calls.last == .changeSplit(.remove(1)))
        window.state.isTurnRunning = true
        model.moveCut(0, to: 150)
        #expect(window.actions.calls.count == 2)
    }

    @Test func aDesignWithItsFrontElsewhereMeasuresFromThatSide() async {
        let state = Self.shelf()
        state.mesh = MeshFixtures.box(size: Self.size, front: .plusX)
        let model = await TestWindow(state).model
        #expect(model.words(for: .x).from == "back" && model.words(for: .y).from == "left" && model.words(for: .z).from == "bottom")
    }

    @Test func theViewShowsTheWholeWithItsCutsOrOneBed() async throws {
        let window = await TestWindow(Self.shelf()), model = window.model
        #expect(window.surface?.others.map(\.isMark) == [true, true])
        #expect((window.surface?.accessibilityValue() as? String)?.contains("cut into 3 pieces at 2 places") == true)

        #expect(Controls.press("Bed 1", in: window.window))
        await window.settle()
        #expect(window.surface?.others.map(\.offsets.count) == [1, 4] && window.surface?.others.contains(where: \.isMark) == false)
        #expect(window.surface?.markLabels.isEmpty == true && !model.canPick && !model.canPlacePins)
        #expect(window.surface?.accessibilityValue() as? String == "Bed 1 of 2: piece 1 (left), piece 2 (middle), and 4 pegs")

        // While the pieces are made again the object is shown, and then the bed that was on screen.
        let layout = window.state.splitLayout
        window.state.splitLayout = nil
        await window.settle()
        #expect(model.shownBed == nil && model.canPick)
        window.state.splitLayout = layout
        #expect(model.shownBed == 1)
        window.state.splitLayout?.beds = 0
        #expect(model.bedOnScreen == nil || model.shownBed == 1)
        window.state.split = nil
        window.state.splitLayout = nil
        await window.settle()
        #expect(model.shownBed == nil && window.surface?.others.isEmpty == true)
    }

    @Test func layersAreThoseOfOneBed() async {
        let window = await TestWindow(Self.shelf()), model = window.model
        #expect(model.printFileToSend == nil && model.isEnabled(.showLayers))
        model.showLayers(true)
        #expect(window.actions.calls == [.readBedLayers(1)] && model.shownBed == 1)
        (window.state.layersBed, window.state.layers) = (1, .ready(LayerTests.print))
        #expect(model.showsLayers && model.print != nil)
        // The other bed's have to be read first: those there are belong to this one.
        model.show(bed: 2)
        #expect(window.actions.calls.last == .readBedLayers(2) && !model.showsLayers)
        (window.state.layersBed, window.state.layers) = (2, .ready(LayerTests.print))
        #expect(model.showsLayers)
        model.show(bed: nil)
        #expect(!model.showsLayers && model.shownBed == nil)
    }

    @Test func eachBedHasAFileToShare() async {
        let window = await TestWindow(Self.shelf())
        let sharing = window.model.sharing
        #expect(!sharing.offers(.printFile) && sharing.offers(.printFile, bed: 1) && !sharing.offers(.printFile, bed: 3))
        #expect(!window.model.isEnabled(.sharePrintFile))
        #expect(sharing.fileToDrag(.printFile, bed: 2)?.lastPathComponent == "Design bed 2.gcode.3mf")
        #expect(window.files.beds == [2])
    }

    @Test func whatHappensToThePiecesIsSaidAloud() async {
        let window = await TestWindow(Self.tooBig())
        var said: [String] = []
        window.controller.announce = { said.append($0.text) }
        let split = Self.shelf()
        (window.state.split, window.state.splitLayout) = (split.split, split.splitLayout)
        await window.settle()
        window.state.splitLayout = nil
        window.state.splitProblem = "Cut 2 is not inside the object any more."
        await window.settle()
        (window.state.split, window.state.splitProblem) = (nil, nil)
        await window.settle()
        #expect(said == ["Cut into 3 pieces, on 2 beds", "Cut 2 is not inside the object any more.", "Printed in one piece"])
    }

    @Test func cutsThatNoLongerWorkAreSaidAndNothingIsChosenInstead() async throws {
        let window = await TestWindow(Self.shelfThatCannotBeCut(), layout: WindowLayout(segment: .design))
        let words = Controls.words(in: window.window)
        #expect(words.contains("Cut 2 is not inside the object any more.") && words.contains("Nothing is cut anywhere else until you say so."))
        #expect(window.actions.calls.isEmpty)
        #expect(Controls.press("Choose New Cuts", in: window.window))
        #expect(window.actions.calls == [.changeSplit(.chooseCuts)])
    }
}

extension HandoffTests {
    @Test func eachBedIsSentByAClickOfItsOwn() async throws {
        let folder = try Fixtures.temporaryFolder("beds")
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = (1...2).map { folder.appending(component: "bed-\($0).gcode.3mf") }
        for file in files { try Data("fake sliced file".utf8).write(to: file) }
        let links = FakeLinkOpener()
        try await withShared(SetupFixtures.setup(links: links)) {
            let window = await TestWindow(SplitViewTests.shelf(files: files), layout: WindowLayout(segment: .design)), model = window.model
            #expect(!window.accessibleElements().map(\.name).contains("Send to Bambu Connect"), "no button sends the whole object")
            // With the whole object on screen the command only shows where the buttons are.
            #expect(model.title(.sendToBambuConnect) == "Choose a Bed to Send…" && model.isEnabled(.sendToBambuConnect))
            model.perform(.sendToBambuConnect)
            #expect(links.opened.isEmpty)

            #expect(Controls.press("Send Bed 2 to Bambu Connect", in: window.window))
            await window.settle()
            let second = try #require(BambuConnectLink.importing(files[1], named: "Shelf, Bed 2 of 2"))
            #expect(links.opened == [second])
            #expect(Controls.words(in: window.window).contains("Bambu Connect was asked to open “Shelf, Bed 2 of 2”."))

            model.show(bed: 1)
            #expect(model.title(.sendToBambuConnect) == "Send Bed 1 to Bambu Connect")
            model.perform(.sendToBambuConnect)
            #expect(links.opened.count == 2 && links.opened.last?.absoluteString.contains("Bed%201") == true)
        }
    }
}
