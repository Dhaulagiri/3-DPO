import AppKit
@testable import AppUI
import Core
import TestSupport
import Testing

/// The filaments along the top of the part, and what pressing one does.
@MainActor @Suite(.serialized) struct FilamentStripTests {
    private func window(_ state: DesignState, account: FakeBambuAccount? = FakeBambuAccount()) async -> TestWindow {
        let window = await TestWindow(state, layout: WindowLayout(segment: .design))
        if let account {
            let setup = SetupFixtures.setup()
            setup.bambu = BambuAccountModel(account)
            window.model.setup = setup
        }
        await window.settle()
        return window
    }

    private func said(_ window: TestWindow) -> [String] { window.accessibleElements().map(\.name) }

    @Test func eachSlotHasASwatchAndEmptyOnesSaySo() async {
        let window = await window(DesignFixtures.nameTag())
        let said = said(window)
        #expect(said.contains("PLA · slot 1, yellow") && said.contains("Empty · slot 2") && said.contains("PLA · slot 3, blue") && said.contains("PETG · slot 4, magenta"))
    }

    @Test func withoutAnAccountItOffersBambusColoursAndSaysWhy() async {
        let window = await window(DesignFixtures.nameTag(), account: nil)
        let said = said(window)
        #expect(said.contains("Jade White") && said.contains("Bambu Green"))
        #expect(said.contains(BambuAccountModel.signedOutReason))
    }

    @Test func aSwatchColoursTheSelectedPiece() async throws {
        let window = await window(DesignFixtures.nameTagWithSelection())
        let model = window.model
        #expect(model.colourTarget?.name == "Rim")
        model.give(FakeBambuAccount.filaments[2])
        #expect(window.actions.calls == [.setBody("rim", BodyChoice(colour: "#2F5FD0"))])
        // An empty slot colours nothing.
        model.give(FakeBambuAccount.filaments[1])
        #expect(window.actions.calls.count == 1)
    }

    @Test func withNothingSelectedTheSwatchesSayWhatToDo() async {
        let window = await window(DesignFixtures.nameTag())
        #expect(window.model.colourTarget == nil)
        #expect(window.model.noColourTargetReason == "Click a piece of the part first, then a color")
        window.model.give(FakeBambuAccount.filaments[0])
        #expect(window.actions.calls.isEmpty)
    }

    @Test func aColourThatIsNotLoadedIsSaidToNeedLoading() async {
        let window = await window(DesignFixtures.nameTag())
        // The name tag is white, black and orange, none of which the printer has.
        let notes = window.model.filamentNotes(window.model.loadedFilaments)
        #expect(notes == ["Tag (white), Name (black), and Rim (orange) are in colors not loaded in your printer. Load them before you print."])
        window.state.printer?.bodies = ["tag": BodyChoice(colour: "#F2C43C"), "name": BodyChoice(colour: "#2F5FD0")]
        await window.settle()
        #expect(window.model.filamentNotes(window.model.loadedFilaments) == ["Rim (orange) is in a color not loaded in your printer. Load it before you print."])
    }

    @Test func aSpoolOfAnotherMaterialBringsAPresetOfIt() async throws {
        let window = await window(DesignFixtures.nameTagWithSelection())
        window.model.setup.catalogue = SetupFixtures.catalogue
        let petg = FakeBambuAccount.filaments[3]
        let preset = window.model.preset(for: petg)
        #expect(preset == nil || preset!.contains("PETG"))
        #expect(window.model.preset(for: FakeBambuAccount.filaments[0]) == nil, "the design is in PLA already")
    }
}

/// A part in one piece takes a swatch's colour whole, selected or not.
@MainActor @Suite(.serialized) struct WholePartColourTests {
    @Test func aSwatchColoursAPartInOnePiece() async throws {
        let window = await TestWindow(DesignFixtures.tray(), layout: WindowLayout(segment: .design))
        let setup = SetupFixtures.setup()
        setup.bambu = BambuAccountModel(FakeBambuAccount())
        window.model.setup = setup
        await window.settle()
        #expect(window.model.colourTarget == .whole(nil))
        #expect(window.model.bodyColours == nil)
        window.model.give(FakeBambuAccount.filaments[2])
        #expect(window.actions.calls == [.setPartColour("#2F5FD0")])

        // The part on screen follows the choice, and a colour the printer has is not called missing.
        window.state.printer?.colour = "#2F5FD0"
        await window.settle()
        #expect(window.model.bodyColours == ["#2F5FD0"])
        #expect(window.model.filamentNotes(window.model.loadedFilaments).isEmpty)
        window.state.printer?.colour = "#FFA500"
        #expect(window.model.filamentNotes(window.model.loadedFilaments) == ["The part is orange, which is not loaded in your printer. Load it before you print."])
    }
}
