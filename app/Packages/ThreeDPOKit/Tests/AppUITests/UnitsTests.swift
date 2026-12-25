import AppKit
@testable import AppUI
import Core
import TestSupport
import Testing
@testable import Viewport

/// Sizes shown and typed in inches or millimetres, over a design that is always in millimetres.
@MainActor @Suite(.serialized) struct UnitsTests {
    private static let length = DesignFixtures.trayParameters[0], wall = DesignFixtures.trayParameters[3]
    private static let dividers = DesignFixtures.trayParameters[4], angle = DesignFixtures.trayParameters[5]

    private func scale(_ parameter: Parameter, _ units: DisplayUnits = .imperial) -> ParameterScale {
        ParameterScale(parameter: parameter, units: units)
    }

    // MARK: the arithmetic of a control

    @Test func aLengthIsShownAndTakenInTheUnitsRead() {
        #expect(scale(Self.length).unitLabel == "in" && scale(Self.length, .metric).unitLabel == "mm")
        #expect(scale(Self.length).number(100) == "3.937" && scale(Self.length, .metric).number(100) == "100")
        #expect(scale(Self.length).typed("4", over: 100) == 101.6)
        #expect(scale(Self.length, .metric).typed("4", over: 100) == 4)
        #expect(scale(Self.wall).typed("0.0625", over: 2) == 1.5875)
        #expect(scale(Self.wall).number(1.5875) == "0.0625")
    }

    @Test func otherParametersAreTheSameInBothSystems() {
        let unknown = Parameter(name: "RATIO", value: .number(1.5))
        for units in DisplayUnits.allCases {
            #expect(scale(Self.dividers, units).typed("4", over: 2) == 4)
            #expect(scale(Self.dividers, units).unitLabel == "" && scale(Self.angle, units).unitLabel == "°")
            #expect(scale(Self.angle, units).typed("12.5", over: 0) == 12.5)
            #expect(scale(Self.angle, units).stepped(0, up: true) == 1)
            #expect(scale(unknown, units).number(1.5) == "1.5" && scale(unknown, units).typed("2", over: 1.5) == 2)
            #expect(scale(Self.dividers, units).text(.flag(true)) == "On" && scale(Self.dividers, units).text(.text("M3")) == "“M3”")
        }
    }

    /// What is shown is rounded, so only another number than the one shown may count.
    @Test func whatIsReadBackUnchangedIsNoChange() {
        for units in DisplayUnits.allCases {
            for stored in [100, 60, 25, 2, 1.6, 1.23456, 33.333333, 1234.5678] {
                let scale = scale(Self.length, units)
                #expect(scale.typed(scale.number(stored), over: stored) == nil, "\(stored) \(units)")
                #expect(scale.slid(to: scale.shown(stored), from: stored, in: 1...2000) == nil)
            }
        }
        #expect(scale(Self.length).typed("3.9370", over: 100) == nil)
        #expect(scale(Self.length).typed("3.937 in", over: 100) == nil && scale(Self.length).typed("100 mm", over: 100) == nil)
        for nonsense in ["", "abc", "1/0", "4 cm"] { #expect(scale(Self.length).typed(nonsense, over: 100) == nil, "\(nonsense)") }
        // Only a length has fractions and units.
        for parameter in [Self.angle, Self.dividers] {
            for text in ["1/2", "4 in", "25 mm", "4\""] { #expect(scale(parameter).typed(text, over: 1) == nil, "\(text)") }
        }
    }

    @Test func aFractionOrAnotherUnitIsTakenAsTheLengthItIs() {
        let length = scale(Self.length), metric = scale(Self.length, .metric)
        #expect(length.typed("1 1/2", over: 100) == 38.1 && length.typed("3/16", over: 100) == 4.7625)
        #expect(length.typed("25 mm", over: 100) == 25 && length.typed("4\"", over: 100) == 101.6)
        #expect(metric.typed("4 in", over: 100) == 101.6 && metric.typed("25mm", over: 100) == 25)
    }

    @Test func stepsLandOnRoundFigures() {
        #expect(scale(Self.length).stepped(100, up: true) == 100.33) // 3.95 in
        #expect(scale(Self.length).stepped(100.33, up: true) == 101.6) // 4 in
        #expect(scale(Self.length).stepped(101.6, up: false) == 100.33)
        #expect(scale(Self.wall).stepped(2, up: true) == 2.032) // 0.08 in
        #expect(scale(Self.wall).stepped(2.032, up: false) == 1.905) // 0.075 in
        #expect(scale(Self.wall, .metric).stepped(2, up: true) == 2.1)
        #expect(scale(Self.length, .metric).stepped(100.33, up: true) == 101)
        // Every step up from the bottom is another round figure, and all the way down again.
        var value = 25.4
        for step in 1...100 {
            value = scale(Self.length).stepped(value, up: true)
            #expect(scale(Self.length).number(value) == DisplayUnits.imperial.editableNumber(millimetres: (1 + Double(step) * 0.05) * 25.4))
        }
        for _ in 1...100 { value = scale(Self.length).stepped(value, up: false) }
        #expect(value == 25.4)
    }

    @Test func theSliderStopsAtRoundFiguresInsideItsRange() {
        let length = scale(Self.length), wall = scale(Self.wall)
        #expect(length.slid(to: 4.012, from: 100, in: 40...250) == 101.6)
        #expect(length.slid(to: 40 / 25.4, from: 100, in: 40...250) == 40.64) // 1.6 in
        #expect(length.slid(to: 250 / 25.4, from: 100, in: 40...250) == 248.92) // 9.8 in
        #expect(wall.slid(to: 1.2 / 25.4, from: 2, in: 1.2...4) == 1.27) // 0.05 in
        #expect(scale(Self.length, .metric).slid(to: 87.43, from: 100, in: 40...250) == 87)
        #expect(scale(Self.dividers).slid(to: 3.4, from: 2, in: 0...8) == 3)
        // A range narrower than a step still has a slider.
        #expect(wall.slid(to: 0.042, from: 1.05, in: 1.05...1.1) == 1.0668)
    }

    @Test func aTupleAndAFailedValueReadInTheUnitsShown() {
        let base = Parameter(name: "BASE", value: .tuple([50.8, 25.4]), unit: "mm")
        #expect(scale(base).text(base.value) == "2 × 1 in" && scale(base, .metric).text(base.value) == "50.8 × 25.4 mm")
        #expect(scale(Self.wall).text(.number(1.5875)) == "0.0625 in")
        #expect(scale(Self.dividers).text(.number(40)) == "40")
    }

    // MARK: the controls in the window

    private func fields(_ window: TestWindow) -> [NSTextField] {
        window.views(NSTextField.self, in: window.controller.panes.inspectorItem.viewController.view).filter(\.isEditable)
    }

    /// Types into a field as a person would: focus, replace what is there, Return.
    private func type(_ text: String?, into index: Int, of window: TestWindow) async throws {
        let field = try #require(fields(window).dropFirst(index).first)
        #expect(window.window.makeFirstResponder(field))
        await window.settle()
        let editor = try #require(field.currentEditor() as? NSTextView)
        if let text {
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: editor.selectedRange())
            editor.insertNewline(nil)
        }
        window.window.makeFirstResponder(nil)
        await window.settle()
    }

    @Test func typingASizeSendsMillimetres() async throws {
        let window = await TestWindow(DesignFixtures.tray(), layout: WindowLayout(segment: .design))
        #expect(fields(window).prefix(4).map(\.stringValue) == ["3.937", "2.362", "0.984", "0.079"])
        try await type(nil, into: 0, of: window)
        try await type("3.937", into: 0, of: window)
        #expect(window.actions.calls.isEmpty)
        try await type("4", into: 0, of: window)
        #expect(window.actions.calls.first == .setParameter("LENGTH", .number(101.6)))

        window.state.units = .metric
        await window.settle()
        #expect(fields(window).prefix(4).map(\.stringValue) == ["100", "60", "25", "2"])
        let before = window.actions.calls.count
        try await type("90", into: 0, of: window)
        #expect(window.actions.calls.dropFirst(before).first == .setParameter("LENGTH", .number(90)))
    }

    @Test func aFieldTakesAFractionOrAnotherUnitAndGoesOnInItsOwn() async throws {
        let window = await TestWindow(DesignFixtures.tray(), layout: WindowLayout(segment: .design))
        // Nothing answers the request here, so this is what the field itself makes of it.
        for (text, millimetres, shown) in [("1 1/2", 38.1, "1.5"), ("4\"", 101.6, "4"), ("90 mm", 90, "3.543")] {
            let before = window.actions.calls.count
            try await type(text, into: 0, of: window)
            #expect(window.actions.calls.dropFirst(before).first == .setParameter("LENGTH", .number(millimetres)))
            #expect(fields(window)[0].stringValue == shown)
        }
    }

    @Test func whatIsNotANumberGoesBackToWhatWasThere() async throws {
        let window = await TestWindow(DesignFixtures.tray(), layout: WindowLayout(segment: .design))
        try await type("four", into: 0, of: window)
        #expect(window.actions.calls.isEmpty)
        #expect(fields(window)[0].stringValue == "3.937")
    }

    // MARK: the rest of the window

    @Test func theGridFollowsTheUnitsAndTheCameraStays() async throws {
        let window = await TestWindow(DesignFixtures.tray())
        let surface = try #require(window.surface)
        #expect(surface.gridSpacing == 25.4)
        let camera = surface.camera, inches = try window.picture()
        window.state.units = .metric
        await window.settle()
        #expect(surface.gridSpacing == 10)
        #expect(surface.camera == camera)
        #expect(try window.picture().pixelsDiffering(from: inches, by: 5) > 1000)
    }

    // MARK: the toolkit's words

    @Test(arguments: [InspectorSegment.conversation, .design])
    func theToolkitsWordsAreShownInInchesAndKeptInMillimetres(segment: InspectorSegment) async throws {
        let state = ReferenceImageTests.Scene.trayInTheToolkitsWords()
        let (selection, checks, transcript) = (state.selection, state.checks, state.transcript)
        let window = await TestWindow(state, layout: WindowLayout(segment: segment))
        /// As VoiceOver has it. The pictures have it as it is written.
        func said() -> [String] { window.accessibleElements().map(\.name) }

        let imperial = said()
        #expect(imperial.contains { $0.contains("Cylindrical face, diameter 0.165 inches hole") })
        let left = imperial.filter { $0.contains(/\d ?(mm\b|millimetres)/) }
        // The user's own words, and Bambu's name for its preset.
        #expect(left.allSatisfy { $0.contains("Make this 5 mm wide.") || $0.contains("0.20 mm Standard") }, "\(left)")

        state.units = .metric
        await window.settle()
        #expect(said().contains { $0.contains("Cylindrical face, diameter 4.20 millimeters hole") })

        // What is sent is the user's words, and the state still has the toolkit's.
        state.units = .imperial
        window.model.ask(about: FacePick(face: 5, point: [1, 2, 3]))
        window.model.draft = "Make @WALL 5 mm."
        window.model.send()
        #expect(window.actions.calls == [.selectFace(FacePick(face: 5, point: [1, 2, 3])), .send(Prompt("Make @WALL 5 mm."))])
        #expect(state.selection == selection && state.checks == checks && state.transcript == transcript)
    }

    @Test func bambuStudiosWarningIsSaidInPlainWordsBesideTheFigures() async throws {
        let state = DesignFixtures.tray(), window = await TestWindow(state, layout: WindowLayout(segment: .design))
        func said(_ text: String) -> Bool { window.accessibleElements().contains { $0.name.contains(text) } }
        state.sliceSummary?.warning = "It seems object part.stl has floating cantilever. Please re-orient the object or enable support generation."
        await window.settle()
        #expect(!said("hangs in the air") && said("overhangs with nothing to hold it up"), "the overhang check says it already")
        state.checks = []
        await window.settle()
        #expect(said("Part of the model hangs in the air with nothing under it.") && !said("cantilever"))
        state.sliceSummary?.warning = "A warning nobody has seen."
        await window.settle()
        #expect(said("Bambu Studio says: “A warning nobody has seen.”"))
    }

    @Test func aTooltipReadsInTheUnitsShown() {
        func help(_ hint: String?, _ units: DisplayUnits = .imperial, unit: String? = "mm") -> String {
            ParameterScale(parameter: Parameter(name: "WALL", value: .number(2), unit: unit, hint: hint), units: units).help
        }
        #expect(help("1.2..4") == "WALL: 0.047..0.157 in")
        #expect(help("mm, 1.2..4") == "WALL: 0.047..0.157 in")
        #expect(help("1.2..4 mm, the outer wall") == "WALL: 0.047..0.157 in, the outer wall")
        #expect(help("mm beyond the part's footprint") == "WALL: beyond the part's footprint")
        #expect(help("mm") == "WALL" && help(nil) == "WALL")
        #expect(help("0.2 per side, 1.2..4") == "WALL (in mm in the code): 0.2 per side, 1.2..4")
        #expect(help("1.2..4", .metric) == "WALL: 1.2..4")
        #expect(help("deg, 0..45", unit: "deg") == "WALL: deg, 0..45")
    }

    @Test func figuresFollowTheUnitsAndWeightStaysInGrams() {
        let iteration = DesignFixtures.tray().iterations[2]
        #expect(iteration.outcome(in: .imperial) == "49 min · 36.2 g · 39.1 ft")
        #expect(iteration.outcome(in: .metric) == "49 min · 36.2 g · 11.93 m")
        #expect(EmptyConversation.examples(in: .imperial).allSatisfy { $0.contains(" in") && !$0.contains("mm") })
        #expect(EmptyConversation.examples(in: .metric).allSatisfy { $0.contains("mm") })
    }
}
