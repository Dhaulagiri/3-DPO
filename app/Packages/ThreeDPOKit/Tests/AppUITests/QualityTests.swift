import AppKit
@testable import AppUI
import Core
import TestSupport
import Testing

/// The choice of print quality in the design's window.
@MainActor @Suite(.serialized) struct QualityTests {
    private func said(_ window: TestWindow) -> [String] { window.accessibleElements().map(\.name) }
    /// What each pop-up is set to. The print quality is the first.
    private func shown(_ window: TestWindow) -> [String] { window.accessibleElements().filter { $0.role == "AXPopUpButton" }.map(\.name) }

    @Test func aQualityIsChosenAndSaysWhatItComesTo() async throws {
        let state = Self.strongTray()
        let window = await TestWindow(state, layout: WindowLayout(segment: .design))
        #expect(window.model.offeredQualities == PrintQuality.allCases && shown(window).first == "Strong")
        #expect(said(window).contains("0.20 millimeter layers, 5 walls, 30% infill"))
        window.model.setQuality(.fine)
        window.model.setQuality(.strong)
        #expect(window.actions.calls == [.setQuality(.fine)], "the one it has is no change")

        state.isTurnRunning = true
        window.model.setQuality(.draft)
        #expect(window.actions.calls.count == 1)
    }

    @Test func aQualityThePrinterDoesNotHaveIsNotOfferedAndTheReasonIsSaid() async throws {
        let state = Self.strongTray()
        state.qualities[0] = Self.noDraft
        let window = await TestWindow(state, layout: WindowLayout(segment: .design))
        #expect(window.model.offeredQualities == [.standard, .fine, .strong])
        #expect(said(window).contains(Self.noDraft.problem))

        // It was chosen before the design was given this printer.
        state.printer?.quality = .draft
        await window.settle()
        #expect(window.model.offeredQualities.contains(.draft) && shown(window).first == "Draft")
        #expect(said(window).contains("Warning: \(Self.noDraft.problem) Choose another."))
        #expect(!said(window).contains { $0.contains("layers, 2 walls") })
    }

    @Test func aProjectPrintedAsDesignedHasNoChoiceAndSaysWhy() async {
        let state = DesignFixtures.importedMesh()
        state.projectPrint = ProjectPrint(layerCommands: 0, choice: .designers)
        let window = await TestWindow(state, layout: WindowLayout(segment: .design))
        func why() -> Bool { said(window).contains { $0.hasPrefix("This project is sliced with its designer’s settings.") } }
        #expect(why() && !shown(window).contains("Standard"))
        state.projectPrint = ProjectPrint(layerCommands: 0, choice: .apps)
        await window.settle()
        #expect(!why() && shown(window).contains("Standard"))
    }

    static let noDraft = QualityOffer(.draft, problem: "Draft is not available for the Bambu Lab P2S 0.6 nozzle: Bambu Studio has no preset with thicker layers for it.")

    /// The tray printed Strong.
    static func strongTray() -> DesignState {
        let state = DesignFixtures.tray()
        var slice = DesignFixtures.slice(minutes: 71, grams: 52.4)
        slice.quality = .strong
        state.printer?.quality = .strong
        (state.qualities, state.sliceSummary) = (DesignFixtures.qualities, slice)
        state.activity = Activity(.idle, "Sliced", figures: slice)
        return state
    }

    /// A tray that was Draft before it was given a printer without it.
    static func trayWithoutDraft() -> DesignState {
        let state = DesignFixtures.tray()
        state.printer?.nozzle = "0.6"
        state.printer?.quality = .draft
        (state.qualities, state.sliceIsCurrent) = ([noDraft] + DesignFixtures.qualities.dropFirst(), false)
        state.activity = Activity(.failed, "Slicing failed: \(noDraft.problem.prefix(80))")
        return state
    }
}
