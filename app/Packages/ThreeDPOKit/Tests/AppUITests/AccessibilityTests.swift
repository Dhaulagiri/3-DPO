import AppKit
@testable import AppUI
import Core
import TestSupport
import Testing
@testable import Viewport

@MainActor @Suite(.serialized) struct AccessibilityTests {
    static let controls: Set<String> = ["AXButton", "AXCheckBox", "AXPopUpButton", "AXSlider", "AXTextField", "AXTextArea",
                                        "AXIncrementor", "AXMenuButton", "AXRadioButton"]

    @Test(arguments: ReferenceImageTests.Scene.allCases)
    func everyControlHasAName(scene: ReferenceImageTests.Scene) async {
        let found = await scene.window(dark: false).accessibleElements()
        let controls = found.filter { Self.controls.contains($0.role) }
        // Fewer than this would mean that the tree was not built and nothing was checked.
        #expect(controls.count >= 7)
        #expect(controls.filter(\.name.isEmpty).map(\.role) == [])
    }

    /// A voice skips the diameter sign and says "in" as the word.
    @Test(arguments: [ReferenceImageTests.Scene.toolkitWords, .toolkitFace, .toolkitChecks, .selection, .facesListed, .design, .supportsCheck])
    func sizesAreWrittenToBeReadAloud(scene: ReferenceImageTests.Scene) async {
        let found = await scene.window(dark: false).accessibleElements().map(\.name)
        #expect(found.filter { $0.contains("⌀") || $0.contains(/\b(sq|cu) in\b/) || $0.contains(" × ") || $0.contains(/\d in\b/) } == [])
    }

    /// The mark beside a check, or beside an iteration, is all that shows how it went.
    @Test func howTheChecksWentIsReadAloud() async {
        let names = await ReferenceImageTests.Scene.toolkitChecks.window(dark: false).accessibleElements().map(\.name)
        for beginning in ["Valid solid: passed. ", "Size: failed. ", "Overhangs: passed with a warning. "] {
            #expect(names.contains { $0.hasPrefix(beginning) }, "\(beginning)")
        }
    }

    @Test func theWindowIsReadFromTheIterationsToThePartToTheInspector() async throws {
        let window = await TestWindow(DesignFixtures.trayWithSelection(), layout: WindowLayout(sidebarShown: true))
        let names = window.accessibleElements().map(\.name)
        let expected = ["Iterations", "3D view", "Selected: Flat face facing up", "Ask About This", "Clear Selection",
                        "Overall size: 3.94 by 2.36 by 0.98 inches", "Inspector", "You: A small-parts tray, 100 x 60 x 25 mm, with three compartments.",
                        "Show iteration 1, 47 min · 34.8 g · 37.6 ft, passed with a warning", "You: Round the inside corners of the compartments.",
                        "Show iteration 3, 49 min · 36.2 g · 39.1 ft, passed with a warning", "Message to Claude", "Attach", "Agent", "Plan first", "Send"]
        #expect(names.filter(expected.contains) == expected)
    }

    /// That the setting itself gets this far is for a person to see: a window cannot be given it.
    @Test func the3DViewHasStrongerLinesWithIncreaseContrast() async throws {
        let window = await TestWindow(DesignFixtures.tray())
        let surface = try #require(window.surface)
        let usual = surface.theme
        surface.isHighContrast = true
        #expect(surface.theme.palette.grid.w > usual.palette.grid.w && surface.theme.palette.hiddenEdge.w > usual.palette.hiddenEdge.w)
        surface.isHighContrast = false
        #expect(surface.theme == usual)
    }
}
