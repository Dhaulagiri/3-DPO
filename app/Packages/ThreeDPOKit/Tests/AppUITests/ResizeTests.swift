import AppKit
@testable import AppUI
import Core
import SwiftUI
import TestSupport
import Testing

/// Resizing the object by its size under it.
@MainActor @Suite(.serialized) struct ResizeTests {
    private static let size: [Double] = [100, 60, 25]

    /// What the popover shows, in a window of its own: a popover opens only from a window on screen.
    private func form(_ model: WindowModel, side: SizeSide = .x, dark: Bool = false) async -> TestPanel {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 340, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.contentViewController = NSHostingController(rootView: ResizeForm(model: model, side: side).environment(\.look, model.look))
        window.isReleasedWhenClosed = false
        return await TestPanel(NSWindowController(window: window), dark: dark)
    }

    private func type(_ text: String, in panel: TestPanel) async throws {
        func search(_ view: NSView) -> [NSTextField] { ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(search) }
        let fields = search(panel.window.contentView!).filter(\.isEditable)
        let field = try #require(fields.first)
        #expect(panel.window.makeFirstResponder(field))
        await panel.settle()
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
        await panel.settle()
    }

    @Test func aLengthOrAPercentageIsTaken() {
        func scale(_ text: String, _ side: SizeSide = .x, _ units: DisplayUnits = .imperial) -> MeshScale? {
            ResizeForm.scale(typed: text, for: side, of: Self.size, in: units)
        }
        #expect(scale("4") == .side(.x, 101.6) && scale("1 1/2", .z) == .side(.z, 38.1) && scale("80 mm", .y) == .side(.y, 80))
        #expect(scale("120", .x, .metric) == .side(.x, 120))
        #expect(scale("150%") == .factor(1.5) && scale(" 62.5 % ", .z) == .factor(0.625))
        for nothing in ["", "abc", "0", "-2", "0%", "-50%", "%", "2 in%", "100%", "3.937", "100 mm"] { #expect(scale(nothing) == nil, "\(nothing)") }
    }

    @Test func aLengthStaysTheSameLengthWhenTheUnitsChangeUnderIt() {
        func retyped(_ text: String, from old: DisplayUnits = .imperial, to new: DisplayUnits = .metric) -> String {
            ResizeForm.retyped(text, of: Self.size[0], from: old, to: new)
        }
        #expect(retyped("4") == "101.6" && retyped("1 1/2") == "38.1")
        #expect(retyped("101.6", from: .metric, to: .imperial) == "4")
        #expect(retyped(DisplayUnits.imperial.editableNumber(millimetres: Self.size[0])) == DisplayUnits.metric.editableNumber(millimetres: Self.size[0]), "what was shown is the side itself, not its rounding")
        #expect(retyped("80 mm") == "80")
        for kept in ["150%", " 62.5 % ", "", "abc"] { #expect(retyped(kept) == kept) }
        #expect(ResizeForm.scale(typed: retyped("4"), for: .x, of: Self.size, in: .metric) == ResizeForm.scale(typed: "4", for: .x, of: Self.size, in: .imperial))
    }

    @Test func eachSideIsAButtonThatAsksForItsLength() async throws {
        let window = await TestWindow(DesignFixtures.tray())
        let names = window.accessibleElements().filter { $0.role == "AXButton" }.map(\.name)
        for name in ["Width: 3.94 inches", "Depth: 2.36 inches", "Height: 0.98 inches"] { #expect(names.contains(name), "\(names)") }
        for state in [DesignFixtures.tray(), DesignFixtures.importedMesh(), DesignFixtures.nameTag()] {
            #expect(await TestWindow(state).model.canResize)
        }

        #expect(window.model.isEnabled(.resize))
        window.model.perform(.resize)
        #expect(window.model.resizing == .x)
        window.model.resizing = nil

        window.state.isTurnRunning = true
        #expect(!window.model.isEnabled(.resize) && window.model.noResizeReason?.contains("has finished") == true)
        window.state.isTurnRunning = false
        window.state.previewing = window.state.iterations[0].id
        #expect(!window.model.isEnabled(.resize) && window.model.noResizeReason?.contains("current iteration") == true)
    }

    @Test func whatIsTypedIsAskedForOnceAndThePopoverClosesWithTheNewSize() async throws {
        let window = await TestWindow(DesignFixtures.tray()), model = window.model
        model.resizing = .x
        let panel = await form(model)
        #expect(Controls.words(in: panel.window).contains("including holes, walls and clearances. To change one dimension alone"))
        #expect(!Controls.words(in: panel.window).contains("The object will be"))
        try await type("150%", in: panel)
        #expect(Controls.words(in: panel.window).contains("The object will be 5.91 × 3.54 × 1.48 in."))
        #expect(window.actions.calls.isEmpty)
        #expect(Controls.press("Resize", in: panel.window))
        await panel.settle()
        _ = Controls.press("Resize", in: panel.window)
        #expect(window.actions.calls == [.changeModel(.scale(.factor(1.5)))], "a second press does not make it larger still")

        window.state.size = [150, 90, 37.5]
        await panel.settle()
        #expect(model.resizing == nil)
    }

    @Test func aSizeThatIsRefusedIsSaidInTheUsersUnits() async throws {
        let window = await TestWindow(DesignFixtures.importedMesh()), model = window.model
        var said: [String] = []
        model.say = { said.append($0) }
        model.resizing = .z
        let panel = await form(model, side: .z)
        #expect(!Controls.words(in: panel.window).contains("Show Parameters"), "an imported model has none")
        try await type("12", in: panel)
        #expect(Controls.press("Resize", in: panel.window))
        await panel.settle()
        window.state.resizeProblem = "The part would be 487.7 x 487.7 x 304.8 mm, too big for the printer’s 256 x 256 x 256 mm build volume. Make it smaller."
        await panel.settle()
        #expect(Controls.words(in: panel.window).contains("The part would be 19.2"), "\(Controls.words(in: panel.window))")
        #expect(said.count == 1 && model.resizing == .z)
        try await type("6", in: panel)
        #expect(!Controls.words(in: panel.window).contains("too big"))
    }

    @Test func theParametersOfAResizedDesignSayWhatTheyAreOf() async {
        let state = DesignFixtures.tray()
        state.parameters.insert(Parameter(name: "RESIZE_PERCENT", value: .number(150), unit: "%"), at: 0)
        let window = await TestWindow(state, layout: WindowLayout(segment: .design))
        #expect(window.accessibleElements().contains { $0.name == "The object is resized to 150% of the lengths here." })
    }

    @Test(arguments: [false, true])
    func matchesItsPicture(dark: Bool) async throws {
        let window = await TestWindow(DesignFixtures.tray())
        let panel = await form(window.model, dark: dark)
        try await type("150%", in: panel)
        panel.window.makeFirstResponder(nil)
        try await expectReference("resize-\(dark ? "dark" : "light")", settle: panel.settle, picture: panel.picture)
    }
}
