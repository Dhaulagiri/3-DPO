import AppKit
@testable import AppUI
import Core
import TestSupport
import Testing
@testable import Viewport

/// How many of the design are printed: the control, and Copy and Paste in the 3D view.
@MainActor @Suite(.serialized) struct CopiesTests {
    private static let copy = NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    private static let paste = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")

    private func said(_ window: TestWindow) -> [String] { window.accessibleElements().map(\.name) }

    /// A window whose Copy does not touch the pasteboard of whoever is using the Mac.
    private func window(_ state: DesignState = DesignFixtures.tray(), pasteboard: NSPasteboard) async -> TestWindow {
        let window = await TestWindow(state, layout: WindowLayout(segment: .design))
        window.model.pasteboard = pasteboard
        // The view is given what the menu asks when it is next brought up to date.
        window.surface?.clipboard = window.model.clipboard
        return window
    }

    @Test func copyAndPasteInThe3DViewAddACopyEachTime() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("some text", forType: .string)
        let window = await window(pasteboard: pasteboard), surface = try #require(window.surface)
        #expect(window.window.makeFirstResponder(surface))
        #expect(surface.validateMenuItem(Self.copy) && !surface.validateMenuItem(Self.paste), "nothing has been copied")
        surface.paste(nil)
        #expect(window.actions.calls.isEmpty)

        // As the Edit menu sends them, to whatever has the keyboard.
        #expect(window.window.firstResponder?.tryToPerform(#selector(NSText.copy(_:)), with: nil) == true)
        #expect(pasteboard.string(forType: .string) == nil, "what was there before is gone, as after any copy")
        #expect(surface.validateMenuItem(Self.paste))
        for _ in 1...2 { #expect(window.window.firstResponder?.tryToPerform(#selector(NSText.paste(_:)), with: nil) == true) }
        #expect(window.actions.calls == [.pasteCopy, .pasteCopy])
    }

    @Test func pasteIsOffWhenItWouldDoNothing() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let window = await window(pasteboard: pasteboard), surface = try #require(window.surface), state = window.state
        surface.copy(nil)
        #expect(surface.validateMenuItem(Self.paste))

        let other = await self.window(DesignFixtures.nameTag(), pasteboard: pasteboard)
        #expect(try !#require(other.surface).validateMenuItem(Self.paste), "a different design is not pasted into this one")
        #expect(surface.validateMenuItem(Self.paste))

        state.isTurnRunning = true
        #expect(!surface.validateMenuItem(Self.paste))
        state.isTurnRunning = false
        state.previewing = state.iterations[0].id
        #expect(!surface.validateMenuItem(Self.paste) && !surface.validateMenuItem(Self.copy))
        state.previewing = nil
        (state.copies, state.placement) = (2, CopyPlacement(fits: 2, offsets: [[0, 0], [0, 66]]))
        #expect(!surface.validateMenuItem(Self.paste), "the bed is full")
        surface.paste(nil)
        #expect(window.actions.calls.isEmpty)

        let empty = await self.window(DesignFixtures.empty(), pasteboard: pasteboard)
        #expect(try !#require(empty.surface).validateMenuItem(Self.copy))
    }

    @Test func aTextFieldKeepsItsOwnCopyAndPaste() async throws {
        let window = await TestWindow(DesignFixtures.tray())
        let prompt = try #require(window.views(NSTextView.self).first { $0.isEditable })
        window.window.makeFirstResponder(prompt)
        #expect(window.window.firstResponder === prompt && prompt.responds(to: #selector(NSText.paste(_:))))
        #expect(!sequence(first: prompt as NSResponder, next: \.nextResponder).contains { $0 is ViewportSurface }, "nor is the 3D view asked when the field has nothing to paste")
    }

    @Test func theCountIsTypedAndTakenBackToWhatItWas() async throws {
        let window = await window(pasteboard: .withUniqueName())
        func field() -> NSTextField? { window.views(NSTextField.self).first { $0.isEditable && $0.stringValue == "1" } }
        func type(_ text: String) async throws {
            try #require(window.window.makeFirstResponder(try #require(field())))
            await window.settle()
            let editor = try #require(window.window.firstResponder as? NSTextView)
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: editor.selectedRange())
            window.window.makeFirstResponder(nil)
            await window.settle()
        }
        try await type("4")
        try await type("many")
        try await type("5000")
        #expect(window.actions.calls == [.setCopies(4), .setCopies(CopyPlacement.most)])
        #expect(field() != nil, "the design has not followed")
    }

    @Test func theControlIsInTheWindowForVoiceOverAndLockedDuringATurn() async throws {
        let state = Self.fourTrays()
        let window = await TestWindow(state, layout: WindowLayout(segment: .design))
        #expect(said(window).contains("Copies") && said(window).contains("For all 4 copies"))
        #expect(window.surface?.accessibilityValue() as? String == "3.94 by 2.36 by 0.98 inches, 6 faces, 4 copies on the bed")
        #expect(window.surface?.copies.count == 3)
        #expect(window.accessibleElements().contains { $0.role == "AXIncrementor" && $0.name == "Copies" })
        func field() -> NSTextField? { window.views(NSTextField.self).first { $0.stringValue == "4" } }
        #expect(field()?.isEnabled == true)
        state.isTurnRunning = true
        await window.settle()
        #expect(field()?.isEnabled == false)
    }

    @Test func howManyFitIsSaidWithAButtonToPrintThose() async throws {
        let window = await TestWindow(Self.tooManyTrays(), layout: WindowLayout(segment: .design))
        #expect(said(window).contains("Warning: Only 6 of 9 copies fit on the bed, so nothing is sliced."))
        try await window.press("Print 6 Copies")
        #expect(window.actions.calls == [.setCopies(6)])
    }

    @Test func aProjectSaysWhoseSettingsItsCopiesAreSlicedWith() async throws {
        let state = DesignFixtures.importedMesh()
        state.projectPrint = ProjectPrint(layerCommands: 0, choice: .apps)
        let window = await TestWindow(state, layout: WindowLayout(segment: .design))
        func note() -> Bool { said(window).contains { $0.hasPrefix("More than one copy is sliced with 3-DPO’s own settings") } }
        #expect(!note())
        state.copies = 2
        await window.settle()
        #expect(note())
    }

    @Test func aNewCountIsSaidAloud() async {
        let window = await TestWindow(DesignFixtures.tray())
        var said: [String] = []
        window.controller.announce = { said.append($0.text) }
        window.state.copies = 2
        await window.settle()
        window.state.copies = 1
        await window.settle()
        #expect(said == ["2 copies", "1 copy"])
    }

    /// Four trays on the bed, sliced.
    static func fourTrays() -> DesignState {
        let state = DesignFixtures.tray()
        var slice = DesignFixtures.slice(minutes: 188, grams: 144.8)
        slice.copies = 4
        (state.copies, state.sliceSummary) = (4, slice)
        state.placement = CopyPlacement(fits: 6, offsets: [[0, 0], [-106, 0], [0, 66], [-106, 66]])
        state.activity = Activity(.idle, "Sliced", figures: slice)
        return state
    }

    /// More trays than there is room for.
    static func tooManyTrays() -> DesignState {
        let state = DesignFixtures.tray()
        (state.copies, state.sliceIsCurrent) = (9, false)
        state.placement = CopyPlacement(fits: 6, offsets: [0, 66, 132].flatMap { [[0, $0], [-106, $0]] })
        state.activity = Activity(.failed, "Only 6 of 9 copies fit on the bed")
        return state
    }
}
