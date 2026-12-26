import AppKit
@testable import AppUI
import Core
import TestSupport
import Testing

/// The choice of supports in the design's window and in Settings.
@MainActor @Suite(.serialized) struct SupportsTests {
    private static let turnOn = "Turn On Tree Supports"

    private func said(_ window: TestWindow) -> [String] { window.accessibleElements().map(\.name) }

    @Test func theOverhangChecksButtonTurnsThemOn() async throws {
        let window = await TestWindow(DesignFixtures.tray(), layout: WindowLayout(segment: .design))
        try await window.press(Self.turnOn)
        #expect(window.actions.calls == [.setSupports(.tree)])

        window.state.printer?.supports = .tree
        await window.settle()
        #expect(!said(window).contains(Self.turnOn), "they are on")
    }

    @Test func anOverhangIsSaidUnderTheControlWhileNothingHoldsItUp() async throws {
        let state = ReferenceImageTests.Scene.trayInTheToolkitsWords()
        let window = await TestWindow(state, layout: WindowLayout(segment: .design))
        func notice() -> String? { said(window).first { $0.contains("nothing to hold it up") } }
        #expect(notice() == "Warning: 2.44 square inches overhangs with nothing to hold it up.")
        #expect(window.model.unsupportedOverhang == "2.44 sq in", "as it is written")
        #expect(said(window).filter { $0 == Self.turnOn }.count == 2, "here, and beside the check")
        state.units = .metric
        await window.settle()
        #expect(notice()?.contains("1575 square millimeters overhangs") == true)

        state.printer?.supports = .normal
        await window.settle()
        #expect(notice() == nil && !said(window).contains(Self.turnOn))
        state.printer?.supports = .off
        await window.settle()
        #expect(notice() != nil)
        let warning = state.checks
        state.checks = warning.map { $0.name == "overhangs" ? Check(name: $0.name, status: .ok, detail: "0 mm2 of steep overhang") : $0 }
        await window.settle()
        #expect(notice() == nil && !said(window).contains(Self.turnOn))
        state.checks = warning
        state.previewing = state.iterations[0].id
        await window.settle()
        #expect(notice() == nil, "an earlier part is only looked at")
    }

    @Test func theControlFollowsTheDesign() async throws {
        let window = await TestWindow(DesignFixtures.tray(), layout: WindowLayout(segment: .design))
        func shown() -> [String] { window.accessibleElements().filter { $0.role == "AXPopUpButton" }.map(\.name) }
        #expect(shown() == ["Standard", "None"])
        window.state.printer?.supports = .normal
        await window.settle()
        #expect(shown() == ["Standard", "Normal"])
        #expect(window.actions.calls.isEmpty)
        window.state.printer = nil
        await window.settle()
        #expect(!said(window).contains("Supports"), "settings that cannot be read have nothing to choose")
    }

    @Test func aProjectPrintedAsDesignedHasNoChoice() async {
        let state = DesignFixtures.importedMesh()
        state.projectPrint = ProjectPrint(layerCommands: 0, choice: .designers)
        let window = await TestWindow(state, layout: WindowLayout(segment: .design))
        #expect(said(window).contains { $0.contains("As its designer set them") } && !said(window).contains(Self.turnOn))
        state.projectPrint = ProjectPrint(layerCommands: 0, choice: .apps)
        await window.settle()
        #expect(!said(window).contains { $0.contains("As its designer set them") } && said(window).contains(Self.turnOn))
    }
}
