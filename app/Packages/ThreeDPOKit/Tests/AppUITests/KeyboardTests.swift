import AppKit
@testable import AppUI
import Core
import TestSupport
import Testing
@testable import Viewport

/// Getting about the window with the keyboard alone.
@MainActor @Suite(.serialized) struct KeyboardTests {
    /// Sends a key the way the window gets one from the user.
    private func press(_ characters: String, code: UInt16, _ modifiers: NSEvent.ModifierFlags = [], in window: TestWindow) throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        window.window.firstResponder?.keyDown(with: event)
    }

    @Test func tabLeavesThePromptAndTypesNothing() async throws {
        let window = await TestWindow(DesignFixtures.tray())
        let prompt = try #require(window.views(PromptNSTextView.self).first)
        for modifiers in [NSEvent.ModifierFlags.shift, []] {
            window.window.makeFirstResponder(prompt)
            try press(modifiers.isEmpty ? "\t" : "\u{19}", code: 48, modifiers, in: window)
            await window.settle()
            #expect(window.window.firstResponder !== prompt)
            #expect(window.model.draft.isEmpty)
        }
    }

    /// Buttons and pop-ups come into this only with the system's own setting for them, which a test
    /// cannot turn on for itself.
    @Test(arguments: InspectorSegment.allCases)
    func tabGoesRoundTheWholeWindow(segment: InspectorSegment) async throws {
        let window = await TestWindow(DesignFixtures.tray(), layout: WindowLayout(sidebarShown: true, segment: segment))
        let surface = try #require(window.surface)
        window.window.makeFirstResponder(surface)
        var visited: [String] = []
        repeat {
            // A field's editor is told, as it is by the key.
            if let editor = window.window.firstResponder as? NSTextView, editor.isFieldEditor {
                editor.insertTab(nil)
            } else {
                window.window.selectNextKeyView(nil)
            }
            await window.settle()
            visited.append(window.window.firstResponder.map { String(describing: Swift.type(of: $0)) } ?? "nothing")
        } while window.window.firstResponder !== surface && visited.count < 40
        #expect(window.window.firstResponder === surface, "the way round comes back to where it began")
        #expect(visited.first == "SwiftUIOutlineListView", "the iterations")
        switch segment {
        case .conversation: #expect(visited.contains("PromptNSTextView"))
        case .design:
            // One stop for each field, and one for a parameter that is a pair or a word.
            #expect(visited.count { $0.hasSuffix("FieldEditor") } >= window.state.parameters.count { $0.value.flag == nil })
        }
    }

    @Test func the3DViewShowsThatItHasTheKeyboardWithinWhatCanBeSeen() async throws {
        let window = await TestWindow(DesignFixtures.tray(), layout: WindowLayout(sidebarShown: true))
        let surface = try #require(window.surface)
        window.window.makeFirstResponder(surface)
        #expect(surface.focusRing == nil, "nothing shows for a click")
        surface.showFocusRing()
        let ring = try #require(surface.focusRing)
        let free = window.controller.panes.partItem.viewController.view.safeAreaRect
        #expect(ring.frame.minX > free.minX && ring.frame.maxX < free.maxX)
        #expect(ring.frame.maxY < surface.bounds.height - surface.obscured.top)
        window.window.makeFirstResponder(nil)
        #expect(surface.focusRing == nil)
    }

    /// A point on an imported model, and a face that has gone from the part, have no face to colour.
    @Test(arguments: ["point", "plane"])
    func escapeClearsASelectionThatHasNoFace(type: String) async throws {
        let window = await TestWindow(DesignFixtures.importedMesh())
        window.window.makeFirstResponder(try #require(window.surface))
        let reference = FaceReference(label: "Selected", description: "", signature: FaceSignature(type: type, vector: [0, 0, 10]))
        window.state.selection = Selection(reference: reference, face: nil)
        await window.settle()
        try press("\u{1b}", code: 53, in: window)
        #expect(window.actions.calls == [.selectFace(nil)])
    }

    @Test func the3DViewSaysWhatItShows() async throws {
        let window = await TestWindow(DesignFixtures.tray())
        let surface = try #require(window.surface)
        #expect(surface.accessibilityLabel() == "3D view")
        #expect(surface.accessibilityValue() as? String == "3.94 by 2.36 by 0.98 inches, 6 faces")
        window.state.units = .metric
        window.state.previewing = window.state.iterations[0].id
        await window.settle()
        #expect(surface.accessibilityValue() as? String == "100 by 60 by 25 millimeters, 6 faces, an earlier iteration")
        window.state.mesh = nil
        await window.settle()
        #expect(surface.accessibilityValue() as? String == "No part yet")
    }
}
