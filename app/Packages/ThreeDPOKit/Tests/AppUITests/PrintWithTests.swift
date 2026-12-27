import AppKit
@testable import AppUI
import Core
import TestSupport
import Testing
@testable import Viewport

/// Other saved designs on the same bed: what the Print section says of them, and what it can do.
@MainActor @Suite(.serialized) struct PrintWithTests {
    private func said(_ window: TestWindow) -> [String] { window.accessibleElements().map(\.name) }

    private static let lid = AddedDesign(
        id: UUID(uuidString: "00000000-0000-4000-8000-0000000000c1")!, name: "Lid", count: 2, size: [104, 64, 3],
        filaments: [ProjectFilament(slot: 1, name: "Bambu PLA Basic", colour: "#2358C9")])

    /// The tray with two blue lids beside it, sliced.
    static func trayWithLids() -> DesignState {
        let state = DesignFixtures.tray()
        var slice = DesignFixtures.slice(minutes: 96, grams: 61.2)
        slice.others = [PrintedOther(name: "Lid", copies: 2, id: lid.id)]
        state.added = [lid]
        state.addedMeshes = [lid.id: MeshFixtures.box(size: lid.size)]
        state.placement = CopyPlacement(fits: 1, offsets: [[0, 0]])
        state.addedPlacement = [CopyPlacement(fits: 2, offsets: [[108, 0], [108, 70]])]
        state.sliceSummary = slice
        state.activity = Activity(.idle, "Sliced", figures: slice)
        return state
    }

    /// The same with a lid too many, one that has changed since, and a design that could not be added.
    static func trayWithProblems() -> DesignState {
        let state = trayWithLids()
        state.added[0].count = 6
        state.added[0].source = SourceAttribution(title: "Snap lid", designer: "A. Maker", licence: "CC BY 4.0")
        (state.sliceIsCurrent, state.bedProblem) = (false, "Only 2 of the 6 copies of “Lid” fit on the bed with the rest.")
        state.addProblem = "“Clip” does not build as it is saved, so it cannot be printed. Open it and fix it first."
        state.changedOriginals = [lid.id]
        state.activity = Activity(.failed, "Only 2 of the 6 copies of “Lid” fit on the bed with the rest")
        return state
    }

    @Test func eachAddedDesignIsListedWithItsCountAndShownOnTheBed() async throws {
        let state = Self.trayWithLids()
        let window = await TestWindow(state, layout: WindowLayout(segment: .design))
        let words = said(window)
        #expect(words.contains("Lid, in blue") && words.contains("For everything on the bed"))
        #expect(words.contains("Everything on the bed is printed with this design’s printer, plate, print quality and supports. Each design keeps its own colors."))
        #expect(window.accessibleElements().contains { $0.role == "AXIncrementor" && $0.name == "How many of Lid" })
        #expect(window.surface?.others.map(\.offsets.count) == [2] && window.surface?.others.first?.colours == ["#2358C9"])
        #expect(window.surface?.accessibilityValue() as? String == "3.94 by 2.36 by 0.98 inches, 6 faces, with 2 of Lid beside it on the bed")
        #expect(state.activity.line.hasSuffix("· with 2 of Lid"))

        try await window.press("Remove Lid from This Print")
        #expect(window.actions.calls == [.removeFromPrint(Self.lid.id)])

        func field() -> NSTextField? { window.views(NSTextField.self).first { $0.isEditable && $0.stringValue == "2" } }
        #expect(field()?.isEnabled == true && window.model.isEnabled(.printWith))
        state.isTurnRunning = true
        await window.settle()
        #expect(field()?.isEnabled == false && !window.model.isEnabled(.printWith))
    }

    @Test func whatIsWrongIsSaidWhereTheDesignsAreListed() async throws {
        let state = Self.trayWithLids()
        (state.sliceIsCurrent, state.bedProblem) = (false, "“Lid” does not fit on the bed with the rest.")
        state.addProblem = "“Clip” does not build as it is saved, so it cannot be printed. Open it and fix it first."
        state.changedOriginals = [Self.lid.id]
        let window = await TestWindow(state, layout: WindowLayout(segment: .design))
        let words = said(window)
        #expect(words.contains("Warning: “Lid” does not fit on the bed with the rest. Nothing is sliced."))
        #expect(words.contains("Not added. “Clip” does not build as it is saved, so it cannot be printed. Open it and fix it first."))
        #expect(words.contains("“Lid” has changed since you added it. This print still has it as it was."))
        try await window.press("Update “Lid”")
        #expect(window.actions.calls == [.updateAdded(Self.lid.id)])

        state.adding = "Clip"
        await window.settle()
        #expect(!window.model.isEnabled(.printWith), "one at a time")
    }

    @Test func aDesignIsAddedFromTheMenuOnly() async {
        let window = await TestWindow(DesignFixtures.tray(), layout: WindowLayout(segment: .design))
        #expect(!said(window).contains(Command.printWith.title) && window.model.isEnabled(.printWith))
    }

    @Test func aSavedDesignDroppedOnThePartIsAddedToThePrint() async throws {
        let window = await TestWindow(DesignFixtures.tray())
        let lid = URL(filePath: "/Designs/Lid.3dpo"), notes = URL(filePath: "/Designs/notes.txt")
        #expect(window.model.drop([notes, lid]))
        #expect(window.actions.calls == [.printWith(lid)])
        #expect(window.model.layout.segment == .design, "where it is listed")
        #expect(!window.model.drop([notes]))
        window.state.isTurnRunning = true
        #expect(!window.model.drop([lid]))
    }

    @Test func whatIsOnTheBedIsSaidAloudWhenItChanges() async {
        let window = await TestWindow(DesignFixtures.tray())
        var said: [String] = []
        window.controller.announce = { said.append($0.text) }
        window.state.added = [Self.lid]
        await window.settle()
        window.state.addProblem = "“Clip” has no object yet, so there is nothing of it to print."
        await window.settle()
        window.state.added = []
        await window.settle()
        #expect(said == ["Printed with this design: 2 of Lid", "Not added. “Clip” has no object yet, so there is nothing of it to print.", "Nothing else is printed with this design"])
    }

    @Test func theCreditOfAnAddedDesignIsShownAndCountsWhenTheFileIsShared() async throws {
        let state = Self.trayWithLids()
        #expect(SharingWarning(for: state) == nil)
        state.added[0].source = SourceAttribution(title: "Snap lid", designer: "A. Maker", licence: "Standard Digital File License")
        state.addedTerms = [Self.lid.id: LicenceTerms(sharing: .forbidden, requiresCredit: true, allowsCommercialUse: false)]
        let window = await TestWindow(state, layout: WindowLayout(segment: .design))
        #expect(said(window).contains("Made from “Snap lid” by A. Maker. License: Standard Digital File License."))
        let warning = try #require(SharingWarning(for: state))
        #expect(warning.title == "The license of “Snap lid”, which “Lid” is made from, does not let you share this design with it")
        #expect(warning.message.hasPrefix("“Lid” is made from a model by A. Maker. License: Standard Digital File License."))
    }
}
