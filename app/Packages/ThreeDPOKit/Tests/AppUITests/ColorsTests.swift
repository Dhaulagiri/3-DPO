import AppKit
@testable import AppUI
import Core
import TestSupport
import Testing
@testable import Viewport

/// A part in several colours in the design's window: its pieces, what they cost, and a face of one.
@MainActor @Suite(.serialized) struct ColorsTests {
    private func window(_ state: DesignState) async -> TestWindow { await TestWindow(state, layout: WindowLayout(segment: .design)) }
    private func said(_ window: TestWindow) -> [String] { window.accessibleElements().map(\.name) }

    // MARK: names

    @Test(arguments: [
        ("#6FA36B", "Green"), ("#00AE42", "Green"), ("#F4E3BC", "Cream"), ("#1A1A1A", "Black"), ("#FFA500", "Orange"), ("#F7F3E8", "White"),
        ("#FFFFFF", "White"), ("#0A2E6B", "Dark blue"), ("#8A8D8F", "Gray"), ("#0B3D1E", "Dark green"),
    ])
    func aColourHasThePlainNameNearestToIt(hex: String, name: String) { #expect(ColorName.of(hex) == name) }

    @Test func whatIsNoColourHasNoName() {
        #expect(ColorName.of(nil) == "No color" && ColorName.of("green") == "No color")
        for usual in ColorName.usual { #expect(ColorName.of(usual.hex) == usual.name) }
    }

    @Test func aPiecesNameIsWords() {
        #expect(Piece.name("left_eye") == "Left eye" && Piece.name("tag") == "Tag")
    }

    // MARK: the section

    @Test func aPartInOneColourHasNoSuchSection() async {
        let window = await window(DesignFixtures.tray())
        #expect(window.model.pieces.isEmpty && window.model.bodyColours == nil && window.model.colourCost == nil)
        #expect(!said(window).contains("Colors"))
    }

    @Test func eachPieceHasARowThatNamesItsColour() async {
        let window = await window(DesignFixtures.nameTag())
        #expect(window.model.pieces.map(\.name) == ["Tag", "Name", "Rim"])
        #expect(window.model.pieces.map(\.colourName) == ["White", "Black", "Orange"])
        let said = said(window)
        #expect(said.contains("Colors") && said.contains("Color changes: 6") && said.contains("Purged: 3.9 g") && said.contains("Added time: 12 min"))
        #expect(said.contains("Name: About 3 of the 6 changes") && said.contains("Tag: The main color"))
        #expect(said.contains { $0.hasPrefix("Other color for Rim") })
        #expect(!said.contains("Ask for a Cheaper Color Layout"), "six changes are few")
    }

    @Test func aChosenColourGoesToTheDesign() async throws {
        let window = await window(DesignFixtures.nameTag())
        let model = window.model, rim = try #require(model.pieces.last)
        model.set(rim, colour: rim.colour)
        #expect(window.actions.calls.isEmpty, "it has it already")
        model.set(rim, colour: "#2358C9")
        #expect(window.actions.calls == [.setBody("rim", BodyChoice(colour: "#2358C9"))])

        // The control and the part on screen follow at once.
        window.state.printer?.bodies["rim"] = BodyChoice(colour: "#2358C9")
        await window.settle()
        #expect(model.pieces.last?.colourName == "Blue")
        #expect(model.bodyColours == ["#F7F3E8", "#1A1A1A", "#2358C9"])
        #expect(try #require(window.surface).bodyColours == model.bodyColours)

        // A filament keeps the colour, and the design's own colour is no choice.
        model.set(model.pieces[2], filament: "Bambu PETG HF @BBL P2S 0.4 nozzle")
        #expect(window.actions.calls.last == .setBody("rim", BodyChoice(colour: "#2358C9", filament: "Bambu PETG HF @BBL P2S 0.4 nozzle")))
        model.set(model.pieces[2], colour: "#FFA500")
        #expect(window.actions.calls.last == .setBody("rim", BodyChoice()))
    }

    @Test func nothingIsChosenWhileTheAgentWorksOrInAnEarlierIteration() async throws {
        let state = DesignFixtures.nameTag()
        let window = await window(state)
        let rim = try #require(window.model.pieces.last)
        state.isTurnRunning = true
        window.model.set(rim, colour: "#2358C9")
        state.isTurnRunning = false
        state.previewing = state.iterations[0].id
        await window.settle()
        window.model.set(rim, colour: "#2358C9")
        #expect(window.actions.calls.isEmpty)
        #expect(window.model.pieces.map(\.colourName) == ["White", "Black", "Orange"], "they are still named")
        #expect(!said(window).contains { $0.hasPrefix("Other color for") })
        #expect(window.model.bodyColours == nil, "the mesh has the colours it was made with")
    }

    // MARK: what the colours cost

    @Test func anEstimateIsCalledOneUntilThereIsASlice() async {
        let window = await window(DesignFixtures.postNotSliced())
        var said = said(window)
        #expect(said.contains("Color changes: About 175") && said.contains("Purged: About 79 g") && said.contains("Added time: About 4.5 h"))
        #expect(said.contains { $0.hasPrefix("An estimate") })
        let sliced = DesignFixtures.post()
        (window.state.sliceSummary, window.state.sliceIsCurrent) = (sliced.sliceSummary, true)
        await window.settle()
        said = self.said(window)
        #expect(said.contains("Color changes: 174") && said.contains("Purged: 76.5 g") && said.contains("Added time: 4 h 25 min"))
        #expect(!said.contains { $0.hasPrefix("An estimate") })
        #expect(said.contains("76 g of the 83 g is purged at color changes."))
    }

    @Test func thePurgeIsSaidOnlyWhenItIsMostOfTheFilament() {
        #expect(DesignFixtures.nameTagSlice.purgeSentence == "3.9 g of the 7.4 g is purged at color changes.")
        var slice = DesignFixtures.nameTagSlice
        slice.wastedGrams = 3.6
        #expect(slice.purgeSentence == nil)
        (slice.grams, slice.wastedGrams) = (86.97, 67.96)
        #expect(slice.purgeSentence == "68 g of the 87 g is purged at color changes.")
        #expect(DesignFixtures.slice(minutes: 49, grams: 36.2).purgeSentence == nil)
    }

    @Test func aCheaperLayoutIsOfferedAndLeftToTheUserToSend() async throws {
        let window = await window(DesignFixtures.postNotSliced())
        #expect(Controls.press("Ask for a Cheaper Color Layout", in: window.window))
        await window.settle()
        #expect(window.actions.calls.isEmpty, "it is only offered")
        #expect(window.model.layout.segment == .conversation)
        #expect(window.model.draft == """
            Lay the colors out so that this takes fewer color changes, and keep it looking as much like this as you can.
            The estimate is 175 changes: 4 h 29 min more to print and 79 g of filament purged.
            - “stripe” takes about 149 of them, in 150 layers.
            - “eyes” takes about 25 of them, in 25 layers.
            """)
    }

    @Test func piecesThatOnlyCostTogetherAreNamedTogether() async {
        let state = DesignFixtures.postNotSliced()
        state.colourCost?.shared = .init(labels: ["stripe", "eyes"], changes: 160)
        let window = await window(state)
        #expect(window.model.sharedCost == "Stripe and Eyes share a color and layers. Together they take about 160 of the changes.")
        #expect(WindowModel.cheaperColorsRequest(state.colourCost!).hasSuffix("- “stripe” and “eyes” share layers and take about 160 together."))
    }

    @Test func tooManyColoursIsSaidLikeAnyOtherCheck() async {
        let state = DesignFixtures.nameTag()
        state.printer?.amsSlots = 0
        state.checks = [Check(name: "colours", status: .fail, detail: "3 bodies in 3 filament(s), and the printer has no AMS to change between colours")]
        let window = await window(state)
        await window.scrollInspectorToEnd()
        #expect(said(window).contains("Colors: failed. 3 bodies in 3 filament(s), and the printer has no AMS to change between colors"))
    }

    // MARK: a face of one piece

    @Test func aSelectedFaceSaysWhichPieceItIsOn() async throws {
        let window = await window(DesignFixtures.nameTagWithSelection())
        let said = said(window)
        #expect(said.contains { $0.hasPrefix("Selected: Flat face facing up, on Rim") })
        #expect(window.model.name(of: window.state.selection!) == "Rim · Flat face facing up")
        #expect(window.model.piece(of: window.state.selection!)?.colourName == "Orange")
        #expect(said.contains { $0.contains("Rim, orange") })
        let names = (try #require(window.surface).accessibilityChildren() ?? []).compactMap { ($0 as? NSAccessibilityElement)?.accessibilityLabel() }
        #expect(names.first?.hasSuffix(", on Tag") == true && names[69] == "Flat face facing up, on Rim")
    }
}

/// An imported project printed with its designer's settings: its filaments are listed under Colors,
/// where each can take another colour or filament, and a swatch colours a project in one filament.
@MainActor @Suite(.serialized) struct DesignersFilamentsTests {
    private static let red = ProjectSlot(slot: 1, filament: "Bambu PLA Basic @BBL X1C", designColour: "#FF0000")
    private static let blue = ProjectSlot(slot: 2, filament: "Bambu PLA Matte @BBL X1C", designColour: "#0000FF")

    private func window(_ slots: [ProjectSlot], choice: ProjectSettings = .designers) async -> TestWindow {
        let state = DesignFixtures.importedMesh()
        state.projectPrint = ProjectPrint(layerCommands: 0, choice: choice)
        state.projectSlots = choice == .designers ? slots : []
        let window = await TestWindow(state, layout: WindowLayout(segment: .design))
        let setup = SetupFixtures.setup()
        setup.bambu = BambuAccountModel(FakeBambuAccount())
        window.model.setup = setup
        await window.settle()
        return window
    }

    private func said(_ window: TestWindow) -> [String] { window.accessibleElements().map(\.name) }

    @Test func eachOfTheDesignersFilamentsHasARowWithItsColour() async {
        let window = await window([Self.red, Self.blue])
        let said = said(window)
        #expect(said.contains("Colors") && said.contains("Filament 1") && said.contains("Filament 2"))
        #expect(said.contains { $0.hasPrefix("Other color for Filament 2") })
        #expect(window.model.pieces.isEmpty)
        #expect(Self.blue.asPiece.colourName == "Blue" && Self.blue.designersFilament == "Bambu PLA Matte")
    }

    @Test func aProjectInOneFilamentHasTheSectionToo() async {
        let window = await window([Self.red])
        #expect(said(window).contains { $0.hasPrefix("Other color for Filament 1") })
    }

    @Test func aChosenColourOrFilamentGoesToTheSlot() async {
        let window = await window([Self.red, Self.blue])
        let model = window.model
        model.set(Self.blue, colour: "#0000FF")
        #expect(window.actions.calls.isEmpty, "it is that colour already")
        model.set(Self.blue, colour: "#2358C9")
        model.set(Self.blue, filament: "Bambu PETG HF")
        #expect(window.actions.calls == [.setProjectSlot(2, BodyChoice(colour: "#2358C9")), .setProjectSlot(2, BodyChoice(filament: "Bambu PETG HF"))])

        // The designer's colour again is no choice at all.
        var chosen = Self.blue
        chosen.choice = BodyChoice(colour: "#2358C9")
        model.set(chosen, colour: "#0000FF")
        #expect(window.actions.calls.last == .setProjectSlot(2, BodyChoice()))
    }

    @Test func aSwatchColoursAProjectInOneFilamentAndTheViewShowsIt() async {
        let window = await window([Self.red])
        let model = window.model
        #expect(model.colourTarget == .slot(Self.red))
        #expect(model.bodyColours == ["#FF0000"])
        model.give(FakeBambuAccount.filaments[2])
        #expect(window.actions.calls == [.setProjectSlot(1, BodyChoice(colour: "#2F5FD0"))])
        #expect(model.filamentNotes(model.loadedFilaments) == ["The part is red, which is not loaded in your printer. Load it before you print."])

        var chosen = Self.red
        chosen.choice = BodyChoice(colour: "#2F5FD0")
        window.state.projectSlots = [chosen]
        await window.settle()
        #expect(model.bodyColours == ["#2F5FD0"] && model.filamentNotes(model.loadedFilaments).isEmpty)
        // A spool of another material brings a filament of it, which the designer's PLA is not.
        model.setup.catalogue = SetupFixtures.catalogue
        model.give(FakeBambuAccount.filaments[3])
        guard case .setProjectSlot(1, let choice) = window.actions.calls.last else { return #expect(Bool(false), "the slot was not changed") }
        #expect(choice.colour == "#E8566E" && (choice.filament == nil || choice.filament!.contains("PETG")))
    }

    @Test func inSeveralFilamentsTheSwatchesPointToTheColorsSection() async {
        let window = await window([Self.red, Self.blue])
        #expect(window.model.colourTarget == nil && window.model.bodyColours == nil)
        #expect(window.model.noColourTargetReason == "This project has several filaments. Choose the color of each under Colors.")
        window.model.give(FakeBambuAccount.filaments[0])
        #expect(window.actions.calls.isEmpty)
        #expect(window.model.filamentNotes(window.model.loadedFilaments)
            == ["Filament 1 (red) and Filament 2 (blue) are in colors not loaded in your printer. Load them before you print."])
    }

    @Test func withThreeDPOsOwnSettingsNothingChanges() async {
        let window = await window([Self.red], choice: .apps)
        #expect(window.model.colourTarget == .whole(nil))
        #expect(!said(window).contains("Filament 1"))
    }
}
